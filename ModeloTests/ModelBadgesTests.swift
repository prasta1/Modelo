import XCTest
@testable import Modelo

/// #18: NEW and POPULAR badges in the Models catalog.
final class ModelBadgesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    private func model(_ id: String, createdDaysAgo: Double? = nil) -> LMStudioModel {
        var m = LMStudioModel(id: id, object: "model", type: "llm", arch: nil, quantization: nil,
                              state: nil, maxContextLength: nil, publisher: nil,
                              loadedContextLength: nil, sizeBytes: nil, sizeBytesAlt: nil,
                              keepInRam: nil, isFree: false, toolUseSupported: nil)
        m.createdAt = createdDaysAgo.map { now.addingTimeInterval(-$0 * day) }
        return m
    }

    func test_isNew_withinSixtyDays() {
        XCTAssertTrue(ModelBadges.isNew(model("x/a", createdDaysAgo: 0), now: now))
        XCTAssertTrue(ModelBadges.isNew(model("x/a", createdDaysAgo: 59), now: now))
        XCTAssertFalse(ModelBadges.isNew(model("x/a", createdDaysAgo: 61), now: now))
    }

    func test_isNew_needsADate() {
        XCTAssertFalse(ModelBadges.isNew(model("qwen3-8b"), now: now), "local models carry no date")
    }

    func test_isNew_toleratesClockSkewButNotFutureDates() {
        XCTAssertTrue(ModelBadges.isNew(model("x/a", createdDaysAgo: -0.5), now: now))
        XCTAssertFalse(ModelBadges.isNew(model("x/a", createdDaysAgo: -3), now: now))
    }

    func test_isPopular_matchesFamilyPrefixes() {
        XCTAssertTrue(ModelBadges.isPopular(model("anthropic/claude-sonnet-4.5")))
        XCTAssertTrue(ModelBadges.isPopular(model("OpenAI/GPT-5-mini")), "case-insensitive")
        XCTAssertTrue(ModelBadges.isPopular(model("deepseek/deepseek-r1:free")))
        XCTAssertFalse(ModelBadges.isPopular(model("anthropic/claude-3-haiku")))
        XCTAssertFalse(ModelBadges.isPopular(model("qwen3-coder-30b")), "a local id has no org prefix")
    }

    @MainActor
    func test_newFilterChip_keepsOnlyNewModels() {
        let server = Server(label: "OpenRouter", host: "openrouter.ai", kind: .openRouter)
        let vm = ModelCatalogViewModel()
        var fresh = model("x/fresh"); fresh.createdAt = Date().addingTimeInterval(-day)
        var old = model("x/old"); old.createdAt = Date().addingTimeInterval(-200 * day)
        vm.allModels = [DiscoveredModel(server: server, model: fresh),
                        DiscoveredModel(server: server, model: old)]
        vm.sortKey = .size   // flattened, so every match is in flatRows
        vm.activeFilters = ["new"]
        XCTAssertEqual(vm.flatRows.map(\.model.id), ["x/fresh"])
    }
}
