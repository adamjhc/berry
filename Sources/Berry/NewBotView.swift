import BerryCore
import SwiftUI

struct NewBotView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var responsibility = ""
    @State private var drafting = false
    @State private var error: String?
    @State private var draft: BotDraft?
    @State private var fields: ConfigFields?
    @State private var role = ""

    var engine: Engine { model.engine }

    static let examples = [
        "Watch my Slack messages and alert me for important things.",
        "Watch my PRs and if there's a conflict or review comment, trigger the relevant T3 Code thread to fix it.",
        "Help me prioritise my ongoing work: T3 threads, PRs and reviews, Slack asks and Jira issues assigned to me.",
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(draft == nil ? "New bot" : "Review \(fields?.title ?? "bot")").font(.title2.weight(.semibold))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            if draft == nil { describe } else { review }
        }
        .frame(width: 760, height: draft == nil ? 470 : 720)
    }

    var describe: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What should this bot be responsible for?").font(.headline)
            TextEditor(text: $responsibility)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 120)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            Text("For example").font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Self.examples, id: \.self) { e in
                    Button { responsibility = e } label: {
                        Text(e).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
            }
            Spacer()
            HStack {
                Text("Claude drafts the setup from berry's building blocks. You review it before anything runs.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if drafting { ProgressView().controlSize(.small) }
                Button(drafting ? "Drafting…" : "Draft bot") { runDraft() }
                    .buttonStyle(.borderedProminent)
                    .disabled(drafting || responsibility.trimmingCharacters(in: .whitespacesAndNewlines).count < 8)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    var review: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        HStack(spacing: -8) {
                            ForEach(["strawberry", "blueberry", "raspberry"], id: \.self) { BerryAvatar(berry: $0, size: 34) }
                        }
                        Text("berry picks a random berry for it when you create it.").foregroundStyle(.secondary)
                    }
                    if fields != nil {
                        ConfigEditor(fields: Binding(get: { fields! }, set: { fields = $0 }), engine: engine)
                    }
                    SectionBox(title: "Role", subtitle: "role.md — the bot's responsibility and rules. Edit freely.") {
                        TextEditor(text: $role)
                            .font(.system(.callout, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .frame(minHeight: 260)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(20)
            }
            Divider()
            HStack {
                Button("Back") { draft = nil }
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
                Spacer()
                Button("Create bot") { create() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(fields?.title.isEmpty ?? true)
            }
            .padding(16)
        }
    }

    func runDraft() {
        drafting = true
        error = nil
        let text = responsibility
        Task {
            do {
                if engine.settings.knownConnectors.isEmpty { await engine.probeConnectors() }
                let d = try await engine.draftBot(text)
                draft = d
                fields = ConfigFields(d)
                role = d.role
            } catch {
                self.error = error.localizedDescription
            }
            drafting = false
        }
    }

    func create() {
        guard var d = draft, let f = fields else { return }
        f.apply(to: &d)
        d.role = role
        do {
            let c = try engine.createBot(from: d)
            model.selection = .bot(c.id)
            model.tab = .activity
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
