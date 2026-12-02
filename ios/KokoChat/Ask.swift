import SwiftUI

// ask_user: the AI asks clarifying questions and waits. Same tool, args and answer text as the web.

struct AskQuestion: Identifiable {
    var id: String
    var question: String
    var type: String          // single | multi | text
    var options: [(label: String, description: String?)]
    var allowCustom: Bool
    var placeholder: String?
    var required: Bool
}

enum AskTool {
    static let spec = ToolSpec(
        name: "ask_user",
        description: "Ask the user one or more clarifying questions and WAIT for their answers before continuing. Use this whenever the request is ambiguous or key details are missing, instead of guessing or assuming. The user sees an interactive form (single choice, multiple choice, or free text).",
        parameters: obj(["questions": ["type": "array", "description": "One to four focused questions, asked together.", "items": [
            "type": "object",
            "properties": [
                "id": ["type": "string", "description": "Short unique id, e.g. \"style\"."],
                "question": ["type": "string", "description": "The question, phrased for the user."],
                "type": ["type": "string", "enum": ["single", "multi", "text"], "description": "single = pick one option, multi = pick several (checkboxes), text = free-form answer."],
                "options": ["type": "array", "description": "For single/multi: 2-6 sensible, distinct choices. Put the most likely first.", "items": ["type": "object", "properties": ["label": ["type": "string"], "description": ["type": "string", "description": "Optional short clarification."]], "required": ["label"]]],
                "allowCustomUserInput": ["type": "boolean", "description": "Let the user type their own answer instead of an option. Default true."],
                "placeholder": ["type": "string", "description": "Placeholder for text questions."],
            ],
            "required": ["question", "type"],
        ] as [String: Any]] as [String: Any]], ["questions"]))

    static let prompt = "You can use ask_user to ask the user clarifying questions. NEVER guess or silently assume when a request is ambiguous or missing key details that would change the result. For example, \"create a flask app\" could be a dashboard demo, a minimal app, a REST API, and so on, so call ask_user instead of picking one. Ask up to 4 related questions in ONE call. Use type \"single\" for choose-one (give 2-6 clear options, most likely first), \"multi\" for choose-several (features, tools), and \"text\" for free-form answers (names, details); keep allowCustomUserInput true so the user can write their own answer. Do not ask when the request is already clear, when the details are minor, or when you can reasonably infer them; and do not ask the same thing twice. Never ask clarifying questions as plain text in your reply; use ask_user. When ask_user returns, continue the task with the answers."

