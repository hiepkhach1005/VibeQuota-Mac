// The details (Windows: the hover): draws one column of text segments from popup_segments.
// Behaviour: docs/SPEC.md.
import AppKit

/// Mac colour for a percentage, by what is LEFT: ≥30 label colour, 10–30 orange, <10 red.
func rem_color(_ remaining: Double?) -> NSColor {
    guard let r = remaining else { return .secondaryLabelColor }
    // macOS style (like the battery): plain text while there is room, orange when low, red when nearly out
    return r >= 30 ? .labelColor : r >= 10 ? .systemOrange : .systemRed
}

/// Draws one details column from popup_segments in the macOS system font (SF Pro). The Windows layout is a grid of
/// fixed character columns; here each piece of text is placed at the same column: numbers (and right-aligned
/// headers) end at their column, text starts at its column, so the layout is the same with a proportional font.
final class DetailsColumn: NSView {
    struct Item { var rect: NSRect; var text: String; var attrs: [NSAttributedString.Key: Any]; var tag: String }
    var items: [Item] = []
    var onTag: ((String) -> Void)?
    override var isFlipped: Bool { true }
    static let RIGHT_HEADS: Set<String> = ["Used", "Left", "Today", "7 days", "30 days", "Year", "All time"]
    static let PAD = NSSize(width: 18, height: 14)

