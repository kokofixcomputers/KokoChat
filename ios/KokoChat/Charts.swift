import SwiftUI
import Charts

// Chart artifacts use the web's JSON: {"type":"bar|line|area|pie|scatter|bubble","xKey","series":[{"key","label"}],"data":[...]}

let CHART_TYPES = ["bar", "line", "area", "pie", "scatter", "bubble"]
let CHART_PALETTE = ["10a37f", "6366f1", "f59e0b", "ec4899", "06b6d4", "8b5cf6", "ef4444", "84cc16"].map { color(hex: $0) }

enum ChartSpec {
    static func parse(_ content: String) -> Dict? {
        let t = content.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        return (try? JSONSerialization.jsonObject(with: Data(t.utf8))) as? Dict
    }
    static func num(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, !(v is Bool) { return n.doubleValue }
        if let s = v as? String, !s.isEmpty { return Double(s) }
        return nil
    }
    static func series(_ spec: Dict) -> [(key: String, label: String)] {
        let data = (spec["data"] as? [Any])?.compactMap { $0 as? Dict } ?? []
        if let s = spec["series"] as? [Any], !s.isEmpty {
            return s.compactMap { x in
                if let d = x as? Dict, let k = d["key"] as? String { return (k, d["label"] as? String ?? k) }
                if let k = x as? String { return (k, k) }
                return nil
            }
        }
        let x = spec["xKey"] as? String ?? "name"
        return (data.first ?? [:]).keys.sorted().filter { $0 != x && num(data[0][$0]) != nil }.map { ($0, $0) }
    }
    /// why a chart cannot be drawn, or nil
    static func problem(_ content: String) -> String? {
        guard let spec = parse(content) else { return "The content is not valid JSON." }
        let type = spec["type"] as? String ?? "bar"
        if !CHART_TYPES.contains(type) { return "\"\(type)\" charts are not supported. Use one of: \(CHART_TYPES.joined(separator: ", "))." }
        guard let data = (spec["data"] as? [Any])?.compactMap({ $0 as? Dict }), !data.isEmpty else { return "It has no data." }
        func has(_ k: String?) -> Bool { k != nil && data.contains { num($0[k!]) != nil } }
        if type == "scatter" || type == "bubble" {
            let x = spec["xKey"] as? String ?? "x", y = spec["yKey"] as? String ?? series(spec).first?.key
            if !has(x) { return "No row has a number for the x value \"\(x)\"." }
            return has(y) ? nil : "No row has a number for the y value \"\(y ?? "yKey")\"."
        }
        let ser = series(spec)
        return ser.contains { has($0.key) } ? nil : "No row has a number for \(ser.map { "\"\($0.key)\"" }.joined(separator: ", "))."
    }
}

struct ChartArtifactView: View {
    let content: String
    var body: some View {
        if let p = ChartSpec.problem(content), let _ = ChartSpec.parse(content) {
            Text("Can’t draw this chart. \(p)").foregroundStyle(.red).padding()
        } else if let spec = ChartSpec.parse(content) {
            ScrollView { ChartBody(spec: spec).padding(16) }
        } else {
            Text("Invalid chart spec.").foregroundStyle(.red).padding()
        }
    }
}

private struct Pt: Identifiable { var id = UUID(); var x: String; var xn: Double?; var y: Double; var series: String; var size: Double?; var label: String? }

private struct ChartBody: View {
    let spec: Dict
    var type: String { spec["type"] as? String ?? "bar" }
    var data: [Dict] { (spec["data"] as? [Any])?.compactMap { $0 as? Dict } ?? [] }
    var xKey: String { spec["xKey"] as? String ?? (type == "scatter" || type == "bubble" ? "x" : "name") }

    @State private var selX: String?
    @State private var selN: Double?
    @State private var selAngle: Double?

