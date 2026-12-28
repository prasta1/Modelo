import SwiftUI

/// Fixed column widths, shared by `TableColumnHeader` and `ModelTableRow`.
/// These two must agree exactly or the header drifts out of register with the
/// rows, so they live here rather than as literals in both.
///
/// Deliberately separate from `Theme.gutter` — `star` holds the same value
/// today by coincidence, and the two answer different questions ("how wide is
/// the star column" vs "how far in does content start"). Merging them would
/// mean widening the gutter silently widened this column too.
private enum Col {
    static let star: CGFloat = 22
    /// Name is the only flexible column, but uncapped it swallowed every spare
    /// point and opened a ~230pt void between a model's name and its capability
    /// pills. Capped, the leftover goes to a spacer after the pills instead, so
    /// name + capabilities read as one group and the metrics as another.
    ///
    /// A max, not a fixed width — names shorter than this don't pad out to it,
    /// and the column still shrinks below it on a narrow window.
    ///
    /// Sized against the real catalog: of OpenRouter's 406 model names measured
    /// at SF Pro medium 11pt, the widest is 262.7pt and the next is 198.3pt.
    /// Rows now render at 13pt, which scales those to ~310pt and ~234pt, so 320
    /// clears the single outlier. Names that do overflow ellipsize
    /// (`.lineLimit(1)`) rather than break the layout, so a future long name
    /// degrades quietly — worth re-measuring if that matters.
    static let nameMax: CGFloat = 320
    /// Five 14pt capability icons at 8pt spacing, plus a little air.
    static let caps: CGFloat = 108
    /// Merged metrics cell: size · speed · used×, omitting missing values.
    static let metrics: CGFloat = 148
    /// Price cell: "$0.25 · $1.00" (input · output per million) or "FREE · Oct 31".
    static let price: CGFloat = 120
}

/// Dense sortable model table: sticky column header + scrollable grouped rows.
/// Columns: name (flex, capped) | capabilities | metrics | price — see `Col`.
/// BENCH column omitted — no external benchmark data source.
struct ModelTableView: View {
    let vm: ModelCatalogViewModel
    let rotation: RotationStore
    let favorites: FavoritesStore
    let collapse: CatalogCollapseStore
    @Environment(ServerRegistry.self) private var registry

    /// One model row. Extracted because it is emitted from two places
    /// (flattened, and inside a vendor group) with identical wiring.
    @ViewBuilder
    private func row(_ item: DiscoveredModel) -> some View {
        ModelTableRow(
            item: item,
            isSelected: vm.selectedID == item.id,
            isFavorite: favorites.isFavorite(item),
            isPinned: rotation.isPinned(item.model.id),
            speedLabel: vm.speedLabel(for: item.id),
            usedCount: vm.usageCount(for: item.id),
            showPrices: vm.pricesFresh,
            onSelect: { vm.selectedID = item.id },
            onLaunch: { vm.onLaunch?(item) },
            onEject: item.server.kind.canEject ? vm.onEject.map { eject in { await eject(item) } } : nil,
            onToggleFav: { favorites.toggle(item) }
        )
        .id(item.id)
    }

