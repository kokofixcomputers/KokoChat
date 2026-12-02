import SwiftUI

// Diagrams use the same JSON as the web app (graph = auto layout, canvas = coordinates), laid out with dagre
// inside a web view. Older iOS artifacts written as Mermaid still render.

enum DiagramHTML {
    static var dagre: String { (Bundle.main.url(forResource: "dagre.min", withExtension: "js").flatMap { try? String(contentsOf: $0) }) ?? "" }

    static func isJSON(_ content: String) -> Bool {
        content.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "```json", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "` \n")).hasPrefix("{")
    }

    static func page(_ content: String) -> String {
        guard isJSON(content) else { return ArtifactHTML.mermaid(content.replacingOccurrences(of: "```mermaid", with: "").replacingOccurrences(of: "```", with: "")) }
        let b64 = Data(content.utf8).base64EncodedString()
        return """
        <html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <style>html,body{margin:0;height:100%;overflow:hidden;background:transparent;font-family:-apple-system;overscroll-behavior:none}#out{position:absolute;inset:0;overflow:hidden;touch-action:none}#out svg{position:absolute;left:0;top:0;transform-origin:0 0;display:block}#err{color:#dc2626;font:14px -apple-system;padding:16px}</style>
        <script>\(dagre)</script></head><body><div id="out"></div><script>
        const SPEC_B64 = "\(b64)";
        \(js)
        </script></body></html>
        """
    }

    static let js = #"""
    const dark = matchMedia('(prefers-color-scheme: dark)').matches;
    const FONT = 14, CHAR_W = 7.6, LINE_H = 18;
    const SHAPES = ['rect','rounded','pill','diamond','ellipse','circle','hexagon','cylinder','parallelogram','note'];
    const PAL = { green:['#10a37f','#34d399'], blue:['#3b82f6','#60a5fa'], amber:['#d97706','#fbbf24'], red:['#dc2626','#f87171'], purple:['#7c3aed','#a78bfa'], teal:['#0d9488','#2dd4bf'], pink:['#db2777','#f472b6'], gray:['#6b7280','#9ca3af'] };
    const HEX = /^#([0-9a-f]{3}|[0-9a-f]{6})$/i;
    const esc = (s) => String(s == null ? '' : s).replace(/[&<>"]/g, (c) => '&#' + c.charCodeAt(0) + ';');
    function tone(name, filled) {
      if (filled === undefined) filled = true;
      const p = name ? PAL[name] : undefined;
      const stroke = p ? p[dark ? 1 : 0] : (name && HEX.test(name) ? name : (dark ? '#9ca3af' : '#4b5563'));
      const fill = !filled ? 'none' : (p || (name && HEX.test(name))) ? stroke + (dark ? '2e' : '22') : (dark ? '#1f1f24' : '#ffffff');
      return { stroke, fill, text: dark ? '#f4f4f5' : '#111827' };
    }
    function wrap(label, max) {
      max = max || 24;
      const out = [];
      for (const para of String(label == null ? '' : label).split(/\n|\\n/)) {
        let cur = '';
        for (const w of para.split(/\s+/).filter(Boolean)) {
          if (cur && (cur + ' ' + w).length > max) { out.push(cur); cur = w; } else cur = cur ? cur + ' ' + w : w;
        }
        out.push(cur);
      }
      return out.length ? out : [''];
    }
    function sizeFor(shape, lines, size) {
      size = size || FONT;
      const tw = Math.max.apply(null, lines.map((l) => l.length)) * CHAR_W * (size / FONT);
      const th = lines.length * LINE_H * (size / FONT);
      let w = Math.max(84, tw + 36), h = Math.max(44, th + 24);
      switch (shape) {
        case 'diamond': w = Math.max(110, w * 1.5); h = Math.max(70, h * 1.7); break;
        case 'ellipse': w = Math.max(100, w * 1.25); h = Math.max(54, h * 1.3); break;
        case 'circle': w = h = Math.max(w, h) * 1.15; break;
        case 'hexagon': case 'parallelogram': w += 32; break;
        case 'cylinder': h += 18; break;
        case 'pill': w += 12; break;
      }
      return { w: Math.round(w), h: Math.round(h) };
    }
    const asShape = (s) => (SHAPES.indexOf(s) >= 0 ? s : 'rounded');
    function clip(n, tx, ty) {
      const dx = tx - n.x, dy = ty - n.y;
      if (!dx && !dy) return [n.x, n.y];
      const a = n.w / 2, b = n.h / 2;
      let k;
      if (n.shape === 'ellipse' || n.shape === 'circle') k = 1 / Math.sqrt((dx / a) ** 2 + (dy / b) ** 2);
      else if (n.shape === 'diamond') k = 1 / (Math.abs(dx) / a + Math.abs(dy) / b);
      else k = Math.min(a / Math.abs(dx || 1e-9), b / Math.abs(dy || 1e-9));
      return [n.x + dx * k, n.y + dy * k];
    }
    const arrowFlags = (a) => ({ end: a !== 'none' && a !== 'start', start: a === 'both' || a === 'start' });

    function layoutGraph(spec, laid) {
      const rawNodes = Array.isArray(spec.nodes) ? spec.nodes : [];
      if (!rawNodes.length) throw new Error('Diagram has no nodes');
      const dir = String(spec.direction || 'TB').toUpperCase();
      const g = new dagre.graphlib.Graph({ compound: true, multigraph: true });
      g.setGraph({ rankdir: ['LR','RL','BT'].indexOf(dir) >= 0 ? dir : 'TB', nodesep: 44, ranksep: 62, edgesep: 20, marginx: 10, marginy: 10 });
      g.setDefaultEdgeLabel(() => ({}));
      const groups = Array.isArray(spec.groups) ? spec.groups : [];
      const groupIds = new Set(groups.map((x) => String(x.id)));
      for (const gr of groups) g.setNode(String(gr.id), {});
      const meta = new Map();
      for (const n of rawNodes) {
        const id = String(n.id != null ? n.id : n.label);
        const shape = asShape(n.shape);
        const lines = wrap(n.label != null ? n.label : id);
        const sz = sizeFor(shape, lines);
        g.setNode(id, { width: sz.w, height: sz.h });
        meta.set(id, { shape, lines, color: n.color });
        if (n.group != null && groupIds.has(String(n.group))) g.setParent(id, String(n.group));
      }
      const edges = (Array.isArray(spec.edges) ? spec.edges : []).filter((e) => e && meta.has(String(e.from)) && meta.has(String(e.to)) && String(e.from) !== String(e.to));
      edges.forEach((e, i) => {
        const lw = e.label ? String(e.label).length * 7 + 14 : 0;
        g.setEdge(String(e.from), String(e.to), lw ? { width: lw, height: 22, labelpos: 'c' } : {}, String(i));
      });
      dagre.layout(g);
      for (const gr of groups) {
        const n = g.node(String(gr.id));
        if (n && n.width) laid.groups.push({ x: n.x - n.width / 2, y: n.y - n.height / 2, w: n.width, h: n.height, label: gr.label, color: gr.color });
      }
      meta.forEach((m, id) => {
        const n = g.node(id);
        laid.nodes.push({ id, x: n.x, y: n.y, w: n.width, h: n.height, shape: m.shape, color: m.color, lines: m.lines, size: FONT, filled: true });
      });
      edges.forEach((e, i) => {
        const d = g.edge(String(e.from), String(e.to), String(i));
        if (!d || !d.points) return;
        const f = arrowFlags(e.arrow);
        laid.edges.push({ points: d.points.map((p) => [p.x, p.y]), label: e.label, lx: d.x, ly: d.y, dash: (e.style === 'dashed' || e.style === 'dotted') ? e.style : undefined, arrowEnd: f.end, arrowStart: f.start, color: e.color });
      });
    }
    function layoutCanvas(spec, laid) {
      const els = Array.isArray(spec.elements) ? spec.elements : [];
      if (!els.length) throw new Error('Canvas has no elements');
      const byId = new Map();
      els.forEach((e, i) => {
        if (SHAPES.concat(['rect']).indexOf(e.type) < 0) return;
        const shape = asShape(e.type);
        const w = Number(e.w != null ? e.w : (e.width != null ? e.width : 120)), h = Number(e.h != null ? e.h : (e.height != null ? e.height : 60));
        const lines = e.text ? wrap(e.text, Math.max(8, Math.floor((w - 20) / CHAR_W))) : [];
        const n = { id: String(e.id != null ? e.id : 'e' + i), x: Number(e.x || 0) + w / 2, y: Number(e.y || 0) + h / 2, w, h, shape, color: e.color, lines, size: Number(e.size || FONT), filled: e.fill !== false };
        laid.nodes.push(n); byId.set(n.id, n);
      });
      for (const e of els) {
        if (e.type === 'text') {
          laid.texts.push({ x: Number(e.x || 0), y: Number(e.y || 0), lines: wrap(e.text || '', 60), size: Number(e.size || FONT), color: e.color, anchor: (e.align === 'middle' || e.align === 'center') ? 'middle' : 'start' });
        } else if (e.type === 'line' || e.type === 'arrow') {
          let pts = (Array.isArray(e.points) ? e.points : []).map((p) => [Number(p[0]), Number(p[1])]);
          const from = e.from != null ? byId.get(String(e.from)) : undefined;
          const to = e.to != null ? byId.get(String(e.to)) : undefined;
          if (from || to) {
            const mid = pts;
            const first = from ? [from.x, from.y] : pts[0];
            const last = to ? [to.x, to.y] : pts[pts.length - 1];
            if (!first || !last) continue;
            const t1 = mid[0] || last, t2 = mid[mid.length - 1] || first;
            const a = from ? clip(from, t1[0], t1[1]) : first;
            const b = to ? clip(to, t2[0], t2[1]) : last;
            pts = [a].concat(mid, [b]);
          }
          if (pts.length < 2) continue;
          const f = arrowFlags(e.arrow || (e.type === 'arrow' ? 'end' : 'none'));
          const m = pts[Math.floor(pts.length / 2)], m0 = pts[Math.max(0, Math.floor(pts.length / 2) - 1)];
          laid.edges.push({ points: pts, label: e.label || e.text, lx: (m[0] + m0[0]) / 2, ly: (m[1] + m0[1]) / 2, dash: (e.style === 'dashed' || e.style === 'dotted') ? e.style : undefined, arrowEnd: f.end, arrowStart: f.start, color: e.color });
        }
      }
    }
    function layout(spec) {
      const laid = { nodes: [], edges: [], groups: [], texts: [] };
      if (spec.type === 'canvas' || Array.isArray(spec.elements)) layoutCanvas(spec, laid); else layoutGraph(spec, laid);
      let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
      const grow = (x, y) => { x0 = Math.min(x0, x); y0 = Math.min(y0, y); x1 = Math.max(x1, x); y1 = Math.max(y1, y); };
      laid.nodes.forEach((n) => { grow(n.x - n.w / 2, n.y - n.h / 2); grow(n.x + n.w / 2, n.y + n.h / 2); });
      laid.groups.forEach((g) => { grow(g.x, g.y); grow(g.x + g.w, g.y + g.h); });
      laid.edges.forEach((e) => { e.points.forEach((p) => grow(p[0], p[1])); if (e.label && e.lx != null) { const w = e.label.length * 6.8 / 2 + 10; grow(e.lx - w, e.ly - 12); grow(e.lx + w, e.ly + 12); } });
      laid.texts.forEach((t) => { const w = Math.max.apply(null, t.lines.map((l) => l.length)) * CHAR_W * (t.size / FONT); const left = t.anchor === 'middle' ? t.x - w / 2 : t.x; grow(left, t.y - t.size); grow(left + w, t.y + t.lines.length * t.size * 1.28); });
      if (!isFinite(x0)) { x0 = y0 = 0; x1 = y1 = 100; }
      const pad = 28;
      laid.minX = x0 - pad; laid.minY = y0 - pad; laid.width = x1 - x0 + pad * 2; laid.height = y1 - y0 + pad * 2;
      return laid;
    }
    function roundedPath(pts, r) {
      r = r || 12;
      if (pts.length < 2) return '';
      let d = 'M' + pts[0][0] + ',' + pts[0][1];
      for (let i = 1; i < pts.length - 1; i++) {
        const p = pts[i - 1], c = pts[i], n = pts[i + 1];
        const l1 = Math.hypot(c[0] - p[0], c[1] - p[1]), l2 = Math.hypot(n[0] - c[0], n[1] - c[1]);
        const rr = Math.min(r, l1 / 2, l2 / 2);
        if (rr < 1) { d += ' L' + c[0] + ',' + c[1]; continue; }
        d += ' L' + (c[0] - (c[0] - p[0]) / l1 * rr) + ',' + (c[1] - (c[1] - p[1]) / l1 * rr) + ' Q' + c[0] + ',' + c[1] + ' ' + (c[0] + (n[0] - c[0]) / l2 * rr) + ',' + (c[1] + (n[1] - c[1]) / l2 * rr);
      }
      const l = pts[pts.length - 1];
      return d + ' L' + l[0] + ',' + l[1];
    }
    function head(x, y, fx, fy, s) {
      s = s || 9;
      const a = Math.atan2(y - fy, x - fx);
      const p = (da, len) => (x - Math.cos(a + da) * len) + ',' + (y - Math.sin(a + da) * len);
      return x + ',' + y + ' ' + p(0.42, s) + ' ' + p(-0.42, s);
    }
    const FF = 'ui-sans-serif, -apple-system, sans-serif';
    function lines(ls, x, y, size, color, anchor, center) {
      const lh = size * 1.28;
      const y0 = center ? y - ((ls.length - 1) * lh) / 2 : y;
      return '<text x="' + x + '" text-anchor="' + anchor + '" fill="' + color + '" font-size="' + size + '" font-family="' + FF + '" font-weight="500">' +
        ls.map((ln, i) => '<tspan x="' + x + '" y="' + (y0 + i * lh) + '" dy="' + (center ? size * 0.36 : 0) + '">' + esc(ln) + '</tspan>').join('') + '</text>';
    }
    function shapeEl(n) {
      const t = tone(n.color, n.filled);
      const x = n.x, y = n.y, w = n.w, h = n.h, l = x - w / 2, r = x + w / 2, tp = y - h / 2, b = y + h / 2;
      const c = 'fill="' + t.fill + '" stroke="' + t.stroke + '" stroke-width="1.6" stroke-linejoin="round"';
      switch (n.shape) {
        case 'rect': return '<rect x="' + l + '" y="' + tp + '" width="' + w + '" height="' + h + '" rx="3" ' + c + '/>';
        case 'pill': return '<rect x="' + l + '" y="' + tp + '" width="' + w + '" height="' + h + '" rx="' + h / 2 + '" ' + c + '/>';
        case 'diamond': return '<polygon points="' + x + ',' + tp + ' ' + r + ',' + y + ' ' + x + ',' + b + ' ' + l + ',' + y + '" ' + c + '/>';
        case 'ellipse': case 'circle': return '<ellipse cx="' + x + '" cy="' + y + '" rx="' + w / 2 + '" ry="' + h / 2 + '" ' + c + '/>';
        case 'hexagon': { const k = Math.min(26, w / 4); return '<polygon points="' + (l + k) + ',' + tp + ' ' + (r - k) + ',' + tp + ' ' + r + ',' + y + ' ' + (r - k) + ',' + b + ' ' + (l + k) + ',' + b + ' ' + l + ',' + y + '" ' + c + '/>'; }
        case 'parallelogram': { const k = Math.min(22, w / 5); return '<polygon points="' + (l + k) + ',' + tp + ' ' + r + ',' + tp + ' ' + (r - k) + ',' + b + ' ' + l + ',' + b + '" ' + c + '/>'; }
        case 'cylinder': { const ry = 9; return '<g ' + c + '><path d="M' + l + ',' + (tp + ry) + ' A' + w / 2 + ',' + ry + ' 0 0 1 ' + r + ',' + (tp + ry) + ' V' + (b - ry) + ' A' + w / 2 + ',' + ry + ' 0 0 1 ' + l + ',' + (b - ry) + ' Z"/><path d="M' + l + ',' + (tp + ry) + ' A' + w / 2 + ',' + ry + ' 0 0 0 ' + r + ',' + (tp + ry) + '" fill="none"/></g>'; }
        case 'note': { const k = 14; return '<g ' + c + '><path d="M' + l + ',' + tp + ' H' + (r - k) + ' L' + r + ',' + (tp + k) + ' V' + b + ' H' + l + ' Z"/><path d="M' + (r - k) + ',' + tp + ' V' + (tp + k) + ' H' + r + '" fill="none"/></g>'; }
        default: return '<rect x="' + l + '" y="' + tp + '" width="' + w + '" height="' + h + '" rx="14" ' + c + '/>';
      }
    }
    function edgeEl(e) {
      const c = tone(e.color).stroke, pts = e.points, n = pts.length;
      const end = pts[n - 1], pre = pts[n - 2], start = pts[0], post = pts[1];
      const stroke = e.color ? c : (dark ? '#a1a1aa' : '#52525b');
      const dash = e.dash === 'dashed' ? '7 5' : e.dash === 'dotted' ? '2 5' : '';
      const bg = dark ? '#17171a' : '#ffffff';
      let s = '<path d="' + roundedPath(pts) + '" fill="none" stroke="' + stroke + '" stroke-width="1.7"' + (dash ? ' stroke-dasharray="' + dash + '"' : '') + ' stroke-linecap="round"/>';
      if (e.arrowEnd) s += '<polygon points="' + head(end[0], end[1], pre[0], pre[1]) + '" fill="' + stroke + '"/>';
      if (e.arrowStart) s += '<polygon points="' + head(start[0], start[1], post[0], post[1]) + '" fill="' + stroke + '"/>';
      if (e.label && e.lx != null) {
        s += '<rect x="' + (e.lx - e.label.length * 6.8 / 2 - 7) + '" y="' + (e.ly - 11) + '" width="' + (e.label.length * 6.8 + 14) + '" height="22" rx="7" fill="' + bg + '" stroke="' + (dark ? '#ffffff22' : '#00000014') + '"/>';
        s += '<text x="' + e.lx + '" y="' + (e.ly + 4.5) + '" text-anchor="middle" font-size="12" fill="' + (dark ? '#d4d4d8' : '#3f3f46') + '" font-family="' + FF + '">' + esc(e.label) + '</text>';
      }
      return s;
    }
    function scene(laid) {
      let s = '';
      laid.groups.forEach((g) => {
        const t = tone(g.color, false);
        s += '<rect x="' + g.x + '" y="' + g.y + '" width="' + g.w + '" height="' + g.h + '" rx="16" fill="' + (g.color ? t.stroke + (dark ? '14' : '0f') : (dark ? '#ffffff08' : '#00000005')) + '" stroke="' + t.stroke + '" stroke-dasharray="6 5" stroke-width="1.3"/>';
        if (g.label) s += '<text x="' + (g.x + 14) + '" y="' + (g.y + 20) + '" font-size="12" font-weight="600" fill="' + t.stroke + '" font-family="' + FF + '">' + esc(g.label) + '</text>';
      });
      laid.edges.forEach((e) => { s += edgeEl(e); });
      laid.nodes.forEach((n) => { s += shapeEl(n); if (n.lines.length) s += lines(n.lines, n.x, n.y, n.size, tone(n.color).text, 'middle', true); });
      laid.texts.forEach((t) => { s += lines(t.lines, t.x, t.y, t.size, t.color ? tone(t.color).stroke : tone().text, t.anchor, false); });
      return s;
    }
    try {
      const raw = decodeURIComponent(escape(atob(SPEC_B64))).trim().replace(/^```(?:json)?\s*/i, '').replace(/```\s*$/, '');
      const laid = layout(JSON.parse(raw));
      const box = document.getElementById('out');
      box.innerHTML = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="' + laid.minX + ' ' + laid.minY + ' ' + laid.width + ' ' + laid.height + '" width="' + laid.width + '" height="' + laid.height + '">' + scene(laid) + '</svg>';
      const svg = box.querySelector('svg');
      let k = 1, x = 0, y = 0;
      const apply = () => { svg.style.transform = 'translate(' + x + 'px,' + y + 'px) scale(' + k + ')'; };
      const fit = () => {
        const W = box.clientWidth, H = box.clientHeight;
        k = Math.min(W / laid.width, H / laid.height, 1.6) * 0.96;
        x = (W - laid.width * k) / 2; y = (H - laid.height * k) / 2; apply();
      };
      fit(); addEventListener('resize', fit);
      const zoomAt = (f, cx, cy) => { const nk = Math.min(8, Math.max(0.15, k * f)); const r = nk / k; x = cx - (cx - x) * r; y = cy - (cy - y) * r; k = nk; apply(); };
      const pts = new Map(); let lastD = 0, lastTap = 0;
      box.addEventListener('pointerdown', (e) => { box.setPointerCapture(e.pointerId); pts.set(e.pointerId, [e.clientX, e.clientY]); lastD = 0;
        if (pts.size === 1) { const t = Date.now(); if (t - lastTap < 300) fit(); lastTap = t; } });
      box.addEventListener('pointermove', (e) => {
        const p = pts.get(e.pointerId); if (!p) return;
        const prev = [p[0], p[1]]; pts.set(e.pointerId, [e.clientX, e.clientY]);
        if (pts.size === 1) { x += e.clientX - prev[0]; y += e.clientY - prev[1]; apply(); }
        else if (pts.size === 2) {
          const [a, b] = Array.from(pts.values());
          const d = Math.hypot(a[0] - b[0], a[1] - b[1]);
          const cx = (a[0] + b[0]) / 2, cy = (a[1] + b[1]) / 2;
          if (lastD) zoomAt(d / lastD, cx, cy);
          lastD = d;
          x += (e.clientX - prev[0]) / 2; y += (e.clientY - prev[1]) / 2; apply();
        }
      });
      const up = (e) => { pts.delete(e.pointerId); lastD = 0; };
      box.addEventListener('pointerup', up); box.addEventListener('pointercancel', up);
      box.addEventListener('wheel', (e) => { e.preventDefault(); zoomAt(e.deltaY < 0 ? 1.1 : 1 / 1.1, e.clientX, e.clientY); }, { passive: false });
    } catch (e) {
      document.getElementById('out').innerHTML = '<div id="err">Can’t draw this diagram. ' + esc(e && e.message ? e.message : e) + '</div>';
    }
    """#
}
