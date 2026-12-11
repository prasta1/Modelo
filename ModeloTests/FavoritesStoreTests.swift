import XCTest
@testable import Modelo

final class FavoritesStoreTests: XCTestCase {
    private let udKey = "favoriteModelIDs"

    override func setUp() {
        UserDefaults.standard.removeObject(forKey: udKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: udKey)
    }

    // MARK: fixtures

    private func item(_ modelID: String, serverID: UUID = UUID()) -> DiscoveredModel {
        let model = LMStudioModel(id: modelID, object: "model", type: "llm",
                                  arch: nil, quantization: nil, state: nil,
                                  maxContextLength: nil, publisher: nil,
                                  loadedContextLength: nil, sizeBytes: nil, sizeBytesAlt: nil,
                                  keepInRam: nil, isFree: false, toolUseSupported: nil)
        let server = Server(label: "endpoint", host: "example")
        server.id = serverID
        return DiscoveredModel(server: server, model: model)
    }

    // MARK: toggle

    func test_toggle_addsMissingModel() {
        let store = FavoritesStore()
        let entry = item("mlx-community/Qwen2.5-7B")
        store.toggle(entry)
        XCTAssertTrue(store.isFavorite(entry))
    }

    func test_toggle_removesAlreadyFavoritedModel() {
        let store = FavoritesStore()
        let entry = item("model-a")
        store.toggle(entry)
        store.toggle(entry)
        XCTAssertFalse(store.isFavorite(entry))
    }

    func test_toggle_multipleModelsAreIndependent() {
        let store = FavoritesStore()
        let first = item("model-a"), second = item("model-b")
        store.toggle(first)
        store.toggle(second)
        XCTAssertTrue(store.isFavorite(first))
        XCTAssertTrue(store.isFavorite(second))
        store.toggle(first)
        XCTAssertFalse(store.isFavorite(first))
        XCTAssertTrue(store.isFavorite(second))
    }

    // MARK: per-endpoint scoping

    func test_sameModelOnDifferentEndpointsIsScopedIndependently() {
        let store = FavoritesStore()
        let nous = item("z-ai/glm-5.3-flash", serverID: UUID())
        let openrouter = item("z-ai/glm-5.3-flash", serverID: UUID())
        store.toggle(nous)
        XCTAssertTrue(store.isFavorite(nous))
        XCTAssertFalse(store.isFavorite(openrouter), "starring one endpoint's copy must not star another endpoint's")
        store.toggle(openrouter)
        XCTAssertTrue(store.isFavorite(openrouter))
        store.toggle(nous)
        XCTAssertTrue(store.isFavorite(openrouter), "un-starring one endpoint must not un-star the other")
    }

    func test_isFavorite_falseForUnknownModel() {
        let store = FavoritesStore()
        XCTAssertFalse(store.isFavorite(item("nonexistent")))
    }

    // MARK: persistence

    func test_persistsAcrossInstances() {
        let store1 = FavoritesStore()
        let entry = item("persistent-model")
        store1.toggle(entry)

        let store2 = FavoritesStore()
        XCTAssertTrue(store2.isFavorite(entry))
    }

    func test_toggleOffPersistsAcrossInstances() {
        let store1 = FavoritesStore()
        let entry = item("model-x")
        store1.toggle(entry)
        store1.toggle(entry)

        let store2 = FavoritesStore()
        XCTAssertFalse(store2.isFavorite(entry))
    }

    func test_legacyBareModelIDsAreDiscarded() {
        UserDefaults.standard.set(["z-ai/glm-5.3-flash"], forKey: udKey)
        let store = FavoritesStore()
        XCTAssertTrue(store.favoriteIDs.isEmpty, "pre-scoping bare IDs contain no endpoint and can't be honored")
    }
}
