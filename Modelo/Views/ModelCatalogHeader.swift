import SwiftUI

/// Band 1: one row holding the page title, search field, provider count and
/// refresh button — the title used to sit in its own band above the search.
struct ModelCatalogHeader: View {
    @Bindable var vm: ModelCatalogViewModel
    var onRefresh: (() async -> Void)? = nil
    @FocusState.Binding var searchFocused: Bool

    @State private var isRefreshing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.Space.m) {
                Text("Models")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textHi)
                searchField
                    .frame(maxWidth: .infinity)
                let n = vm.groupedRemote.count
                if n > 0 {
                    Text("\(n) provider\(n == 1 ? "" : "s")")
                        .font(Theme.metric(10))
                        .foregroundStyle(Theme.textFaint)
                        .fixedSize()
                }
                if let onRefresh {
                    // "Prices updated 3h ago", or "Prices out of date" once they're hidden.
                    if vm.anyPriced {
                        Text(vm.pricesFresh
                             ? vm.pricesRefreshedAt.map { ModelPricing.ageText(refreshedAt: $0, now: Date()) } ?? ""
                             : "Prices out of date")
                            .font(Theme.metric(10))
                            .foregroundStyle(vm.pricesFresh ? Theme.textFaint : Theme.amber)
                            .fixedSize()
                    }
                    refreshButton(onRefresh)
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, Theme.Space.m)

            if searchFocused {
                Text("Try ctx>200k · tools · speed>85 to filter by spec")
                    .font(Theme.metric(9))
                    .foregroundStyle(Theme.textFaint.opacity(0.5))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.gutter)
                    .padding(.bottom, Theme.Space.s)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: searchFocused)
    }

    // MARK: – Search field

    private var searchField: some View {
        HStack(spacing: Theme.Space.s) {
            Text("⌕")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textFaint)

            TextField("Search models", text: $vm.searchQuery)
                .textFieldStyle(.plain)
                .font(Theme.metric(11))
                .foregroundStyle(Theme.textMid)
                .focused($searchFocused)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.snug)
        .padding(.vertical, Theme.Space.s)
        .background(Theme.sidebarBG, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.line, lineWidth: 1)
        )
    }

    // MARK: – Refresh button

    private func refreshButton(_ action: @escaping () async -> Void) -> some View {
        Button {
            isRefreshing = true
            Task { await action(); isRefreshing = false }
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textDim)
                .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                .animation(
                    isRefreshing
                        ? .linear(duration: 0.8).repeatForever(autoreverses: false)
                        : .default,
                    value: isRefreshing
                )
        }
        .buttonStyle(.plain)
        .frame(width: 30, height: 30)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.line, lineWidth: 1)
        )
        .disabled(isRefreshing)
    }
}
