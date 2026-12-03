import SwiftUI

struct Todo: Codable, Identifiable, Hashable {
    var id: String
    var content: String
    var status: String   // pending | in_progress | completed
}

/// todo_write: a visible task list the AI keeps up to date. Same tool, args and wording as the web.
enum TodoTool {
    static let spec = ToolSpec(
        name: "todo_write",
        description: "Keep a visible task list for the current job. The user sees it above the message box and updates as you work. Use it for any task with 3 or more steps: write the plan first, then call it again every time something changes. Always send the COMPLETE list (it replaces the previous one). Each item has content (an imperative step such as \"Add the login route\") and a status: pending, in_progress or completed. Keep exactly one item in_progress while you work on it, set it to completed as soon as it is truly done (tested, not just written), and add steps you discover along the way. Do not use it for a one-step request or a simple question.",
        parameters: obj(["todos": ["type": "array", "description": "The full list, in order.", "items": ["type": "object", "properties": ["content": ["type": "string"], "status": ["type": "string", "enum": ["pending", "in_progress", "completed"]]], "required": ["content", "status"]] as [String: Any]] as [String: Any]], ["todos"]))
    static let prompt = "For any job with 3 or more distinct steps (building something, multi-part research, a long analysis), start by calling todo_write with your plan, then call it again whenever something changes, always sending the complete list. Mark one step in_progress while you work on it and completed the moment it is really done, and add steps you discover. Skip it for simple one-step requests and quick questions. The user watches this list above their message box, so keep the wording short and concrete."

    @MainActor static func run(_ a: [String: Any], store: Store, chatId: String, msgId: String, callId: String) throws -> String {
        guard let raw = a["todos"] as? [[String: Any]], !raw.isEmpty else { throw IntegrationError(message: "Pass the complete list in \"todos\", for example [{\"content\":\"Read the code\",\"status\":\"in_progress\"}].") }
        let prev = store.chat(chatId)?.todos ?? []
        var todos: [Todo] = raw.prefix(30).enumerated().compactMap { (i, t) -> Todo? in
            let content = String(((t["content"] as? String) ?? (t["text"] as? String) ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
            if content.isEmpty { return nil }
            let st = ["pending", "in_progress", "completed"].contains(t["status"] as? String ?? "") ? t["status"] as! String : "pending"
            return Todo(id: prev.first { $0.content == content }?.id ?? "t" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36) + String(i), content: content, status: st)
        }
        if todos.isEmpty { throw IntegrationError(message: "Every item needs \"content\".") }
        var seen = false
        for i in todos.indices where todos[i].status == "in_progress" { if seen { todos[i].status = "pending" }; seen = true }
        if let ci = store.chatIndex(chatId) { store.chats[ci].todos = todos }
        store.mutate(chatId, msgId) { m in if let i = m.blocks.firstIndex(where: { $0.callId == callId }) { m.blocks[i].todos = todos } }
        let done = todos.filter { $0.status == "completed" }.count
        let cur = todos.first { $0.status == "in_progress" }, next = todos.first { $0.status == "pending" }
        if done == todos.count { return "All \(todos.count) tasks are completed." }
        return "Task list updated: \(done) of \(todos.count) done." + (cur.map { " In progress: \($0.content)." } ?? " Nothing is marked in progress: mark the step you are starting.") + (cur == nil ? next.map { " Next: \($0.content)." } ?? "" : "") + " Keep going, and update the list as soon as a step is finished."
    }
}

private struct TodoMark: View {
    let status: String
    var body: some View {
        switch status {
        case "completed": Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
        case "in_progress": Image(systemName: "circle.inset.filled").foregroundStyle(.tint)
        default: Image(systemName: "circle").foregroundStyle(.secondary)
        }
    }
}

private struct TodoRows: View {
    let todos: [Todo]
    var onToggle: ((Todo) -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(todos) { t in
                Button { onToggle?(t) } label: {
                    HStack(alignment: .top, spacing: 8) {
                        TodoMark(status: t.status).font(.system(size: 16))
                        Text(t.content).font(.subheadline.weight(t.status == "in_progress" ? .medium : .regular)).multilineTextAlignment(.leading)
                            .foregroundStyle(t.status == "completed" ? Color.secondary : .primary).strikethrough(t.status == "completed")
                        Spacer(minLength: 0)
                    }
                }.buttonStyle(.plain).disabled(onToggle == nil)
            }
        }
    }
}

/// The list as the AI wrote it at that moment, shown in the reply.
struct TodoCard: View {
    let block: Block
    var body: some View {
        if let todos = block.todos {
            let done = todos.filter { $0.status == "completed" }.count
            VStack(alignment: .leading, spacing: 8) {
                HStack { Label(done == todos.count ? "All tasks done" : "Task list", systemImage: "checklist").font(.subheadline.weight(.medium)); Spacer(); Text("\(done) of \(todos.count)").font(.caption).foregroundStyle(.secondary) }
                ProgressView(value: Double(done), total: Double(max(1, todos.count))).tint(.accentColor)
                TodoRows(todos: todos)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line))
        } else if block.status == "running" {
            Text("Planning the steps…").font(.subheadline.weight(.medium)).shimmer()
        }
    }
}

/// The current list, pinned above the message box. Tap a step to check or uncheck it yourself.
struct TodoPanel: View {
    @Environment(Store.self) private var store
    let chatId: String
    @State private var open = true
    var body: some View {
        if let todos = store.chat(chatId)?.todos, !todos.isEmpty {
            let done = todos.filter { $0.status == "completed" }.count
            let cur = todos.first { $0.status == "in_progress" } ?? todos.first { $0.status == "pending" }
            VStack(alignment: .leading, spacing: 8) {
                Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checklist").foregroundStyle(.tint)
                        Text(done == todos.count ? "All tasks done" : (cur?.content ?? "Tasks")).font(.subheadline.weight(.medium)).lineLimit(1)
                        Spacer()
                        Text("\(done)/\(todos.count)").font(.caption).foregroundStyle(.secondary)
                        Image(systemName: open ? "chevron.down" : "chevron.up").font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
                if open {
                    TodoRows(todos: todos) { t in toggle(t) }
                    HStack { Spacer(); Button("Clear", role: .destructive) { if let ci = store.chatIndex(chatId) { store.chats[ci].todos = nil; store.touch(chatId) } }.font(.caption) }
                }
            }
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line))
            .padding(.horizontal, 12).padding(.bottom, 4)
        }
    }
    private func toggle(_ t: Todo) {
        guard let ci = store.chatIndex(chatId), let i = store.chats[ci].todos?.firstIndex(where: { $0.id == t.id }) else { return }
        store.chats[ci].todos![i].status = t.status == "completed" ? "pending" : "completed"
        store.touch(chatId)
    }
}
