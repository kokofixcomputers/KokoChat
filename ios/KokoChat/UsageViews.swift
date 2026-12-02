import SwiftUI
import Charts

/// API prices in USD per 1M tokens (input, output), from the OpenAI and Anthropic pricing pages. Resellers may charge differently.
enum Pricing {
    static let table: [String: (Double, Double)] = [
        "gpt-6.2-astra": (8, 40), "gpt-6.2-sol": (2, 10), "gpt-6-astra": (10, 50), "gpt-6.1-sol": (2, 10), "gpt-6.1-terra": (1, 5), "gpt-6-luna": (0.1, 0.5), "gpt-6-sol": (2, 10),
        "gpt-5.6-sol": (4, 20), "gpt-5.6-terra": (2, 12), "gpt-5.6-luna": (0.2, 1.2), "gpt-5.5-pro": (30, 180), "gpt-5.5": (5, 30),
        "gpt-5.4-pro": (30, 180), "gpt-5.4-mini": (0.75, 4.5), "gpt-5.4-nano": (0.2, 1.25), "gpt-5.4": (2.5, 15), "gpt-5.3-codex": (1.75, 14),
        "gpt-5.2-pro": (21, 168), "gpt-5.2": (1.75, 14), "gpt-5.1": (1.25, 10), "gpt-5-pro": (15, 120), "gpt-5-mini": (0.25, 2), "gpt-5-nano": (0.05, 0.4), "gpt-5": (1.25, 10),
        "gpt-4.1-nano": (0.1, 0.4), "gpt-4.1-mini": (0.4, 1.6), "gpt-4.1": (2, 8), "gpt-4o-mini": (0.15, 0.6), "gpt-4o": (2.5, 10),
        "o3-pro": (20, 80), "o3-mini": (1.1, 4.4), "o3": (2, 8), "o4-mini": (1.1, 4.4),
        "claude-fable-5-2": (8, 40), "claude-mythos-5-2": (8, 40), "claude-fable-5-1": (10, 50), "claude-fable-5": (10, 50), "claude-mythos-5": (10, 50),
        "claude-opus-5-5": (4, 20), "claude-opus-5": (5, 25), "claude-opus-4-8": (5, 25), "claude-opus-4-7": (5, 25), "claude-opus-4-6": (5, 25), "claude-opus-4-5": (5, 25),
        "claude-opus-4-1": (15, 75), "claude-opus-4": (15, 75), "claude-sonnet-5-5": (2, 10), "claude-sonnet-5": (2, 10),
        "claude-sonnet-4-6": (3, 15), "claude-sonnet-4-5": (3, 15), "claude-sonnet-4": (3, 15), "claude-haiku-5-5": (0.1, 0.5), "claude-haiku-4-5": (1, 5),
        "gemini-3.1-pro": (2, 12), "gemini-3-flash": (0.5, 3), "gemini-2.5-pro": (1.25, 10), "gemini-2.5-flash": (0.3, 2.5),
        "deepseek-chat": (0.28, 0.42), "deepseek-reasoner": (0.28, 0.42),
        "command-a": (2.5, 10), "command-r-plus": (2.5, 10), "command-r7b": (0.0375, 0.15), "command-r": (0.15, 0.6),
        "grok-4-fast": (0.2, 0.5), "grok-4": (3, 15), "grok-3-mini": (0.3, 0.5), "grok-3": (3, 15), "grok-code-fast-1": (0.2, 1.5),
    ]

    static func price(_ model: String, _ overrides: [String: [Double]]) -> (Double, Double)? {
        if let o = overrides[model], o.count == 2, o[0] + o[1] > 0 { return (o[0], o[1]) }
        var m = model.lowercased()
        if let i = m.lastIndex(of: "/") { m = String(m[m.index(after: i)...]) }
        m = m.replacingOccurrences(of: ":free", with: "")
        let anth = m.hasPrefix("claude-")
        if anth { m = m.replacingOccurrences(of: ".", with: "-"); m = m.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression) }
        var best: (String, (Double, Double))?
        for (k, v) in table where m == k || m.hasPrefix(k + "-") || m.hasPrefix(k) {
            if best == nil || k.count > best!.0.count { best = (k, v) }
        }
        return best?.1
    }
    static func cost(_ r: UsageRecord, _ o: [String: [Double]]) -> Double? {
        guard let p = price(r.model, o) else { return nil }
        return (Double(r.tokensIn) * p.0 + Double(r.tokensOut) * p.1) / 1e6
    }
    /// compact price for a model list, e.g. 2.5 or 10 or 0.15
    static func short(_ n: Double) -> String { n >= 10 ? String(Int(n.rounded())) : n >= 1 ? String(format: "%g", (n * 100).rounded() / 100) : String(format: "%g", (n * 1000).rounded() / 1000) }
    static func usd(_ n: Double) -> String { n == 0 ? "$0" : n < 0.01 ? String(format: "$%.4f", n) : n < 1 ? String(format: "$%.3f", n) : n < 100 ? String(format: "$%.2f", n) : "$" + Int(n.rounded()).formatted() }
    static func tokens(_ n: Int) -> String { n >= 1_000_000_000 ? String(format: "%.2fB", Double(n) / 1e9) : n >= 1_000_000 ? String(format: "%.2fM", Double(n) / 1e6) : n >= 1000 ? String(format: "%.1fK", Double(n) / 1e3) : "\(n)" }
}

