import Foundation
import Security

/// Thin wrapper over the Keychain for string secrets (generic-password items).
/// One item per `account` within a `service`. Used for the OpenRouter API key
/// (account `"openrouter:<serverID>"`) and the Firecrawl key (account `"firecrawl"`).
///
/// All new items are written to the data-protection keychain
/// (`kSecUseDataProtectionKeychain = true`), which does not tie access to the
/// app's code signature. This avoids macOS password prompts on every debug build.
/// Reads fall back to the legacy keychain and migrate items automatically.
///
/// Threading (#24): SecItem calls can block, so they stay off the main thread.
/// - An in-memory cache (keyed by service+account) holds every value read or written
///   this process, including "no item" answers, so a cached `get` never touches the
///   Keychain. Writes go through this type only, so the cache can't go stale.
/// - `set` updates the cache at once and writes the Keychain on a serial background
///   queue, in call order.
/// - `preload` reads accounts on that queue; the app calls it at launch and when the
///   server list changes, so the synchronous `get` that `Endpoint` needs hits the cache.
///   A `get` that misses the cache reads the Keychain on the calling thread; that's
///   the only SecItem call left that can run on main.
struct KeychainStore {
    let service: String

    /// Pre-rename service name (`ModeloDos`). Items found here are migrated to the
    /// current service on first read so existing API keys survive the rename.
    private static let legacyService = "com.peregrine.modelodos"

    // MARK: - Process-lifetime read cache

    /// A cached answer: the stored string, or a confirmed "no item".
    private enum Cached { case value(String), absent }

    private static var readCache: [String: Cached] = [:]
    private static let cacheLock = NSLock()
    /// Serial, so Keychain writes land in call order and a preload queued after a
    /// write reads the written value.
    private static let queue = DispatchQueue(label: "com.peregrine.modelo.keychain", qos: .userInitiated)

