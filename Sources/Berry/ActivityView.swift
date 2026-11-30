import AppKit
import BerryCore
import SwiftUI

struct ActivityView: View {
    @Bindable var model: AppModel
    let bot: BotConfig
    @State private var runs: [RunRecord] = []
    @State private var alerts: [Alert] = []
    @State private var events: [BotEvent] = []
    @State private var findings: [Finding] = []
    @State private var expandedRun: String?

    var engine: Engine { model.engine }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let board = engine.boards[bot.id] {
                    SectionBox(title: board.title, subtitle: "Updated \(board.updatedAt.formatted(.relative(presentation: .named)))") {
                        if board.items.isEmpty { Text("Empty").foregroundStyle(.secondary) }
                        ForEach(board.items) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(item.rank)").font(.callout.monospacedDigit().weight(.semibold))
                                    .frame(width: 22, height: 22)
                                    .background(Palette.berry(bot.berry).opacity(0.15), in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    if let url = item.url.flatMap(URL.init(string:)) {
                                        Link(item.title, destination: url).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                                    } else {
                                        Text(item.title).font(.body.weight(.medium))
                                    }
                                    if let r = item.reason { Text(r).font(.callout).foregroundStyle(.secondary) }
                                }
                            }
                        }
                        if let note = board.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    }
                }

                if let rt = engine.runtime[bot.id], rt.isRunning {
                    SectionBox(title: "Working now", subtitle: rt.runningTrigger.map { "Triggered by \($0.rawValue)" }) {
                        LiveRunLog(items: engine.liveItems[bot.id] ?? [])
                    }
                }

                SectionBox(title: "Runs", subtitle: "Autonomous runs, newest first") {
                    if runs.isEmpty { Text("No runs yet.").foregroundStyle(.secondary) }
                    ForEach(runs) { r in
                        RunRow(run: r, expanded: expandedRun == r.id, transcript: engine.paths.runTranscript(bot: bot.id, run: r.id)) {
                            expandedRun = expandedRun == r.id ? nil : r.id
                        }
                    }
                }

                SectionBox(title: "Alerts") {
                    if alerts.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                    ForEach(alerts) { a in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            LevelTag(level: a.level, kind: a.kind)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.title).font(.callout)
                                if !a.body.isEmpty { Text(a.body).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                            }
                            Spacer()
                            Text(a.state == .resolved ? (a.resolution ?? "done") : a.state.rawValue)
                                .font(.caption).foregroundStyle(a.resolution == "not important" ? .orange : .secondary)
                            Text(a.createdAt, style: .relative).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }

                SectionBox(title: "Events", subtitle: "What woke this bot") {
                    if events.isEmpty { Text("No events yet.").foregroundStyle(.secondary) }
                    ForEach(events) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: icon(e.source)).foregroundStyle(.secondary).frame(width: 16)
                            Text(e.summary).font(.callout).lineLimit(2)
                            Spacer()
                            Text(e.runId == nil ? "pending" : "handled").font(.caption).foregroundStyle(e.runId == nil ? .orange : .secondary)
                            Text(e.createdAt, style: .relative).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }

                SectionBox(title: "Findings", subtitle: "Shared with the other berries") {
                    if findings.isEmpty { Text("None published.").foregroundStyle(.secondary) }
                    ForEach(findings) { f in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(f.title).font(.callout.weight(.medium))
                                if f.importance == "high" { Text("high").font(.caption2).foregroundStyle(.red) }
                                Spacer()
                                Text(f.createdAt, style: .relative).font(.caption).foregroundStyle(.tertiary)
                            }
                            Text(f.body).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                }
            }
            .padding(20)
        }
        .onAppear(perform: load)
        .onChange(of: engine.revision) { _, _ in load() }
    }

    func load() {
        runs = engine.store.runs(bot: bot.id, limit: 40).filter { $0.trigger != .chat }
        alerts = engine.store.alerts(bot: bot.id, limit: 40)
        events = engine.store.events(bot: bot.id, limit: 40)
        findings = engine.store.findings(bot: bot.id, sinceHours: 24 * 14, limit: 30)
    }

    func icon(_ source: String) -> String {
        switch source {
        case "github": return "arrow.triangle.pull"
        case "slack": return "number"
        case "approval": return "checkmark.seal"
        default: return "bolt"
        }
    }
}

struct RunRow: View {
    let run: RunRecord
    let expanded: Bool
    let transcript: URL
    var toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: statusIcon).foregroundStyle(statusColor)
                Text(triggerLabel).font(.callout.weight(.medium))
                if run.eventCount > 0 { Text("· \(run.eventCount) event\(run.eventCount == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary) }
                Text(run.summary ?? run.error ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let end = run.endedAt {
                    Text(duration(end.timeIntervalSince(run.startedAt))).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                }
                Text(run.startedAt, style: .relative).font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let s = run.summary, !s.isEmpty { MarkdownText(text: s).font(.callout) }
                    if let e = run.error, !e.isEmpty { Text(e).font(.caption.monospaced()).foregroundStyle(.red).textSelection(.enabled) }
                    if FileManager.default.fileExists(atPath: transcript.path) {
                        Button("Open transcript") { NSWorkspace.shared.open(transcript) }.buttonStyle(.link).font(.caption)
                    }
                }
                .padding(.leading, 24)
            }
        }
    }

    var triggerLabel: String {
        switch run.trigger {
        case .heartbeat: return "Heartbeat"
        case .events: return "Events"
        case .manual: return "Run now"
        case .chat: return "Chat"
        case .approval: return "Approval"
        case .first: return "First run"
        }
    }

    var statusIcon: String {
        switch run.status {
        case .running: return "circle.dotted"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .rateLimited: return "hourglass"
        case .cancelled: return "stop.circle"
        }
    }

    var statusColor: Color {
        switch run.status {
        case .running: return .blue
        case .succeeded: return .green
        case .failed: return .red
        case .rateLimited: return .orange
        case .cancelled: return .gray
        }
    }

    func duration(_ s: TimeInterval) -> String {
        s < 60 ? "\(Int(s))s" : "\(Int(s / 60))m \(Int(s) % 60)s"
    }
}

struct LiveRunLog: View {
    let items: [StreamItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.suffix(30).enumerated()), id: \.offset) { _, item in
                switch item {
                case .text(let t): Text(t).font(.callout).lineLimit(6)
                case .toolUse(let name, let input):
                    Label("\(prettyTool(name)) \(input.prefix(140))", systemImage: "wrench.and.screwdriver")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                case .toolResult(let isError, let text):
                    if isError { Text(text.prefix(200)).font(.caption).foregroundStyle(.red).lineLimit(2) }
                default: EmptyView()
                }
            }
            ProgressView().controlSize(.small)
        }
    }
}