struct UsageView: View {
    @Environment(Store.self) private var store
    @State private var range = 30
    @State private var selected: Date?

    struct Day: Identifiable { var id: Date { day }; var day: Date; var cost: Double; var tokens: Int }
    struct ModelRow: Identifiable { var id: String; var provider: String; var model: String; var cost: Double; var tin: Int; var tout: Int; var reqs: Int; var unpriced: Bool }

    var rows: [UsageRecord] {
        if range == 0 { return store.usage }
        let from = Calendar.current.startOfDay(for: Date().addingTimeInterval(-Double(range - 1) * 86400)).timeIntervalSince1970
        return store.usage.filter { $0.at >= from }
    }
    var ov: [String: [Double]] { store.settings.priceOverrides }

    var days: [Day] {
        let cal = Calendar.current
        let n = range == 0 ? min(90, max(7, Int((Date().timeIntervalSince1970 - (rows.map(\.at).min() ?? Date().timeIntervalSince1970)) / 86400) + 1)) : range
        var out: [Day] = (0..<n).reversed().map { Day(day: cal.startOfDay(for: Date().addingTimeInterval(-Double($0) * 86400)), cost: 0, tokens: 0) }
        for r in rows {
            let d = cal.startOfDay(for: Date(timeIntervalSince1970: r.at))
            if let i = out.firstIndex(where: { $0.day == d }) { out[i].cost += Pricing.cost(r, ov) ?? 0; out[i].tokens += r.tokensIn + r.tokensOut }
        }
        return out
    }

    var byModel: [ModelRow] {
        var m: [String: ModelRow] = [:]
        for r in rows {
            let k = r.provider + "|" + r.model
            var e = m[k] ?? ModelRow(id: k, provider: r.provider, model: r.model, cost: 0, tin: 0, tout: 0, reqs: 0, unpriced: false)
            if let c = Pricing.cost(r, ov) { e.cost += c } else { e.unpriced = true }
            e.tin += r.tokensIn; e.tout += r.tokensOut; e.reqs += r.requests
            m[k] = e
        }
        return m.values.sorted { $0.cost != $1.cost ? $0.cost > $1.cost : $0.tin + $0.tout > $1.tin + $1.tout }
    }

