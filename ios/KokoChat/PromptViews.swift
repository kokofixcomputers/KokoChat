import SwiftUI

// MARK: - Wrapping layout

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > w && x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height); maxX = max(maxX, x)
        }
        return CGSize(width: min(w, maxX), height: y + rowH)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > b.maxX && x > b.minX { x = b.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}

func prettyKey(_ k: String) -> String { k.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ") }

struct SlashChip: View {
    let slash: String
    var body: some View {
        Text("/\(slash)").font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - The command box above the message field

struct CmdState: Equatable {
    var prompt: Prompt
    var values: [String: String] = [:]
}

struct CommandPanel: View {
    @Binding var state: CmdState
    var onClose: (() -> Void)?

    var body: some View {
        let fields = PromptEngine.fields(state.prompt.text, state.prompt.fields)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SlashChip(slash: state.prompt.slash)
                Text(state.prompt.name).font(.footnote.weight(.medium)).lineLimit(1)
                Spacer()
                if let onClose { Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 24, height: 24) } }
            }
            if !fields.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(fields, id: \.key) { f in
                        if f.kind == "select" {
                            Menu {
                                ForEach(f.options, id: \.self) { o in Button { state.values[f.key] = o } label: { if (state.values[f.key] ?? f.def) == o { Label(o, systemImage: "checkmark") } else { Text(o) } } }
                            } label: {
                                HStack(spacing: 5) {
                                    Text(prettyKey(f.key)).foregroundStyle(Theme.muted)
                                    Text(state.values[f.key] ?? f.def).fontWeight(.medium).foregroundStyle(.primary)
                                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(Theme.faint)
                                }.font(.footnote).padding(.horizontal, 11).padding(.vertical, 7).background(Theme.surface, in: Capsule()).overlay(Capsule().stroke(Theme.line))
                            }
                        } else {
                            HStack(spacing: 6) {
                                Text(prettyKey(f.key)).font(.caption.weight(.medium)).foregroundStyle(Theme.muted)
                                TextField(f.def.isEmpty ? "optional" : f.def, text: Binding(get: { state.values[f.key] ?? "" }, set: { state.values[f.key] = $0 }))
                                    .font(.footnote).frame(minWidth: 60, maxWidth: 140).fixedSize()
                            }.padding(.horizontal, 11).padding(.vertical, 7).background(Theme.surface, in: Capsule()).overlay(Capsule().stroke(Theme.line))
                        }
                    }
                }
            }
            Text(PromptEngine.preview(state.prompt, values: state.values)).font(.caption).foregroundStyle(Theme.faint).lineLimit(2)
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.accentColor.opacity(0.25)))
    }
}

// MARK: - A user message written with a command

struct CmdBubble: View {
    let cmd: CmdInfo
    var body: some View {
        let short = cmd.fields.filter { $0.value.count <= 40 && !$0.value.contains("\n") }.sorted { $0.key < $1.key }
        let long = cmd.fields.filter { $0.value.count > 40 || $0.value.contains("\n") }.sorted { $0.key < $1.key }
        let shape = UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 8, topTrailingRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 6) {
                SlashChip(slash: cmd.slash)
                ForEach(short, id: \.key) { k, v in
                    (Text(prettyKey(k) + ": ").foregroundStyle(Color.accentColor.opacity(0.7)) + Text(v).foregroundStyle(Color.accentColor)).font(.footnote)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            ForEach(long, id: \.key) { k, v in
                VStack(alignment: .leading, spacing: 2) { Text(prettyKey(k).capitalized).font(.caption.weight(.medium)).foregroundStyle(Color.accentColor); Text(v) }
            }
            if !cmd.input.isEmpty { Text(cmd.input).textSelection(.enabled) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.surface2, in: shape).overlay(shape.stroke(Theme.line))
    }
}

// MARK: - Prompt builder

struct PromptEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var prompt: Prompt
    @State private var preview = CmdState(prompt: Prompt(name: "", slash: "", text: ""))
    @State private var newOption: [String: String] = [:]

    var fields: [PromptField] { PromptEngine.fields(prompt.text, prompt.fields) }
    var meta: [String: PromptFieldMeta] { prompt.fields ?? [:] }

    func setMeta(_ key: String, _ f: (inout PromptFieldMeta) -> Void) {
        var m = prompt.fields ?? [:]
        var x = m[key] ?? PromptFieldMeta(kind: "text")
        f(&x)
        m[key] = x
        prompt.fields = m
    }