    func str(_ v: Any?) -> String { if let s = v as? String { return s }; if let n = v as? NSNumber { return n.stringValue }; return "" }
    func fmt(_ v: Double) -> String { v.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let t = spec["title"] as? String { Text(t).font(.headline) }
            readout.frame(minHeight: 52, alignment: .topLeading)
            chart.frame(height: 340)
        }
    }

    /// the exact numbers for what you tapped
    @ViewBuilder var readout: some View {
        let ser = ChartSpec.series(spec)
        if type == "pie" {
            let key = ser.first?.key ?? ""
            let rows = data.map { (name: str($0[xKey]), v: ChartSpec.num($0[key]) ?? 0) }
            let total = rows.reduce(0) { $0 + $1.v }
            if let a = selAngle, let r = pieRow(rows.map(\.v), a) {
                card(rows[r].name, [(ser.first?.label ?? "Value", fmt(rows[r].v) + (total > 0 ? "  ·  \((rows[r].v / total * 100).formatted(.number.precision(.fractionLength(1))))%" : ""))], color: CHART_PALETTE[r % 8])
            } else { hint }
        } else if type == "scatter" || type == "bubble" {
            if let p = nearestScatter() { card(p.title, p.lines, color: CHART_PALETTE[0]) } else { hint }
        } else if let x = selX, let row = data.first(where: { str($0[xKey]) == x }) {
            card(x, ser.compactMap { s in ChartSpec.num(row[s.key]).map { (s.label, fmt($0)) } }, color: nil)
        } else { hint }
    }
    var hint: some View { Text("Tap the chart to see exact numbers").font(.footnote).foregroundStyle(.secondary) }
    func card(_ title: String, _ lines: [(String, String)], color: Color?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) { if let color { Circle().fill(color).frame(width: 8, height: 8) }; Text(title).font(.subheadline.weight(.semibold)) }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                HStack { Text(l.0).foregroundStyle(.secondary); Spacer(minLength: 12); Text(l.1).monospacedDigit().fontWeight(.medium) }.font(.footnote)
            }
        }
        .padding(10).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    func pieRow(_ vals: [Double], _ angle: Double) -> Int? {
        var acc = 0.0
        for (i, v) in vals.enumerated() { acc += v; if angle <= acc { return i } }
        return vals.isEmpty ? nil : vals.count - 1
    }
    func nearestScatter() -> (title: String, lines: [(String, String)])? {
        guard let sx = selN else { return nil }
        let ser = ChartSpec.series(spec)
        let yKey = spec["yKey"] as? String ?? ser.first?.key ?? "y"
        let rows = data.filter { ChartSpec.num($0[xKey]) != nil && ChartSpec.num($0[yKey]) != nil }
        guard let d = rows.min(by: { abs(ChartSpec.num($0[xKey])! - sx) < abs(ChartSpec.num($1[xKey])! - sx) }) else { return nil }
        var lines = [(xKey, fmt(ChartSpec.num(d[xKey])!)), (yKey, fmt(ChartSpec.num(d[yKey])!))]
        if let k = spec["sizeKey"] as? String, let v = ChartSpec.num(d[k]) { lines.append((k, fmt(v))) }
        let title = (spec["labelKey"] as? String).map { str(d[$0]) } ?? ""
        return (title.isEmpty ? "Point" : title, lines)
    }

    @ViewBuilder var chart: some View {
        let ser = ChartSpec.series(spec)
        if type == "pie" {
            let key = ser.first?.key ?? ""
            let rows = data.enumerated().map { (i, d) in (name: str(d[xKey]), v: ChartSpec.num(d[key]) ?? 0, i: i) }
            Chart(rows, id: \.i) { r in
                SectorMark(angle: .value("Value", r.v), innerRadius: .ratio(0.55), outerRadius: selAngle.flatMap { pieRow(rows.map(\.v), $0) } == r.i ? .ratio(1.0) : .ratio(0.92), angularInset: 2).cornerRadius(6)
                    .foregroundStyle(by: .value("Name", r.name))
                    .opacity(selAngle == nil || selAngle.flatMap { pieRow(rows.map(\.v), $0) } == r.i ? 1 : 0.45)
            }
            .chartForegroundStyleScale(domain: rows.map(\.name), range: rows.indices.map { CHART_PALETTE[$0 % 8] })
            .chartOverlay { proxy in
                GeometryReader { g in
                    Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        guard let pf = proxy.plotFrame else { return }
                        let f = g[pf]
                        let dx = v.location.x - f.midX, dy = v.location.y - f.midY
                        var a = atan2(dx, -dy); if a < 0 { a += 2 * .pi }
                        let total = rows.reduce(0) { $0 + $1.v }
                        selAngle = a / (2 * .pi) * total
                    })
                }
            }
        } else if type == "scatter" || type == "bubble" {
            let yKey = spec["yKey"] as? String ?? ser.first?.key ?? "y"
            let sizeKey = spec["sizeKey"] as? String, groupKey = spec["groupKey"] as? String, labelKey = spec["labelKey"] as? String
            let pts: [Pt] = data.compactMap { d in
                guard let x = ChartSpec.num(d[xKey]), let y = ChartSpec.num(d[yKey]) else { return nil }
                return Pt(x: "", xn: x, y: y, series: groupKey.map { str(d[$0]) } ?? "", size: sizeKey.flatMap { ChartSpec.num(d[$0]) }, label: labelKey.map { str(d[$0]) })
            }
            let maxSize = pts.compactMap(\.size).max() ?? 1
            let groups = Array(Set(pts.map(\.series))).sorted()
            Chart(pts) { p in
                PointMark(x: .value(xKey, p.xn ?? 0), y: .value(yKey, p.y))
                    .symbolSize(p.size.map { 60 + 1800 * ($0 / max(maxSize, 1)) } ?? 90)
                    .foregroundStyle(by: .value("Group", p.series))
                    .opacity(0.65)
                    .annotation(position: .top) { if pts.count <= 15, let l = p.label { Text(l).font(.caption2).foregroundStyle(.secondary) } }
            }
            .chartForegroundStyleScale(domain: groups, range: groups.indices.map { CHART_PALETTE[$0 % 8] })
            .chartLegend(groups.count > 1 ? .visible : .hidden)
            .chartOverlay { proxy in
                GeometryReader { g in
                    Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        guard let pf = proxy.plotFrame else { return }
                        selN = proxy.value(atX: v.location.x - g[pf].origin.x, as: Double.self)
                    })
                }
            }
        } else {
            let pts: [Pt] = ser.flatMap { s in data.compactMap { d in ChartSpec.num(d[s.key]).map { Pt(x: str(d[xKey]), xn: nil, y: $0, series: s.label, size: nil, label: nil) } } }
            let names = ser.map(\.label)
            Chart(pts) { p in
                if let x = selX, x == p.x { RuleMark(x: .value(xKey, x)).foregroundStyle(Color.secondary.opacity(0.35)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3])) }
                switch type {
                case "line": LineMark(x: .value(xKey, p.x), y: .value("Value", p.y)).foregroundStyle(by: .value("Series", p.series)).interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 2.5))
                case "area": AreaMark(x: .value(xKey, p.x), y: .value("Value", p.y), stacking: .unstacked).foregroundStyle(by: .value("Series", p.series)).interpolationMethod(.monotone).opacity(0.5)
                default: BarMark(x: .value(xKey, p.x), y: .value("Value", p.y)).foregroundStyle(by: .value("Series", p.series)).position(by: .value("Series", p.series)).cornerRadius(6)
                }
            }
            .chartForegroundStyleScale(domain: names, range: names.indices.map { CHART_PALETTE[$0 % 8] })
            .chartLegend(names.count > 1 ? .visible : .hidden)
            .chartOverlay { proxy in
                GeometryReader { g in
                    Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        guard let pf = proxy.plotFrame else { return }
                        selX = proxy.value(atX: v.location.x - g[pf].origin.x, as: String.self)
                    })
                }
            }
        }
    }
}