    func stat(_ label: String, _ value: String, _ sub: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(Theme.muted)
            Text(value).font(.title2.weight(.semibold).monospacedDigit())
            if let sub { Text(sub).font(.caption2).foregroundStyle(Theme.faint) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line))
    }

    var csv: String {
        "day,provider,model,requests,input_tokens,output_tokens,cost_usd\n" + store.usage.sorted { $0.at < $1.at }.map { r in
            "\(Date(timeIntervalSince1970: r.at).formatted(.iso8601.year().month().day())),\(r.provider),\(r.model),\(r.requests),\(r.tokensIn),\(r.tokensOut),\(Pricing.cost(r, ov).map { String(format: "%.6f", $0) } ?? "")"
        }.joined(separator: "\n")
    }

    var body: some View {
        let d = days
        let tot = rows.reduce((cost: 0.0, tin: 0, tout: 0, reqs: 0)) { ($0.cost + (Pricing.cost($1, ov) ?? 0), $0.tin + $1.tokensIn, $0.tout + $1.tokensOut, $0.reqs + $1.requests) }
        let anyCost = tot.cost > 0
        let models = byModel
        ScrollView {
            if store.usage.isEmpty {
                Text("Nothing here yet. Token usage and estimated cost are recorded as you chat, and they stay on this device.").font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center).padding(30)
            } else {
                VStack(spacing: 16) {
                    Picker("Range", selection: $range) { Text("7 days").tag(7); Text("30 days").tag(30); Text("90 days").tag(90); Text("All").tag(0) }.pickerStyle(.segmented)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        stat("Estimated cost", Pricing.usd(tot.cost), "\(tot.reqs) request\(tot.reqs == 1 ? "" : "s")")
                        stat("Input tokens", Pricing.tokens(tot.tin))
                        stat("Output tokens", Pricing.tokens(tot.tout))
                        stat("Per request", tot.reqs > 0 ? Pricing.usd(tot.cost / Double(tot.reqs)) : "$0", "average")
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(anyCost ? "Cost per day" : "Tokens per day").font(.subheadline.weight(.medium))
                            Spacer()
                            if let s = selected, let x = d.min(by: { abs($0.day.timeIntervalSince(s)) < abs($1.day.timeIntervalSince(s)) }) {
                                Text("\(x.day.formatted(.dateTime.month(.abbreviated).day())) · \(anyCost ? Pricing.usd(x.cost) : Pricing.tokens(x.tokens))").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                            }
                        }
                        Chart(d) { x in
                            BarMark(x: .value("Day", x.day, unit: .day), y: .value(anyCost ? "Cost" : "Tokens", anyCost ? x.cost : Double(x.tokens))).foregroundStyle(Color.accentColor).cornerRadius(3)
                            if let s = selected, Calendar.current.isDate(s, inSameDayAs: x.day) { RuleMark(x: .value("Day", x.day, unit: .day)).foregroundStyle(Theme.faint.opacity(0.5)) }
                        }
                        .chartXSelection(value: $selected)
                        .chartYAxis { AxisMarks(position: .leading) { v in AxisGridLine(); AxisValueLabel { if let n = v.as(Double.self) { Text(anyCost ? Pricing.usd(n) : Pricing.tokens(Int(n))).font(.caption2) } } } }
                        .frame(height: 170)
                    }
                    .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line))

                    if models.count > 1 {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Share by model").font(.subheadline.weight(.medium))
                            HStack(spacing: 16) {
                                Chart(models.prefix(6)) { m in SectorMark(angle: .value("Share", anyCost ? max(m.cost, 0.0001) : Double(m.tin + m.tout)), innerRadius: .ratio(0.6), angularInset: 1.5).foregroundStyle(by: .value("Model", m.model)).cornerRadius(3) }
                                    .chartLegend(.hidden).frame(width: 120, height: 120)
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(models.prefix(6)) { m in Text(m.model).font(.caption).lineLimit(1) }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line))
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        Text("By model").font(.subheadline.weight(.medium)).padding(.bottom, 8)
                        ForEach(models) { m in
                            Divider()
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(m.model).font(.subheadline.weight(.medium)).lineLimit(1)
                                        Text(m.provider).font(.caption).foregroundStyle(Theme.faint)
                                    }
                                    Spacer()
                                    Text(m.unpriced && m.cost == 0 ? "–" : Pricing.usd(m.cost)).font(.subheadline.weight(.medium).monospacedDigit())
                                }
                                Text("\(m.reqs) requests · \(Pricing.tokens(m.tin)) in · \(Pricing.tokens(m.tout)) out").font(.caption).foregroundStyle(Theme.muted)
                                if m.unpriced { PriceFields(model: m.model) }
                            }.padding(.vertical, 8)
                        }
                    }
                    .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line))

                    Text("List prices from the OpenAI and Anthropic docs. Providers that resell models (OpenRouter, relays) may charge differently. Video, search and sandbox costs are not included.").font(.caption2).foregroundStyle(Theme.faint)
                    HStack {
                        ShareLink(item: csv) { Label("Export CSV", systemImage: "square.and.arrow.up").font(.subheadline.weight(.medium)).padding(.horizontal, 14).frame(height: 36).background(Theme.fg.opacity(0.08), in: Capsule()) }
                        Spacer()
                        Button("Reset", role: .destructive) { store.usage = []; store.touchState() }.font(.subheadline)
                    }
                }.padding(16)
            }
        }
        .background(Theme.bg)
        .navigationTitle("Usage")
    }
}

private struct PriceFields: View {
    @Environment(Store.self) private var store
    let model: String
    @State private var inp = ""
    @State private var out = ""
    var body: some View {
        HStack(spacing: 8) {
            Text("No known price. USD per 1M:").font(.caption2).foregroundStyle(Theme.muted)
            TextField("input", text: $inp).keyboardType(.decimalPad).font(.caption).frame(width: 52).textFieldStyle(.roundedBorder)
            TextField("output", text: $out).keyboardType(.decimalPad).font(.caption).frame(width: 52).textFieldStyle(.roundedBorder)
        }
        .onChange(of: inp) { _, _ in save() }
        .onChange(of: out) { _, _ in save() }
    }
    func save() { store.settings.priceOverrides[model] = [Double(inp) ?? 0, Double(out) ?? 0]; store.touchState() }
}
