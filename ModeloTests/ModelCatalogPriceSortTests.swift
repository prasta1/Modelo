import XCTest
@testable import Modelo

/// #80: sorting the Models table by price.
@MainActor
final class ModelCatalogPriceSortTests: XCTestCase {
    private let cloud = Server(label: "OpenRouter", host: "openrouter.ai", kind: .openRouter)
    private let direct = Server(label: "Groq", host: "api.groq.com", kind: .cloudAPI)
    private let local = Server(label: "Studio", host: "studio")

    private func row(_ id: String, on server: Server, input: Double? = nil, output: Double? = nil,
                     free: Bool = false) -> DiscoveredModel {
        var m = LMStudioModel(id: id, object: "model", type: "llm", arch: nil, quantization: nil,
                              state: nil, maxContextLength: nil, publisher: nil,
                              loadedContextLength: nil, sizeBytes: nil, sizeBytesAlt: nil,
                              keepInRam: nil, isFree: free, toolUseSupported: nil)
        m.inputPricePerM = input
        m.outputPricePerM = output
        return DiscoveredModel(server: server, model: m)
    }

    private func vm(_ rows: [DiscoveredModel], fresh: Bool = true) -> ModelCatalogViewModel {
        let vm = ModelCatalogViewModel()
        vm.pricesRefreshedAt = fresh ? Date() : nil
        vm.allModels = rows
        vm.sortKey = .price
        return vm
    }

    private var rows: [DiscoveredModel] {
        [row("x/pricey", on: cloud, input: 3, output: 15),
         row("x/cheap", on: cloud, input: 0.1, output: 0.4),
         row("x/promo", on: cloud, free: true),
         row("unpriced", on: direct),
         row("qwen-local", on: local)]
    }

    func test_ascending_cheapestFirst_unpricedLast() {
        let v = vm(rows)
        v.sortDescending = false
        XCTAssertEqual(v.flatRows.map(\.model.id),
                       ["x/promo", "qwen-local", "x/cheap", "x/pricey", "unpriced"])
    }

    func test_descending_dearestFirst_unpricedStillLast() {
        let v = vm(rows)
        v.sortDescending = true
        XCTAssertEqual(v.flatRows.map(\.model.id),
                       ["x/pricey", "x/cheap", "x/promo", "qwen-local", "unpriced"])
    }

    /// Day-old prices are hidden in the table, so they mustn't rank either.
    func test_stalePrices_sortAsUnpriced() {
        let v = vm(rows, fresh: false)
        v.sortDescending = false
        XCTAssertEqual(v.flatRows.map(\.model.id).first, "qwen-local", "local never goes stale")
        XCTAssertEqual(Set(v.flatRows.dropFirst().map(\.model.id)),
                       ["x/pricey", "x/cheap", "x/promo", "unpriced"])
    }

    func test_sortsByOutputPrice() {
        let v = vm([row("x/cheapIn", on: cloud, input: 0.01, output: 9),
                    row("x/cheapOut", on: cloud, input: 5, output: 1)])
        v.sortDescending = false
        XCTAssertEqual(v.flatRows.map(\.model.id), ["x/cheapOut", "x/cheapIn"])
    }
}
