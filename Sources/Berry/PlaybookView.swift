import AppKit
import BerryCore
import SwiftUI

struct PlaybookView: View {
    @Bindable var model: AppModel
    let bot: BotConfig
    @State private var role = ""
    @State private var memory = ""
    @State private var savedRole = ""
    @State private var savedMemory = ""
    @State private var history: [PlaybookCommit] = []
    @State private var selectedCommit: PlaybookCommit?
    @State private var proposalText = ""

    var engine: Engine { model.engine }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let p = engine.pendingRoleProposals[bot.id] {
                    proposal(p)
                }
                SectionBox(title: "Role", subtitle: "role.md — the responsibility and rules. The bot can only propose changes; you approve them.") {
                    editor($role, minHeight: 220)
                    HStack {
                        Spacer()
                        Button("Revert") { role = savedRole }.disabled(role == savedRole)
                        Button("Save role") { engine.saveRole(bot.id, role); load() }
                            .buttonStyle(.borderedProminent).disabled(role == savedRole)
                    }
                }
                SectionBox(title: "Memory", subtitle: "memory.md — lessons the bot has learned. It edits this itself; so can you.") {
                    editor($memory, minHeight: 160)
                    HStack {
                        Spacer()
                        Button("Revert") { memory = savedMemory }.disabled(memory == savedMemory)
                        Button("Save memory") { engine.saveMemory(bot.id, memory); load() }
                            .buttonStyle(.borderedProminent).disabled(memory == savedMemory)
                    }
                }
                SectionBox(title: "History", subtitle: "Every change to the playbook is a commit. Restore any point to undo teaching.") {
                    if history.isEmpty { Text("No history yet.").foregroundStyle(.secondary) }
                    ForEach(history.prefix(60)) { c in
                        HStack(alignment: .firstTextBaseline) {
                            Text(c.message).lineLimit(1)
                            Spacer()
                            Text(c.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                            Button("Diff") { selectedCommit = c }.buttonStyle(.link)
                            Button("Restore") {
                                if engine.revertPlaybook(bot.id, to: c.sha) { load() }
                            }
                            .buttonStyle(.link)
                            .help("Restore role.md and memory.md to how they were after this change")
                        }
                        .font(.callout)
                    }
                    HStack {
                        Spacer()
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([engine.paths.botDir(bot.id).appendingPathComponent("role.md")])
                        }
                        .buttonStyle(.link)
                    }
                }
            }
            .padding(20)
        }
        .onAppear(perform: load)
        .onChange(of: engine.revision) { _, _ in refreshIfClean() }
        .sheet(item: $selectedCommit) { c in
            DiffSheet(title: c.message, diff: engine.playbooks.diff(sha: c.sha, id: bot.id))
        }
    }

    func editor(_ text: Binding<String>, minHeight: CGFloat) -> some View {
        TextEditor(text: text)
            .font(.system(.callout, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(8)
            .frame(minHeight: minHeight)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
    }

    @ViewBuilder
    func proposal(_ p: RoleProposal) -> some View {
        SectionBox(title: "\(bot.displayName) proposes a new role", subtitle: p.reason) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading) {
                    Text("Current").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView { Text(savedRole).font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                        .frame(height: 220).padding(8)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading) {
                    Text("Proposed (editable)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    editor($proposalText, minHeight: 220).frame(height: 236)
                }
            }
            HStack {
                Spacer()
                Button("Decline") { engine.decideRoleProposal(p.id, approve: false); load() }
                Button("Approve") { engine.decideRoleProposal(p.id, approve: true, editedRole: proposalText); load() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.berry(bot.berry).opacity(0.6), lineWidth: 1.5))
        .onAppear { proposalText = p.newRole }
        .onChange(of: p.id) { _, _ in proposalText = p.newRole }
    }

    func load() {
        savedRole = engine.role(bot.id)
        savedMemory = engine.memory(bot.id)
        role = savedRole
        memory = savedMemory
        history = engine.playbooks.history(bot.id)
    }

    func refreshIfClean() {
        let r = engine.role(bot.id), m = engine.memory(bot.id)
        if role == savedRole { role = r }
        if memory == savedMemory { memory = m }
        savedRole = r
        savedMemory = m
        history = engine.playbooks.history(bot.id)
    }
}

struct DiffSheet: View {
    let title: String
    let diff: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                        Text(String(line).isEmpty ? " " : String(line))
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(line.hasPrefix("+") && !line.hasPrefix("+++") ? Color.green.opacity(0.15)
                                        : line.hasPrefix("-") && !line.hasPrefix("---") ? Color.red.opacity(0.15) : .clear)
                    }
                }
                .textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(width: 720, height: 520)
    }
}