    static func numeric(_ s: String) -> Bool {
        s == "–" || s == "-" || s.range(of: #"^[\$+−-]?[0-9][0-9,.]*[%KMB]?$"#, options: .regularExpression) != nil
    }

    /// lineHeight / titleHeight / pad: the defaults are a roomy layout; the module popup passes
    /// a compact grid (about 1.25 × the font size per line, as AppKit lays out SF Pro).
    init(_ segs: [Seg], attrs: (String) -> [NSAttributedString.Key: Any],
         lineHeight: CGFloat = 18, titleHeight: CGFloat = 24, pad: NSSize = DetailsColumn.PAD, blankHeight: CGFloat? = nil) {
        super.init(frame: .zero)
        // split into lines
        var lines: [[Seg]] = [[]]
        for (t, tag) in segs {
            let parts = t.components(separatedBy: "\n")
            for (i, p) in parts.enumerated() {
                if i > 0 { lines.append([]) }
                if !p.isEmpty { lines[lines.count - 1].append((p, tag)) }
            }
        }
        if lines.last?.isEmpty == true { lines.removeLast() }
        let cw = ("0" as NSString).size(withAttributes: attrs("")).width  // one character column
        let lh: CGFloat = lineHeight
        func width(_ t: String, _ a: [NSAttributedString.Key: Any]) -> CGFloat { (t as NSString).size(withAttributes: a).width }

        // pass 1: place every line on the grid; remember plain text lines that may need wrapping
        typealias Placed = (items: [Item], wrap: Bool, h: CGFloat)
        var placed: [Placed] = []
        for line in lines {
            var out: [Item] = []
            if line.isEmpty { placed.append((out, false, blankHeight ?? lh)); continue }  // spacer between blocks
            if line.contains(where: { $0.1 == "title" }) {  // title line: flows (bigger font)
                var x: CGFloat = 0
                for (t, tag) in line {
                    let a = attrs(tag); let w = width(t, a)
                    out.append(Item(rect: NSRect(x: x, y: 0, width: w, height: lh), text: t, attrs: a, tag: tag)); x += w
                }
                placed.append((out, false, titleHeight)); continue
            }
            if line.count == 1 && line[0].1 != "head" && line[0].1 != "" || (line.count == 1 && line[0].0.hasPrefix("Cost leaves")) {
                // a text line (notes, errors, Top tools): flows and wraps, it is not part of a table
                let (t, tag) = line[0]
                let a = attrs(tag)
                let lead = t.prefix { $0 == " " }.count
                let text = String(t.dropFirst(lead)).replacingOccurrences(of: "  ", with: "    ")  // wider gaps in SF Pro
                out.append(Item(rect: NSRect(x: CGFloat(lead) * cw, y: 0, width: width(text, a), height: lh), text: text, attrs: a, tag: tag))
                placed.append((out, true, lh)); continue
            }
            var col = 0
            var pctIndex = 0
            for (t, tag) in line {
                var a = attrs(tag)
                if tag.hasPrefix("pct_") {  // first % on a row is Used, the second Left: colour by what is left
                    let v = Double(t.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")) ?? 0
                    a[.foregroundColor] = rem_color(pctIndex == 0 ? 100 - v : v)
                    if pctIndex == 0, line.filter({ $0.1.hasPrefix("pct_") }).count == 2 {
                        let left = line.filter { $0.1.hasPrefix("pct_") }[1].0
                        a[.foregroundColor] = rem_color(Double(left.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")))
                    }
                    pctIndex += 1
                }
                // groups separated by two or more spaces keep their start / end column
                let chars = Array(t)
                var i = 0
                while i < chars.count {
                    if chars[i] == " " { i += 1; continue }
                    var j = i
                    while j < chars.count && !(chars[j] == " " && (j + 1 >= chars.count || chars[j + 1] == " ")) { j += 1 }
                    let g = String(chars[i..<j])
                    let toks = g.split(separator: " ").map(String.init)
                    if toks.count > 1 && toks.allSatisfy(DetailsColumn.numeric) {  // numbers 1 space apart: each on its own
                        var k = i
                        for tok in toks {
                            let end = col + k + tok.count
                            let w = width(tok, a)
                            out.append(Item(rect: NSRect(x: CGFloat(end) * cw - w, y: 0, width: w, height: lh), text: tok, attrs: a, tag: tag))
                            k += tok.count + 1
                        }
                    } else {
                        let w = width(g, a)
                        let right = DetailsColumn.numeric(g) || DetailsColumn.RIGHT_HEADS.contains(g)
                        let x = right ? CGFloat(col + j) * cw - w : CGFloat(col + i) * cw
                        out.append(Item(rect: NSRect(x: x, y: 0, width: w, height: lh), text: g, attrs: a, tag: tag))
                    }
                    i = j
                }
                col += chars.count
            }
            placed.append((out, false, lh))
        }
        // column width: the widest table line (lines of several pieces)
        var maxW: CGFloat = 300
        for p in placed where !p.wrap { maxW = max(maxW, p.items.map { $0.rect.maxX }.max() ?? 0) }
        // pass 2: wrap long single-text lines (Top tools, errors) to that width; stack lines
        var y = pad.height
        for p in placed {
            if p.wrap, let it = p.items.first, it.rect.maxX > maxW {
                let sep = it.text.contains("    ") ? "    " : " "
                var cur = ""
                var rows: [String] = []
                for w in it.text.components(separatedBy: sep) {
                    let cand = cur.isEmpty ? w : cur + sep + w
                    if !cur.isEmpty && it.rect.minX + width(cand, it.attrs) > maxW { rows.append(cur); cur = w } else { cur = cand }
                }
                if !cur.isEmpty { rows.append(cur) }
                for r in rows {
                    var n = it; n.text = r
                    n.rect = NSRect(x: it.rect.minX + pad.width, y: y, width: width(r, it.attrs), height: lh)
                    items.append(n); y += lh
                }
                continue
            }
            for var it in p.items { it.rect.origin.x += pad.width; it.rect.origin.y = y + (p.h - lh); items.append(it) }
            y += p.h
        }
        frame = NSRect(x: 0, y: 0, width: ceil(maxW + pad.width * 2), height: ceil(y + pad.height))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ r: NSRect) {
        for it in items { (it.text as NSString).draw(at: it.rect.origin, withAttributes: it.attrs) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let it = items.first(where: { $0.attrs[.init("vqtag")] != nil && $0.rect.insetBy(dx: -3, dy: -2).contains(p) }) { onTag?(it.tag) }
    }
    override func resetCursorRects() {
        for it in items where it.attrs[.init("vqtag")] != nil { addCursorRect(it.rect, cursor: .pointingHand) }
    }
}
