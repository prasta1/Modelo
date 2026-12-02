import SwiftUI
import SwiftData

/// Root view for the Models page (the `.launcher` sidebar route).
struct ModelCatalogView: View {
    let discovered: [DiscoveredModel]
    let onLaunch: (DiscoveredModel) -> Void
    var onRefresh: (() async -> Void)? = nil
    var onEject: ((DiscoveredModel) async -> Void)? = nil
    /// When the model lists (and the prices in them) were last fetched.
    var pricesRefreshedAt: Date? = nil

    @Environment(RotationStore.self)         private var rotation
    @Environment(FavoritesStore.self)        private var favorites
    @Environment(CatalogCollapseStore.self)  private var collapse
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Query(sort: \UsageRecord.timestamp, order: .reverse)
    private var usageRecords: [UsageRecord]

    @State private var vm = ModelCatalogViewModel()
    @FocusState private var searchFocused: Bool
    @State private var showInspector = true

    var body: some View {
        ZStack {
            Theme.windowBG.ignoresSafeArea()
            // Inspector is a full-height sibling of the content column — both sit
            // directly in this HStack so the rail spans top-to-bottom, not just
            // the area below the toolbar band.
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ModelCatalogHeader(vm: vm, onRefresh: onRefresh, searchFocused: $searchFocused)
                    ModelFilterChipsView(vm: vm)
                    LoadedTilesView(vm: vm, rotation: rotation)
                    ModelTableView(vm: vm, rotation: rotation, favorites: favorites, collapse: collapse)
                }
                .frame(minWidth: 620, maxWidth: .infinity)

                if showInspector {
                    ModelInspectorView(vm: vm, rotation: rotation, onLaunch: { model in
                        onLaunch(model)
                    })
                    .frame(width: 326)
                    .fixedSize(horizontal: true, vertical: false)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: showInspector)
        }
        // Hide inspector when window is narrow
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { w in
            showInspector = w > 720
        }
        // Keyboard navigation
        .onKeyPress(.upArrow)   { vm.selectPrevious(); return .handled }
        .onKeyPress(.downArrow) { vm.selectNext();     return .handled }
        .onKeyPress(.return)    { vm.launchSelected(); return .handled }
        .onKeyPress(.escape) {
            if !vm.searchQuery.isEmpty {
                vm.searchQuery = ""
                return .handled
            }
            return .ignored
        }
        // ⌥1–⌥4 rotation slot selection
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.contains(.option) else { return .ignored }
            guard let ch = press.characters.first, let digit = Int(String(ch)), (1...4).contains(digit) else {
                return .ignored
            }
            let slot = digit - 1
            if let modelID = rotation.slots[slot],
               let item = vm.allModels.first(where: { $0.model.id == modelID }) {
                vm.selectedID = item.id
            }
            return .handled
        }
        .focusable()
        .focusEffectDisabled()
        // ⌘K shortcut: focus search field
        .background {
            Button("") { searchFocused = true }
                .keyboardShortcut("k", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
        }
        // Wire inputs into vm
        .onChange(of: discovered, initial: true) { _, new in
            vm.allModels = new
            vm.onLaunch = onLaunch
            vm.onEject = onEject
        }
        .onChange(of: pricesRefreshedAt, initial: true) { _, new in
            vm.pricesRefreshedAt = new
        }
        // Prices ride in the model lists; quietly refetch them when they're old.
        .onAppear {
            if let onRefresh, ModelPricing.needsRefresh(refreshedAt: pricesRefreshedAt, now: Date()) {
                Task { await onRefresh() }
            }
        }
        .onChange(of: collapse.toggled, initial: true) { _, new in
            vm.toggledGroups = new
        }
        .onChange(of: usageRecords, initial: true) { _, new in
            vm.usageRecords = new
        }
        .onChange(of: favorites.favoriteIDs, initial: true) { _, new in
            // Scoped, not blanket: recompute() also fires on search, sort, and
            // filters, and animating those would re-flow the whole table on
            // every keystroke. Only star toggles animate.
            let txn = Transaction(animation: reduceMotion ? nil : .snappy(duration: 0.22))
            withTransaction(txn) {
                vm.favoriteIDs = new
            }
        }
    }
}
