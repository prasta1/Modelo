import XCTest
@testable import Modelo

final class KeychainStoreTests: XCTestCase {
    private var stores: [(KeychainStore, String)] = []

    // Use a unique service per run so tests never collide with real app keys.
    private func store() -> KeychainStore {
        KeychainStore(service: "com.peregrine.modelo.tests.\(UUID().uuidString)")
    }

    /// Remembers an item to delete afterwards, so test runs don't leave keys behind.
    private func track(_ s: KeychainStore, _ account: String) { stores.append((s, account)) }

    override func tearDown() {
        for (s, account) in stores { s.set(nil, account: account) }
        KeychainStore.waitForPendingWrites()
        stores.removeAll()
        super.tearDown()
    }

    func test_setThenGet_roundTrips() {
        let s = store(); track(s, "firecrawl")
        s.set("fc-secret", account: "firecrawl")
        XCTAssertEqual(s.get(account: "firecrawl"), "fc-secret")
    }

    func test_get_missing_returnsNil() {
        XCTAssertNil(store().get(account: "nope"))
    }

    func test_set_overwrites() {
        let s = store(); track(s, "k")
        s.set("one", account: "k")
        s.set("two", account: "k")
        XCTAssertEqual(s.get(account: "k"), "two")
    }

    func test_setNil_deletes() {
        let s = store()
        s.set("x", account: "k")
        s.set(nil, account: "k")
        XCTAssertNil(s.get(account: "k"))
    }

    // MARK: Background writes and the cache (#24)

    func test_writes_reachTheKeychain_inCallOrder() {
        let s = store(); track(s, "k")
        s.set("one", account: "k")
        s.set("two", account: "k")
        KeychainStore.waitForPendingWrites()
        KeychainStore.clearCache()
        XCTAssertEqual(s.get(account: "k"), "two", "read back from the Keychain, not the cache")
    }

    func test_delete_reachesTheKeychain() {
        let s = store()
        s.set("x", account: "k")
        s.set(nil, account: "k")
        KeychainStore.waitForPendingWrites()
        KeychainStore.clearCache()
        XCTAssertNil(s.get(account: "k"))
    }

    func test_aCachedMiss_givesWayToALaterSet() {
        let s = store(); track(s, "k")
        XCTAssertNil(s.get(account: "k"))      // caches "no item"
        s.set("added later", account: "k")
        XCTAssertEqual(s.get(account: "k"), "added later")
    }

    func test_preload_readsStoredValues() async {
        let s = store(); track(s, "a"); track(s, "b")
        s.set("A", account: "a")
        KeychainStore.waitForPendingWrites()
        KeychainStore.clearCache()

        await s.preload(accounts: ["a", "b"])

        XCTAssertEqual(s.get(account: "a"), "A")
        XCTAssertNil(s.get(account: "b"))
    }

    func test_preload_doesntOverwriteANewerSet() async {
        let s = store(); track(s, "k")
        s.set("old", account: "k")
        KeychainStore.waitForPendingWrites()
        KeychainStore.clearCache()

        s.set("new", account: "k")             // cached at once, written in the background
        await s.preload(accounts: ["k"])
        XCTAssertEqual(s.get(account: "k"), "new")
    }
}