    private static func cached(_ key: String) -> Cached? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return readCache[key]
    }

    /// `onlyIfAbsent` keeps a read from overwriting a newer value that `set` cached
    /// while the read was in flight.
    private static func cache(_ entry: Cached?, for key: String, onlyIfAbsent: Bool = false) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if onlyIfAbsent && readCache[key] != nil { return }
        readCache[key] = entry
    }

    private static func cacheKey(account: String, service: String) -> String {
        // Null-separated so "svc/acc" can't collide with "sv" + "c/acc".
        "\(service)\0\(account)"
    }

    init(service: String = "com.peregrine.modelo") {
        self.service = service
    }

    /// Returns the stored string for `account`, or nil if absent. On a miss in the
    /// current service, falls back to the legacy keychain and the legacy service name,
    /// migrating any hit to the current service + data-protection keychain.
    ///
    /// Answers from the cache when it can (see the type's threading notes); on a miss it
    /// reads the Keychain on the calling thread.
    func get(account: String) -> String? {
        let key = Self.cacheKey(account: account, service: service)
        switch Self.cached(key) {
        case .value(let v): return v
        case .absent: return nil
        case nil: return read(account: account)
        }
    }

    /// Stores `value` for `account` in the data-protection keychain, overwriting any
    /// existing item. Passing nil deletes the item from both keychains. The cache
    /// updates at once; the Keychain write runs on a background queue.
    func set(_ value: String?, account: String) {
        let key = Self.cacheKey(account: account, service: service)
        if let value, value.data(using: .utf8) != nil {
            Self.cache(.value(value), for: key)
        } else {
            Self.cache(.absent, for: key)
            Self.cache(nil, for: Self.cacheKey(account: account, service: Self.legacyService))
        }
        Self.queue.async { self.writeItem(value, account: account) }
    }

    /// Reads `accounts` into the cache on the background queue, so later synchronous
    /// `get`s don't touch the Keychain. Accounts already cached are skipped.
    func preload(accounts: [String]) async {
        let missing = accounts.filter { Self.cached(Self.cacheKey(account: $0, service: service)) == nil }
        guard !missing.isEmpty else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Self.queue.async {
                for account in missing { _ = self.read(account: account) }
                done.resume()
            }
        }
    }

    /// Blocks until queued Keychain writes have finished. For tests.
    static func waitForPendingWrites() {
        queue.sync {}
    }

    /// Forgets every cached answer, so the next `get` reads the Keychain. For tests.
    static func clearCache() {
        cacheLock.lock(); defer { cacheLock.unlock() }
        readCache.removeAll()
    }

    // MARK: - Keychain access (runs on whichever thread calls it)

    /// Reads `account` from the Keychain and caches the answer. On a miss in the current
    /// service, falls back to the legacy locations and migrates a hit. "No item" is
    /// cached only when every location says so; a Keychain error isn't cached, so the
    /// next `get` tries again.
    private func read(account: String) -> String? {
        let key = Self.cacheKey(account: account, service: service)
        // Priority order: current service in the data-protection keychain first, then
        // the fallbacks (current service, legacy keychain; legacy service in both).
        let locations: [(service: String, dataProtection: Bool)] = [
            (service, true),
            (service, false),
            (Self.legacyService, true),
            (Self.legacyService, false)
        ]
        var sawError = false
        for (index, loc) in locations.enumerated() {
            switch readItem(account: account, service: loc.service, dataProtection: loc.dataProtection) {
            case .found(let value):
                if index > 0 { migrate(value, account: account, from: loc) }
                Self.cache(.value(value), for: key, onlyIfAbsent: true)
                return value
            case .failed:
                sawError = true
            case .notFound:
                break
            }
        }
        if !sawError { Self.cache(.absent, for: key, onlyIfAbsent: true) }
        return nil
    }

    /// Copies a value found in a legacy location into the current service's
    /// data-protection keychain, then removes the source.
    private func migrate(_ value: String, account: String, from source: (service: String, dataProtection: Bool)) {
        writeItem(value, account: account)
        // Only remove the migrated source once the value is confirmed in the current
        // service's data-protection keychain. If that write failed (e.g. the
        // data-protection keychain is unavailable, as in an unsigned test process),
        // deleting the source would destroy the only copy. A leftover that survives
        // here is still cleared by a later set(nil), which removes every location.
        if case .found(let copied) = readItem(account: account, service: service, dataProtection: true), copied == value {
            SecItemDelete(baseQuery(account: account, service: source.service,
                                    dataProtection: source.dataProtection) as CFDictionary)
        }
    }

    /// Writes `value` (or deletes, for nil) in the Keychain. No cache changes.
    private func writeItem(_ value: String?, account: String) {
        guard let value, let data = value.data(using: .utf8) else {
            deleteItem(account: account)
            return
        }
        var query = baseQuery(account: account, service: service, dataProtection: true)
        let attrs = [kSecValueData as String: data] as CFDictionary
        let status = SecItemUpdate(query as CFDictionary, attrs)
        if status == errSecSuccess { return }
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            // Accessible after first device unlock — no repeated password prompts.
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            if SecItemAdd(query as CFDictionary, nil) == errSecSuccess { return }
        }
        // Data-protection keychain unavailable (e.g. unsigned test process); fall back
        // to the legacy keychain. read() already checks (service, dataProtection: false).
        var legacyQuery = baseQuery(account: account, service: service, dataProtection: false)
        let legacyStatus = SecItemUpdate(legacyQuery as CFDictionary, attrs)
        if legacyStatus == errSecItemNotFound {
            legacyQuery[kSecValueData as String] = data
            SecItemAdd(legacyQuery as CFDictionary, nil)
        }
    }

    /// Clears the secret from every place read() might find it — current and legacy
    /// service, data-protection and legacy keychain — so a cleared key stays cleared.
    private func deleteItem(account: String) {
        SecItemDelete(baseQuery(account: account, service: service, dataProtection: true) as CFDictionary)
        SecItemDelete(baseQuery(account: account, service: service, dataProtection: false) as CFDictionary)
        SecItemDelete(baseQuery(account: account, service: Self.legacyService, dataProtection: true) as CFDictionary)
        SecItemDelete(baseQuery(account: account, service: Self.legacyService, dataProtection: false) as CFDictionary)
    }

    private enum ReadResult { case found(String), notFound, failed }

    private func readItem(account: String, service: String, dataProtection: Bool) -> ReadResult {
        var query = baseQuery(account: account, service: service, dataProtection: dataProtection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return status == errSecItemNotFound ? .notFound : .failed }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else { return .failed }
        return .found(value)
    }

    private func baseQuery(account: String, service: String, dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if dataProtection {
            q[kSecUseDataProtectionKeychain as String] = true
        }
        return q
    }
}

extension KeychainStore {
    /// Every account the app reads: each server's bearer token and the Firecrawl key.
    /// What the app preloads, so endpoint construction on the main actor hits the cache.
    @MainActor
    static func appAccounts(servers: [Server]) -> [String] {
        servers.map(Endpoint.keychainAccount(for:)) + [FirecrawlClient.keychainAccount]
    }
}