    /// Tolerant parser: models send strings or objects for options, omit ids, etc.
    static func normalize(_ raw: Any?) -> [AskQuestion] {
        guard let arr = raw as? [Any] else { return [] }
        var out: [AskQuestion] = []
        for (i, item) in arr.prefix(6).enumerated() {
            guard let q = item as? [String: Any] else { continue }
            let question = ((q["question"] as? String) ?? (q["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if question.isEmpty { continue }
            let options: [(label: String, description: String?)] = ((q["options"] as? [Any]) ?? []).compactMap { o in
                if let s = o as? String { return s.isEmpty ? nil : (s, nil) }
                guard let d = o as? [String: Any] else { return nil }
                let l = ((d["label"] as? String) ?? (d["title"] as? String) ?? (d["value"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
                return l.isEmpty ? nil : (l, d["description"] as? String)
            }.prefix(12).map { $0 }
            var type = ["single", "multi", "text"].contains(q["type"] as? String ?? "") ? q["type"] as! String : (options.isEmpty ? "text" : "single")
            if type != "text" && options.isEmpty { type = "text" }
            out.append(AskQuestion(id: (q["id"] as? String) ?? "q\(i + 1)", question: question, type: type, options: options,
                                   allowCustom: (q["allowCustomUserInput"] as? Bool) ?? (q["allowCustom"] as? Bool) ?? true,
                                   placeholder: q["placeholder"] as? String, required: (q["required"] as? Bool) ?? true))
        }
        return out
    }

    static func format(_ qs: [AskQuestion], _ a: [String: String]?) -> String {
        guard let a else { return "The user chose to skip the questions. Proceed with sensible defaults and clearly state the assumptions you made." }
        let lines = qs.enumerated().map { i, q in
            let t = (a[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(i + 1). \(q.question)\n   Answer: \(t.isEmpty ? "(no answer)" : t)"
        }
        return "The user answered your questions:\n\n\(lines.joined(separator: "\n"))\n\nContinue with the original request using these answers. Do not ask the same questions again."
    }
}

private struct Sel { var picked: [String] = []; var custom = ""; var customOn = false; var text = "" }

struct AskCard: View {
    @Environment(Store.self) private var store
    let block: Block
    @State private var sel: [String: Sel] = [:]

    private var qs: [AskQuestion] {
        let args = (try? JSONSerialization.jsonObject(with: Data(block.args.utf8))) as? [String: Any]
        return AskTool.normalize(args?["questions"])
    }
    private func answer(_ q: AskQuestion) -> String? {
        let s = sel[q.id] ?? Sel()
        if q.type == "text" { let t = s.text.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
        var items = s.picked
        let c = s.custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.customOn && !c.isEmpty { items.append(c) }
        if items.isEmpty { return nil }
        return q.type == "single" ? items.last : items.joined(separator: ", ")
    }

    var body: some View {
        let list = qs
        if block.status == "done" && !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label(block.skipped == true ? "Questions skipped" : "You answered", systemImage: "checkmark.circle.fill").font(.subheadline.weight(.medium)).foregroundStyle(.tint)
                if block.skipped != true {
                    ForEach(list) { q in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(q.question).font(.footnote).foregroundStyle(.secondary)
                            let a = block.answers?[q.id] ?? ""
                            Text(a.isEmpty ? "No answer" : a).font(.subheadline.weight(a.isEmpty ? .regular : .medium)).foregroundStyle(a.isEmpty ? .secondary : .primary)
                        }
                    }
                }
            }.card()
        } else if block.status == "error" {
            Label("Question cancelled", systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.secondary)
        } else if block.status == "running" && block.phase == "asking" && !list.isEmpty {
            form(list)
        } else {
            Text("Preparing questions…").font(.subheadline.weight(.medium)).shimmer()
        }
    }

    private func form(_ list: [AskQuestion]) -> some View {
        let missing = list.filter { $0.required && answer($0) == nil }.count
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.bubble").font(.title3).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) { Text("A few quick questions").font(.subheadline.weight(.semibold)); Text("Answer so I don't have to guess").font(.caption).foregroundStyle(.secondary) }
            }
            ForEach(Array(list.enumerated()), id: \.element.id) { i, q in question(q, i + 1) }
            HStack {
                Button("Skip") { store.submitAnswers(block.callId, nil) }.foregroundStyle(.secondary)
                Spacer()
                Button {
                    var a: [String: String] = [:]
                    for q in list { if let v = answer(q) { a[q.id] = v } }
                    store.submitAnswers(block.callId, a)
                } label: { Text("Continue").font(.subheadline.weight(.medium)).padding(.horizontal, 20).padding(.vertical, 9).background(Color.primary, in: Capsule()).foregroundStyle(Color(.systemBackground)) }
                .disabled(missing > 0).opacity(missing > 0 ? 0.3 : 1)
            }
        }.card()
    }

    private func question(_ q: AskQuestion, _ n: Int) -> some View {
        let multi = q.type == "multi"
        let binding = Binding(get: { sel[q.id] ?? Sel() }, set: { sel[q.id] = $0 })
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(n). \(q.question)").font(.subheadline.weight(.medium))
            if q.type != "text" { Text((multi ? "Select all that apply" : "Choose one") + (q.required ? "" : " · optional")).font(.caption).foregroundStyle(.secondary) }
            if q.type == "text" {
                TextField(q.placeholder ?? "Type your answer…", text: binding.text, axis: .vertical).lineLimit(1...5).padding(12).background(Theme.surface2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                ForEach(q.options, id: \.label) { o in
                    let on = binding.wrappedValue.picked.contains(o.label)
                    Button {
                        var s = binding.wrappedValue
                        if multi { if on { s.picked.removeAll { $0 == o.label } } else { s.picked.append(o.label) } } else { s.picked = [o.label]; s.customOn = false }
                        binding.wrappedValue = s
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: multi ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle")).foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(o.label).font(.subheadline.weight(.medium)).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                if let d = o.description { Text(d).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(on ? Color.accentColor.opacity(0.12) : Theme.surface2.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(on ? Color.accentColor.opacity(0.6) : Theme.line))
                    }.buttonStyle(.plain)
                }
                if q.allowCustom {
                    HStack(spacing: 10) {
                        Image(systemName: multi ? (binding.wrappedValue.customOn ? "checkmark.square.fill" : "square") : (binding.wrappedValue.customOn ? "largecircle.fill.circle" : "circle")).foregroundStyle(binding.wrappedValue.customOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        TextField("Input your own answer here", text: Binding(get: { binding.wrappedValue.custom }, set: { v in var s = binding.wrappedValue; s.custom = v; s.customOn = !v.isEmpty; if s.customOn && !multi { s.picked = [] }; binding.wrappedValue = s }))
                    }
                    .padding(12).background(Theme.surface2.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
                }
            }
        }
    }
}

private extension View {
    func card() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.line))
    }
}
