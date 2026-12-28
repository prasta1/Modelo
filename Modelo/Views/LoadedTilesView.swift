import SwiftUI

/// One row of tiles for the models a server holds in memory, above the catalog
/// table. Each tile names the model and its endpoint; hovering offers eject.
/// Renders nothing when no model is loaded.
struct LoadedTilesView: View {
    let vm: ModelCatalogViewModel
    let rotation: RotationStore

    var body: some View {
        if !vm.loadedModels.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Eyebrow("Loaded", color: Theme.textFaint, size: 9)
                    .padding(.horizontal, Theme.gutter)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Space.s) {
                        ForEach(vm.loadedModels) { item in
                            LoadedTile(item: item,
                                       isSelected: vm.selectedID == item.id,
                                       isPinned: rotation.isPinned(item.model.id),
                                       onSelect: { vm.selectedID = item.id },
                                       onEject: item.server.kind.canEject
                                           ? vm.onEject.map { eject in { await eject(item) } }
                                           : nil)
                        }
                    }
                    .padding(.horizontal, Theme.gutter)
                }
            }
            .padding(.top, Theme.Space.xl)
            .padding(.bottom, Theme.Space.snug)
        }
    }
}

private struct LoadedTile: View {
    let item: DiscoveredModel
    let isSelected: Bool
    /// In the user's rotation (⌥1–4); same mark as on table rows.
    let isPinned: Bool
    let onSelect: () -> Void
    /// nil where the endpoint can't unload models; the tile then has no eject.
    let onEject: (() async -> Void)?

    @State private var hovering = false
    @State private var ejecting = false

    private var name: String { item.model.shortName }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.tight) {
                    Circle()
                        .fill(Theme.green)
                        .frame(width: 5, height: 5)
                        .shadow(color: Theme.glows ? Theme.green.opacity(0.9) : .clear, radius: 4)
                    Text(name)
                        .font(Theme.metric(13))
                        .foregroundStyle(isSelected ? Theme.amberName : Theme.textMid)
                        .lineLimit(1)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Theme.textFaint)
                            .help("In your rotation (⌥1–4)")
                    }
                }
                Text(item.server.label)
                    .font(Theme.metric(10))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .padding(.leading, Theme.Space.m)
            }
            Spacer(minLength: 0)
            if let onEject, hovering || ejecting {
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
                .help("Unload model")
                .accessibilityLabel("Unload \(name)")
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.m)
        .frame(width: 200, height: 60)
        .background(
            isSelected ? Theme.amberFill : Theme.fill,
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isSelected ? Theme.amberBorder : Theme.line, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name) loaded on \(item.server.label)\(isPinned ? ", in your rotation" : "")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Unload") {
            guard let onEject, !ejecting else { return }
            ejecting = true
            Task { await onEject(); ejecting = false }
        }
    }
}
