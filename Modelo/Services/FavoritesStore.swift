import Foundation

/// Persists favorited models to UserDefaults.
///
/// A favorite is keyed by `DiscoveredModel.id` — `"<server UUID>|<model ID>"` —
/// so the same model on different endpoints stars independently: starring
/// `z-ai/glm-5.3-flash` on Nous does not star the OpenRouter copy. Legacy
/// entries stored as bare model IDs (pre-scoping) don't contain `|` and are
/// discarded on load.
@Observable
final class FavoritesStore {
    private let key = "favoriteModelIDs"

    private(set) var favoriteIDs: Set<String> {
        didSet { UserDefaults.standard.set(Array(favoriteIDs), forKey: key) }
    }

    init() {
        let stored = UserDefaults.standard.stringArray(forKey: key) ?? []
        favoriteIDs = Set(stored.filter { $0.contains("|") })
    }

    func toggle(_ item: DiscoveredModel) {
        if favoriteIDs.contains(item.id) { favoriteIDs.remove(item.id) } else { favoriteIDs.insert(item.id) }
    }

    func isFavorite(_ item: DiscoveredModel) -> Bool {
        favoriteIDs.contains(item.id)
    }
}
