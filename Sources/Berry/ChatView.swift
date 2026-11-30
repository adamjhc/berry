import BerryCore
import SwiftUI

struct ChatView: View {
    @Bindable var model: AppModel
    let bot: BotConfig
    @State private var draft = ""
    @State private var messages: [ChatMessage] = []
    @FocusState private var focused: Bool

    var engine: Engine { model.engine }
    var busy: Bool { engine.chatBusy.contains(bot.id) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if messages.isEmpty && !busy {
                            intro
                        }
                        ForEach(messages) { m in
                            ChatBubble(message: m, berry: bot.berry).id(m.id)
                        }
                        if busy {
                            LiveReply(items: engine.chatLive[bot.id] ?? [], berry: bot.berry).id("live")
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(20)
                }
                .onChange(of: messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom") } }
                .onChange(of: engine.chatLive[bot.id]?.count ?? 0) { _, _ in proxy.scrollTo("bottom") }
                .onAppear { proxy.scrollTo("bottom") }
            }
            Divider()
            composer
        }
        .onAppear(perform: reload)
        .onChange(of: engine.revision) { _, _ in reload() }
        .onAppear {
            if let prefill = model.chatPrefill[bot.id] {
                draft = prefill
                model.chatPrefill[bot.id] = nil
            }
            focused = true
        }
    }

    func reload() { messages = engine.chatMessages(bot.id) }

    var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                BerryAvatar(berry: bot.berry, size: 30)
                Text("Hi, I'm \(bot.displayName).").font(.headline)
            }
            Text("Ask me what I'm up to, tell me to do something now, or teach me. When you correct me I'll save it to my memory, and if my job itself should change I'll propose an edit to my role for you to approve.")
                .foregroundStyle(.secondary)
            HStack {
                ForEach(["What are you watching right now?", "Run your checks now and tell me what you find.", "What have you learned so far?"], id: \.self) { s in
                    Button(s) { send(s) }.buttonStyle(.bordered).controlSize(.small)
                }
            }
        }
        .padding(16)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }

    var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message \(bot.displayName)…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($focused)
                .onSubmit { send(draft) }
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            if busy {
                Button { engine.stopChat(bot.id) } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                    .buttonStyle(.borderless).help("Stop")
            } else {
                Button { send(draft) } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.borderless)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            Menu {
                Button("New conversation") { engine.resetChat(bot.id); reload() }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(14)
    }

    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !busy else { return }
        draft = ""
        engine.sendChat(bot.id, t)
        reload()
    }
}

struct ChatBubble: View {
    let message: ChatMessage
    let berry: String

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 80)
                MarkdownText(text: message.text)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            }
        case .bot:
            HStack(alignment: .top, spacing: 10) {
                BerryAvatar(berry: berry, size: 24)
                MarkdownText(text: message.text)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                Spacer(minLength: 60)
            }
        case .tool:
            Label(toolLabel(message.text), systemImage: "leaf")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.leading, 34)
        case .error:
            Label(message.text, systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange)
                .padding(.leading, 34)
        }
    }

    func toolLabel(_ text: String) -> String {
        if text.hasPrefix("update_memory") { return "Saved to memory" + detail(text) }
        if text.hasPrefix("propose_role_edit") { return "Proposed a role change — review it in Playbook" }
        if text.hasPrefix("notify") { return "Sent a notification" + detail(text) }
        if text.hasPrefix("update_board") { return "Updated board" }
        if text.hasPrefix("publish_finding") { return "Published a finding" }
        if text.hasPrefix("schedule_next_wake") { return "Rescheduled next heartbeat" }
        if text.hasPrefix("request_approval") { return "Asked for your approval" }
        return text
    }

    func detail(_ t: String) -> String {
        guard let v = JSONValue.parse(String(t.drop { $0 != "{" })) else { return "" }
        if let s = v["summary"]?.string ?? v["title"]?.string { return ": \(s)" }
        return ""
    }
}

struct LiveReply: View {
    let items: [StreamItem]
    let berry: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            BerryAvatar(berry: berry, size: 24)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    switch item {
                    case .toolUse(let name, let input):
                        Label("\(prettyTool(name)) \(input.prefix(120))", systemImage: "wrench.and.screwdriver")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    case .text(let t):
                        MarkdownText(text: t)
                    default:
                        EmptyView()
                    }
                }
                ProgressView().controlSize(.small)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            Spacer(minLength: 60)
        }
    }
}

func prettyTool(_ name: String) -> String {
    if name.hasPrefix("mcp__berry__") { return String(name.dropFirst("mcp__berry__".count)) }
    if name.hasPrefix("mcp__") { return name.replacingOccurrences(of: "mcp__", with: "").replacingOccurrences(of: "__", with: " › ") }
    return name
}