    func tokenRx(_ key: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "\\{\\{?\\s*" + NSRegularExpression.escapedPattern(for: key) + "\\s*(?:[|:][^{}]*)?\\}\\}?")
    }

    func addField() {
        var n = 1
        while fields.contains(where: { $0.key == "field\(n)" }) { n += 1 }
        let key = "field\(n)"
        prompt.text += (prompt.text.hasSuffix(" ") || prompt.text.hasSuffix("\n") || prompt.text.isEmpty ? "" : " ") + "{\(key)}"
        setMeta(key) { $0.kind = "text" }
    }

    func rename(_ old: String, to raw: String) {
        let k = String(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "_").filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }.prefix(24))
        guard !k.isEmpty, k != old, !PromptEngine.reserved.contains(k), !fields.contains(where: { $0.key == k }), !(k.first?.isNumber ?? false) else { return }
        let rx = tokenRx(old)
        let ns = prompt.text as NSString
        var out = prompt.text
        for m in rx.matches(in: prompt.text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let tok = ns.substring(with: m.range)
            out = (out as NSString).replacingCharacters(in: m.range, with: tok.replacingOccurrences(of: old, with: k))
        }
        prompt.text = out
        if var m = prompt.fields, let v = m.removeValue(forKey: old) { m[k] = v; prompt.fields = m }
    }

    func remove(_ key: String) {
        prompt.text = tokenRx(key).stringByReplacingMatches(in: prompt.text, range: NSRange(location: 0, length: (prompt.text as NSString).length), withTemplate: "")
        prompt.fields?.removeValue(forKey: key)
    }

    func addOptions(_ key: String, _ raw: String) {
        let parts = raw.split(whereSeparator: { $0 == "," || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        setMeta(key) { m in var o = m.options ?? []; for p in parts where !o.contains(p) { o.append(p) }; m.options = o }
        newOption[key] = ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $prompt.name)
                    HStack { Text("/").foregroundStyle(.secondary); TextField("command", text: $prompt.slash).textInputAutocapitalization(.never).autocorrectionDisabled() }
                }
                Section {
                    TextEditor(text: $prompt.text).frame(minHeight: 150).font(.system(size: 15))
                    FlowLayout(spacing: 8) {
                        if !PromptEngine.usesInput(prompt.text) { chipButton("{text}", "Your message goes here") { prompt.text += (prompt.text.isEmpty ? "" : "\n\n") + "{text}" } }
                        chipButton("{date}", "Today's date") { prompt.text += " {date}" }
                    }
                } header: { Text("Prompt") } footer: { Text("Write {text} where your own message goes. Inputs you add below can be placed anywhere with their {name}.") }
                Section {
                    ForEach(fields, id: \.key) { f in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                FieldNameInput(value: f.key) { rename(f.key, to: $0) }
                                Picker("", selection: Binding(get: { f.kind }, set: { k in setMeta(f.key) { $0.kind = k } })) { Text("Text").tag("text"); Text("Choices").tag("select") }.pickerStyle(.segmented).frame(maxWidth: 170)
                                Spacer(minLength: 0)
                                Button { prompt.text += " {\(f.key)}" } label: { Image(systemName: "arrow.turn.down.left").font(.system(size: 13)) }.buttonStyle(.borderless)
                                Button(role: .destructive) { remove(f.key) } label: { Image(systemName: "trash").font(.system(size: 13)) }.buttonStyle(.borderless)
                            }
                            TextField(f.kind == "select" ? "Default choice" : "Placeholder / default", text: Binding(get: { meta[f.key]?.def ?? f.def }, set: { v in setMeta(f.key) { $0.def = v } })).textFieldStyle(.roundedBorder)
                            if f.kind == "select" {
                                FlowLayout(spacing: 6) {
                                    ForEach(meta[f.key]?.options ?? [], id: \.self) { o in
                                        HStack(spacing: 4) {
                                            Text(o).font(.footnote)
                                            Button { setMeta(f.key) { $0.options?.removeAll { $0 == o } } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }.buttonStyle(.borderless)
                                        }.foregroundStyle(Color.accentColor).padding(.horizontal, 9).padding(.vertical, 4).background(Color.accentColor.opacity(0.12), in: Capsule())
                                    }
                                }
                                TextField("Add choices, separated by commas", text: Binding(get: { newOption[f.key] ?? "" }, set: { newOption[f.key] = $0 }))
                                    .textFieldStyle(.roundedBorder).submitLabel(.done).onSubmit { addOptions(f.key, newOption[f.key] ?? "") }
                            }
                        }.padding(.vertical, 4)
                    }
                    Button { addField() } label: { Label("Add input", systemImage: "plus") }
                } header: { Text("Inputs") } footer: { Text(fields.isEmpty ? "Add inputs like a language or a currency that you pick each time you use the command." : "Shown above the message box when you use the command.") }
                if !prompt.slash.isEmpty {
                    Section("Preview") {
                        CommandPanel(state: Binding(get: { var s = preview; s.prompt = prompt; return s }, set: { preview.values = $0.values }), onClose: nil)
                            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    }
                }
            }
            .navigationTitle("Prompt").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") {
                    var p = prompt
                    p.slash = String(p.slash.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" })
                    if p.name.isEmpty { p.name = p.slash }
                    let live = Set(PromptEngine.fields(p.text, p.fields).map(\.key))
                    p.fields = p.fields?.filter { live.contains($0.key) }
                    if let i = store.prompts.firstIndex(where: { $0.id == p.id }) { store.prompts[i] = p } else { store.prompts.append(p) }
                    store.touchState(); dismiss()
                }.disabled(prompt.slash.isEmpty || prompt.text.isEmpty) }
            }
        }
    }

    func chipButton(_ t: String, _ hint: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { HStack(spacing: 5) { Text(t).font(.system(size: 13, design: .monospaced)); Image(systemName: "plus").font(.system(size: 10)) }.padding(.horizontal, 10).padding(.vertical, 6).background(Theme.surface2, in: Capsule()).overlay(Capsule().stroke(Theme.line)) }.buttonStyle(.plain)
    }
}

struct FieldNameInput: View {
    let value: String
    let commit: (String) -> Void
    @State private var text = ""
    var body: some View {
        TextField("name", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled().font(.system(size: 14, design: .monospaced))
            .padding(.horizontal, 10).padding(.vertical, 6).frame(width: 110).background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10))
            .onAppear { text = value }.onChange(of: value) { _, v in text = v }
            .onSubmit { commit(text); text = value }
    }
}