    /// A vendor bucket: its header plus rows, unless collapsed.
    @ViewBuilder
    private func vendorContent(endpoint: EndpointGroup, vendor: VendorGroup) -> some View {
        // A lone unnamed bucket *is* the whole endpoint — local servers, or a
        // remote one whose IDs carry no prefix. Heading it "other" would add a
        // click and tell the reader nothing. It earns a header only when named
        // vendors sit beside it, where the loose rows would otherwise read as
        // strays above the groups.
        if vendor.name == nil, endpoint.vendors.count == 1 {
            ForEach(vendor.models) { item in
                row(item)
            }
        } else {
            let isCollapsed = vm.isVendorCollapsed(endpoint.label, vendor.id)
            VendorGroupHeader(
                name: vendor.name ?? ModelCatalogViewModel.unprefixedVendorLabel,
                count: vendor.models.count,
                isCollapsed: isCollapsed,
                onToggle: {
                    // ⌥-click folds or unfolds every vendor in this endpoint, the
                    // Finder disclosure convention — 59 vendors shouldn't take 59 clicks.
                    if NSEvent.modifierFlags.contains(.option) {
                        let keys = endpoint.vendors.map { ModelCatalogViewModel.vendorKey(endpoint.label, $0.id) }
                        collapse.set(keys, toggled: !isCollapsed)
                    } else {
                        collapse.toggle(ModelCatalogViewModel.vendorKey(endpoint.label, vendor.id))
                    }
                }
            )
            if !isCollapsed {
                ForEach(vendor.models) { item in
                    row(item)
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Column header — always visible, outside the ScrollView
            TableColumnHeader(vm: vm)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {

                        // Metric sorts dissolve grouping into one global ranking.
                        if vm.isFlattened {
                            ForEach(vm.flatRows) { item in
                                row(item)
                            }
                        } else {
                            // Endpoint groups, each holding vendor sub-groups.
                            // Only the endpoint header is a Section header, so it
                            // is the one that stays pinned while scrolling; vendor
                            // headers scroll with their rows.
                            ForEach(vm.groupedRemote) { endpoint in
                                Section {
                                    if !vm.isEndpointCollapsed(endpoint.label) {
                                        ForEach(endpoint.vendors) { vendor in
                                            vendorContent(endpoint: endpoint, vendor: vendor)
                                        }
                                    }
                                } header: {
                                    CatalogGroupHeader(
                                        label: endpoint.label.uppercased(),
                                        count: endpoint.modelCount,
                                        isLocal: endpoint.isLocal,
                                        status: registry.status(for: endpoint.server),
                                        showsRule: endpoint.id != vm.groupedRemote.first?.id,
                                        isCollapsed: vm.isEndpointCollapsed(endpoint.label),
                                        onToggle: { collapse.toggle(ModelCatalogViewModel.endpointKey(endpoint.label)) }
                                    )
                                }
                            }
                        }

                        // Empty state — keyed on what *matched the filters*, not
                        // on rows currently visible: with all groups collapsed the
                        // catalog still has matches, and showing "Nothing matches"
                        // under "824 models" would be a lie.
                        if vm.filteredCount == 0 {
                            VStack(spacing: Theme.Space.tight) {
                                Text("Nothing matches")
                                    .font(Theme.metric(12))
                                    .foregroundStyle(Theme.textFaint)
                                if !vm.searchQuery.isEmpty {
                                    Text("\"\(vm.searchQuery)\"")
                                        .font(Theme.metric(11))
                                        .foregroundStyle(Theme.textFaint.opacity(0.55))
                                    Text("Try a different query or clear the filters above.")
                                        .font(Theme.metric(10))
                                        .foregroundStyle(Theme.textFaint.opacity(0.4))
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                        }
                    }
                    .padding(.horizontal, Theme.gutter)
                }
                .scrollIndicators(.hidden)
                .hideScrollIndicators()
                .onChange(of: vm.selectedID) { _, id in
                    guard let id else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }
}

// MARK: - Column Header

private struct TableColumnHeader: View {
    let vm: ModelCatalogViewModel

    var body: some View {
        HStack(spacing: 0) {
            // Star column spacer. Height must be pinned too — Color is greedy in
            // both axes, and a height-flexible child here makes the whole header
            // stretch to split the VStack's space with the table below it.
            Color.clear.frame(width: Col.star, height: 0)

            // Name — flexible up to Col.nameMax, sortable
            sortBtn("Name", key: .name)
                .frame(maxWidth: Col.nameMax, alignment: .leading)

            // Capabilities — fixed width, not sortable
            Text("Capabilities")
                .font(Theme.label(10))
                .tracking(0.8)
                .foregroundStyle(Theme.textFaint)
                .frame(width: Col.caps, alignment: .leading)

            // Merged metrics column. The cell holds size · ctx · speed · used×,
            // so one menu sorts by whichever of those you care about instead of
            // the pre-99f4b68 four separate header buttons. Picking the active
            // key again toggles direction, same convention as the Name button.
            Menu {
                ForEach(metricsKeys, id: \.self) { key in
                    Button {
                        if vm.sortKey == key { vm.sortDescending.toggle() }
                        else { vm.sortKey = key; vm.sortDescending = true }
                    } label: {
                        if vm.sortKey == key {
                            Label(metricsKeyLabel(key), systemImage: "checkmark")
                        } else {
                            Text(metricsKeyLabel(key))
                        }
                    }
                }
            } label: {
                // Price sorts flatten the list too, but belong to the Price header.
                let metricSort = metricsKeys.contains(vm.sortKey)
                HStack(spacing: 4) {
                    Text(metricSort ? metricsKeyLabel(vm.sortKey) : "Metrics")
                    Image(systemName: vm.sortDescending ? "chevron.down" : "chevron.up")
                        .font(.system(size: 7, weight: .semibold))
                }
                .font(Theme.label(10))
                .tracking(0.8)
                .foregroundStyle(metricSort ? Theme.amber : Theme.textFaint)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .frame(width: Col.metrics, alignment: .trailing)
            .help("Sort by size, context, speed, or usage")

            sortBtn("Price", key: .price)
                .frame(width: Col.price, alignment: .trailing)
                .help("Per million tokens: input · output, from the provider's own list. "
                      + "Sorts by the output price; models with no current price sort last.")

            // All spare width pools after the metrics group so the content
            // cluster stays left rather than pushing metrics to the window edge.
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.gutter)
        // Asymmetric on purpose: the 1pt rule below is an overlay, so it draws
        // inside these bounds. A symmetric inset leaves the labels sitting almost
        // on the line while the group header underneath gets 11pt of air.
        .padding(.top, Theme.Space.xs)
        .padding(.bottom, Theme.Space.s)
        .background(Theme.windowBG)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    @ViewBuilder
    private func sortBtn(_ label: String, key: CatalogSort) -> some View {
        let isActive = vm.sortKey == key
        let text = isActive ? (vm.sortDescending ? "\(label) ▾" : "\(label) ▴") : label
        Button {
            if vm.sortKey == key { vm.sortDescending.toggle() }
            // Price starts cheapest-first; everything else starts at the top of its scale.
            else { vm.sortKey = key; vm.sortDescending = key != .price }
        } label: {
            Text(text)
                .font(Theme.label(10))
                .tracking(0.8)
                .foregroundStyle(isActive ? Theme.amber : Theme.textFaint)
        }
        .buttonStyle(.plain)
    }

    /// The metric sort keys behind the merged Metrics header, in cell order
    /// (size-or-ctx · speed · used×). `.context` covers cloud models that
    /// publish a context window but no parameter size.
    private var metricsKeys: [CatalogSort] { [.size, .context, .speed, .used] }

    private func metricsKeyLabel(_ key: CatalogSort) -> String {
        switch key {
        case .size:    "Size"
        case .context: "Context"
        case .speed:   "Speed"
        case .used:    "Used"
        case .name:    "Name"
        case .price:   "Price"
        }
    }
}

// MARK: - Group Header

private struct CatalogGroupHeader: View {
    let label: String
    let count: Int
    let isLocal: Bool
    /// Drives the header LED, so a dead box is visible without opening Status.
    let status: ServerStatus
    /// A hairline above the header, splitting it from the endpoint before it.
    /// Off for the topmost section, which already sits under the column rule.
    let showsRule: Bool
    /// nil for the LOADED section, which has no vendor tree and never collapses.
    var isCollapsed: Bool? = nil
    var onToggle: (() -> Void)? = nil

    private var content: some View {
        HStack(spacing: Theme.Space.tight) {
            // Reserve the gutter whether or not a chevron is drawn — the LOADED
            // section passes no chevron, and without this its label lands 13pt
            // left of every other endpoint header.
            Group {
                if let isCollapsed {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(Theme.textFaint)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                }
            }
            .frame(width: 8)

            StatusLED(status: status, size: 6)
                .help(status.displayLabel.capitalized)

            // Small caps outrank the 13pt model names through contrast and
            // weight, not size: 13pt competed with the rows, and 11pt in
            // textFaint (~2.4:1) disappeared. 12pt semibold textMid sits between.
            Text(label)
                .font(Theme.label(12))
                .tracking(1)
                .foregroundStyle(Theme.textMid)
                .lineLimit(1)

            if isLocal {
                Chip(text: "local", tint: Theme.textLo)
            }

            Spacer()

            Text("\(count) model\(count == 1 ? "" : "s")")
                .font(Theme.metric(10))
                .foregroundStyle(Theme.textLo)
        }
        .padding(.vertical, Theme.Space.s)
        .padding(.top, showsRule ? 10 : 4)
        .background(Theme.windowBG)
        .overlay(alignment: .top) {
            if showsRule {
                Rectangle().fill(Theme.line).frame(height: 1)
            }
        }
    }

    var body: some View {
        // Only a control when it can actually collapse. The LOADED section has no
        // vendor tree, so it stays plain text rather than a full-width tap target
        // that does nothing.
        if let isCollapsed, let onToggle {
            Button(action: onToggle) { content }
                .buttonStyle(.plain)
                .accessibilityLabel("\(label), \(status.displayLabel.lowercased()), \(count) models")
                .accessibilityHint(isCollapsed ? "Expand" : "Collapse")
                .accessibilityAddTraits(isCollapsed ? [] : .isSelected)
        } else {
            content
        }
    }
}

// MARK: - Vendor Group Header

/// Second-level header inside an endpoint (`anthropic`, `openai`, …).
///
/// The chevron occupies the star column rather than sitting inside an inset, so
/// the vendor name lands on the same 22pt spine as the model names below it, the
/// endpoint label above it, and the `Name` column header. Indenting it instead
/// put the header 13pt to the *right* of the rows it contains — inverted nesting.
/// The rows can't move to fix that: `TableColumnHeader` reserves `Col.star`, so
/// shifting names breaks column alignment. Depth is carried by type and colour.
private struct VendorGroupHeader: View {
    let name: String
    let count: Int
    let isCollapsed: Bool
    let onToggle: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(Theme.textFaint.opacity(0.7))
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: Col.star)

                // textLo, not the rows' textMid: at one point smaller and the same
                // colour, this read as a model row missing its star.
                Text(name)
                    .font(Theme.metric(12))
                    .foregroundStyle(isCollapsed ? Theme.textFaint : Theme.textLo)

                Text("\(count)")
                    .font(Theme.mono(10))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textFaint)

                // The trailing rule is what makes this a divider rather than a row.
                Rectangle()
                    .fill(Theme.line)
                    .frame(height: 1)
                    .padding(.leading, Theme.Space.xs)
            }
            // More air above than below, so the header binds to the rows it heads.
            .padding(.top, Theme.Space.snug)
            .padding(.bottom, Theme.Space.xs)
            .background(hovering ? Theme.fillHi : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), \(count) models")
        .accessibilityHint(isCollapsed ? "Expand" : "Collapse")
        .accessibilityAddTraits(isCollapsed ? [] : .isSelected)
        .help("Option-click to \(isCollapsed ? "expand" : "collapse") every vendor")
        .onHover { hovering = $0 }
    }
}

// MARK: - Table Row

/// UNARY: single HStack root so LazyVStack can template row IDs without evaluating every body.
struct ModelTableRow: View {
    let item: DiscoveredModel
    let isSelected: Bool
    let isFavorite: Bool
    /// In the user's rotation (⌥1–4); marked on the row now there's no Rotation strip.
    let isPinned: Bool
    let speedLabel: String
    let usedCount: Int?
    /// False once prices are over a day old; the cell then shows "—" rather than mislead.
    let showPrices: Bool
    let onSelect: () -> Void
    let onLaunch: () -> Void
    /// Unloads this model. Only offered while it is loaded.
    let onEject: (() async -> Void)?
    let onToggleFav: () -> Void

    @State private var hovering = false
    @State private var ejecting = false

    private var model: LMStudioModel { item.model }

    /// "local" never goes stale; prices and free promos can.
    private var priceLabel: ModelPricing.Label? {
        guard let label = ModelPricing.label(for: model, kind: item.server.kind, now: Date()) else { return nil }
        if case .local = label { return label }
        return showPrices ? label : nil
    }

    private var priceColor: Color {
        switch priceLabel {
        // Prices are readouts, not controls: accent on every cloud row broke the
        // One Signal Rule and drowned out the green that marks free.
        case .price?: Theme.textMid
        case .free?:  Theme.green
        default:      Theme.textFaint
        }
    }

    /// size · speed t/s · count×, omitting whichever values are unavailable.
    /// Cloud models rarely publish a size, so the context window stands in
    /// rather than leaving the column "—" on hundreds of rows.
    private var metricsLabel: String {
        var parts: [String] = []
        if let sz = model.parameterSize { parts.append(sz) }
        else if let ctx = model.maxContextLength { parts.append(LMStudioModel.tokenLabel(ctx) + " ctx") }
        if speedLabel != "—" { parts.append(speedLabel + " t/s") }
        if let count = usedCount { parts.append("\(count)×") }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 0) {  // UNARY root
            // Star toggle
            Button(action: onToggleFav) {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isFavorite ? Theme.amber : Theme.textFaint)
                    .hitTarget(Col.star)
            }
            .buttonStyle(.plain)
            .frame(width: Col.star)
            .accessibilityLabel(isFavorite ? "Remove from favorites" : "Add to favorites")

            // Name — flexible up to Col.nameMax
            HStack(spacing: Theme.Space.xs) {
                Text(model.shortName)
                    .font(Theme.metric(13))
                    .foregroundStyle(isSelected ? Theme.amberName : Theme.textMid)
                    .lineLimit(1)
                ModelBadgeChips(model: model)
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.textFaint)
                        .help("In your rotation (⌥1–4)")
                        .accessibilityLabel("In your rotation")
                }
            }
            .frame(maxWidth: Col.nameMax, alignment: .leading)

            // Capabilities
            HStack(spacing: Theme.Space.s) {
                if model.isFree           { capIcon("gift",                    "Free",      Theme.green) }
                // Neutral, not accent: nearly every model has tools, and a column
                // of accent glyphs read as 30 controls (One Signal Rule).
                // Dimmed when guessed: the server declared nothing, so "yes" is only
                // the id heuristic. Chat still offers tools either way.
                if model.supportsToolUse {
                    if model.toolUseVerified {
                        capIcon("wrench.and.screwdriver", "Tool use", Theme.textLo)
                    } else {
                        capIcon("wrench.and.screwdriver", "Tool use (unverified: not declared by the server)",
                                Theme.textLo.opacity(0.4))
                    }
                }
                if model.supportsVision   { capIcon("eye",                     "Vision",    Theme.blue) }
                if model.supportsThinking { capIcon("brain",                   "Reasoning", Theme.purple) }
                if model.isLoaded         { capIcon("memorychip",              "Loaded",    Theme.green) }
            }
            .frame(width: Col.caps, alignment: .leading)

            // Merged metrics: size · speed · used×
            Text(metricsLabel)
                .font(Theme.mono(11))
                .monospacedDigit()
                .foregroundStyle(Theme.textFaint)
                .frame(width: Col.metrics, alignment: .trailing)
                .lineLimit(1)

            Text(ModelPricing.tableText(priceLabel))
                .font(Theme.mono(11))
                .monospacedDigit()
                .foregroundStyle(priceColor)
                .frame(width: Col.price, alignment: .trailing)
                .lineLimit(1)

            // Unload a loaded model without leaving the list.
            if model.isLoaded, let onEject {
                Button {
                    ejecting = true
                    Task {
                        await onEject()
                        ejecting = false
                    }
                } label: {
                    Group {
                        if ejecting {
                            ProgressView().controlSize(.mini).scaleEffect(0.7)
                        } else {
                            Image(systemName: "eject.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.textMute)
                        }
                    }
                    .hitTarget()
                }
                .buttonStyle(.plain)
                .disabled(ejecting)
                .frame(width: 28)
                .help("Unload model")
                .accessibilityLabel("Unload \(model.shortName)")
            }

            // Mirrors the header's spacer — absorbs spare width after metrics
            // so the content cluster stays left rather than spreading edge-to-edge.
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.Space.snug)
        .background(rowBackground)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onLaunch() }
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .help("Double-click to open in new chat")
        // One VoiceOver element per row; the tap-gesture behaviours and inline
        // buttons are re-exposed as named actions so nothing needs a mouse.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            Button("Open in new chat", action: onLaunch)
            Button(isFavorite ? "Remove from favorites" : "Add to favorites", action: onToggleFav)
            if model.isLoaded, let onEject {
                Button("Unload model") { Task { await onEject() } }
            }
        }
    }

    @ViewBuilder private var rowBackground: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Theme.amberFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Theme.amberBorder, lineWidth: 1)
                )
        } else if hovering {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Theme.fillHi)
        }
    }

    /// A tinted capability glyph. Shape carries the meaning, so it still reads
    /// with Differentiate Without Color on; the name lives in the tooltip and
    /// the VoiceOver label.
    private func capIcon(_ symbol: String, _ label: String, _ tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12))
            .foregroundStyle(tint)
            .frame(width: 14)
            .help(label)
            .accessibilityLabel(label)
    }
}
