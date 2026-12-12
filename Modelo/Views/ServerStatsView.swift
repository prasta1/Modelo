import SwiftUI
import SwiftData

/// Per-server inference stats with a horizontal server pill strip at the top.
/// Clicking a pill selects that server; the dashboard below shows its live metrics
/// derived from `UsageRecord` history, `ServerRegistry`, and `ServerMonitor`.
struct ServerStatsView: View {
    @Binding var endpointFilter: UUID?
    var onChat: ((DiscoveredModel) -> Void)? = nil
    @Query(sort: \Server.sortOrder) private var servers: [Server]
    @Environment(ServerRegistry.self) private var registry
    @Environment(ServerMonitor.self) private var monitor

    private var activeServers: [Server] { servers.filter { !$0.isPaused } }

    private var selectedServer: Server? {
        activeServers.first { $0.id == endpointFilter } ?? activeServers.first
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Theme.windowBG.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                pillStrip
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.top, Theme.Space.snug)
                    .padding(.bottom, Theme.Space.snug)

                Divider().overlay(Theme.line)

                if let server = selectedServer {
                    ServerStatsDashboard(
                        server: server,
                        status: registry.status(for: server),
                        latency: registry.latency(for: server),
                        snapshot: monitor.snapshot(for: server),
                        onChat: onChat
                    )
                } else {
                    noServersState
                }
            }
        }
    }

    // MARK: - Pill strip

    private var pillStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.s) {
                ForEach(activeServers) { server in
                    ServerPill(
                        server: server,
                        status: registry.status(for: server),
                        // Compare against selectedServer (falls back to first active) rather than
                        // seeding endpointFilter onAppear — writing the shared filter here
                        // silently filtered the Models launcher too.
                        isActive: selectedServer?.id == server.id
                    ) {
                        endpointFilter = server.id
                    }
                }
            }
            .hideScrollIndicators()
        }
    }

    private var noServersState: some View {
        VStack(spacing: Theme.Space.m) {
            Image(systemName: "server.rack")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.textFaint)
            Text("No servers configured.\nAdd one in Settings.")
                .font(.mono(11))
                .foregroundStyle(Theme.textFaint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Server pill

private struct ServerPill: View {
    let server: Server
    let status: ServerStatus
    let isActive: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.xs) {
                StatusLED(status: status, size: 5)
                Text(server.label)
                    .font(Theme.label(9))
                    .tracking(0.8)
                    .textCase(.uppercase)
                    .foregroundStyle(isActive ? Theme.amber : Theme.textDim)
            }
            .padding(.horizontal, Theme.Space.s)
            .padding(.vertical, Theme.Space.xs)
            .background(
                isActive ? Theme.amberFill : (hovering ? Theme.fillHi : Color.clear),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    isActive ? Theme.amberBorder : Theme.line,
                    lineWidth: 1
                )
            )
            .animation(.easeOut(duration: 0.12), value: isActive)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Data container (runs the per-server SwiftData query)

private struct ServerStatsDashboard: View {
    let server: Server
    let status: ServerStatus
    let latency: Double?
    let snapshot: ModelSnapshot?
    var onChat: ((DiscoveredModel) -> Void)? = nil
    @Query private var records: [UsageRecord]

    init(server: Server, status: ServerStatus, latency: Double?, snapshot: ModelSnapshot?,
         onChat: ((DiscoveredModel) -> Void)? = nil) {
        self.server = server
        self.status = status
        self.latency = latency
        self.snapshot = snapshot
        self.onChat = onChat
        let label = server.label
        _records = Query(
            filter: #Predicate<UsageRecord> { $0.serverLabel == label },
            sort: \UsageRecord.timestamp, order: .reverse
        )
    }

    var body: some View {
        let rollup = InferenceRollup.compute(from: Array(records.prefix(20)).reversed())
        ServerStatsDashboardPanel(
            server: server,
            status: status,
            latency: latency,
            snapshot: snapshot,
            rollup: rollup,
            onChat: onChat
        )
    }
}

// MARK: - Dashboard panel

private struct ServerStatsDashboardPanel: View {
    let server: Server
    let status: ServerStatus
    let latency: Double?
    let snapshot: ModelSnapshot?
    let rollup: InferenceRollup
    var onChat: ((DiscoveredModel) -> Void)? = nil
    @Environment(ReachabilityMonitor.self) private var reachabilityMonitor

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                header
                metricTiles
                if rollup.requestCount > 0 {
                    inferenceStats
                } else {
                    noRequestsLabel
                }
                modelsSection
            }
            .padding(.horizontal, 28)
            .padding(.vertical, Theme.Space.xl)
            .hideScrollIndicators()
        }
        .scrollIndicators(.hidden)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Theme.Space.snug) {
            StatusLED(status: status, size: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(server.label)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textHi)
                Text(hostSubtitle)
                    .font(.mono(10))
                    .foregroundStyle(Theme.textDim)
            }
            Spacer(minLength: 0)
            statusBadge
            Button {
                Task { await reachabilityMonitor.checkOnce(server) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
            }
            .buttonStyle(.plain)
            .help("Retry \(server.label)")
        }
    }

    private var hostSubtitle: String {
        switch server.kind {
        case .lmStudio, .llamaCpp, .llamaSwap, .oMLX, .mlxServe, .ollama, .exo: return "\(server.host):\(server.port)"
        case .custom: return server.baseURL.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression)
        case .appleIntelligence: return "On-device"
        case .cloudAPI:   return URL(string: server.host)?.host ?? server.host
        case .openRouter: return "openrouter.ai"
        case .nous:       return "inference-api.nousresearch.com"
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if server.isPaused {
            Text("PAUSED")
                .font(.mono(9)).tracking(1)
                .foregroundStyle(Theme.textDim)
        } else {
            Text(status.displayLabel)
                .font(.mono(9)).tracking(1)
                .foregroundStyle(status == .online ? Theme.green : Theme.textDim)
        }
    }

    // MARK: Metric tiles

    private var metricTiles: some View {
        Grid(horizontalSpacing: 16, verticalSpacing: 0) {
            GridRow {
                StatTile(label: "LATENCY",    value: latency.map { "\(Int($0)) ms" } ?? "—")
                StatTile(label: "MODELS",     value: snapshot.map { "\($0.models.count)" } ?? "—")
                StatTile(label: "REQUESTS",   value: rollup.requestCount > 0 ? "\(rollup.requestCount)" : "—")
                StatTile(label: "THROUGHPUT", value: rollup.avgTokPerSec.map { String(format: "%.0f t/s", $0) } ?? "—")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, Theme.Space.l)
        .background(Theme.fgTint.opacity(0.018), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(Theme.line))
    }

    // MARK: Inference stats

    private var inferenceStats: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: Theme.Space.snug) {
                MetricStat(
                    label: "Decode Speed · tok/s",
                    last: rollup.lastTokPerSec.map { String(format: "%.0f", $0) },
                    avg:  rollup.avgTokPerSec.map  { String(format: "%.0f", $0) },
                    peak: rollup.peakTokPerSec.map { String(format: "%.0f", $0) }
                )
                if !rollup.tokPerSecHistory.isEmpty {
                    ThroughputChart(values: rollup.tokPerSecHistory)
                        .frame(height: 80)
                }
            }

            Divider().overlay(Theme.line)

            VStack(alignment: .leading, spacing: Theme.Space.snug) {
                MetricStat(
                    label: "Time to First Token · s",
                    last: rollup.lastTTFTms.map { String(format: "%.2f", Double($0) / 1000) },
                    avg:  rollup.avgTTFTms.map  { String(format: "%.2f", $0 / 1000) },
                    peak: rollup.peakTTFTms.map { String(format: "%.2f", Double($0) / 1000) }
                )
                if !rollup.ttftHistory.isEmpty {
                    TTFTChart(values: rollup.ttftHistory)
                        .frame(height: 80)
                }
            }

            Divider().overlay(Theme.line)

            HStack(spacing: Theme.Space.xl) {
                miniStat("Requests",   value: "\(rollup.requestCount)")
                if let p = rollup.lastPromptTokens    { miniStat("Prefill",    value: "\(p) t") }
                if let c = rollup.lastCompletionTokens { miniStat("Completion", value: "\(c) t") }
            }
        }
    }

    private var noRequestsLabel: some View {
        Text("No requests this session")
            .font(.mono(11))
            .foregroundStyle(Theme.textFaint)
            .padding(.vertical, Theme.Space.xs)
    }

    // MARK: Loaded models

    @ViewBuilder
    private var modelsSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.snug) {
            Eyebrow("Loaded Models")
            if let models = snapshot?.models, !models.isEmpty {
                ForEach(models, id: \.id) { model in
                    LoadedModelRow(
                        model: model,
                        onChat: onChat == nil ? nil : {
                            onChat?(DiscoveredModel(server: server, model: model))
                        }
                    )
                }
            } else if server.kind.isLocal {
                NoModelRow()
            } else {
                Text("Cloud endpoint — no live model snapshot")
                    .font(.mono(10))
                    .foregroundStyle(Theme.textFaint)
            }
        }
    }

    private func miniStat(_ heading: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.hair) {
            Text(heading.uppercased())
                .font(Theme.label(9))
                .tracking(0.8)
                .foregroundStyle(Theme.textFaint)
            Text(value)
                .font(.mono(15))
                .foregroundStyle(Theme.textHi)
                .monospacedDigit()
        }
    }
}

// MARK: - Stat tile

private struct StatTile: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(label)
                .font(Theme.label(9)).tracking(0.8)
                .foregroundStyle(Theme.textFaint)
            Text(value)
                .font(.mono(13))
                .foregroundStyle(Theme.textHi)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
