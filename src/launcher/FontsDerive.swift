// "Prepare fonts" of the text libraries' row (TextLibs.swift): the font requests the game's UI can make, derived from
// its style and layout files with Dota closed, written into the font pre-warm's file (textlibs/fonts-seen.txt, kept by
// the rebuilt PangoFT2 in the game, patches/textlibs/pango-0007) next to what the game learned. The pre-warm then
// prepares them at the next start, so the first match's text and fonts the game never showed before do not hitch.
//
// What a request is (read from the game's libraries, build 6998; FINDINGS 2026-12-01, "Fonts derived from the game's
// files"):
//   - libpanorama parses the font properties of a style: font-family (quotes dropped, white space around commas
//     dropped, other runs of white space made one space; the style file's @define names replaced), font-size in px,
//     font-weight by the first of these its value contains, ignoring case: normal 400, medium 500, semi-bold 600, bold
//     700, black 900, thin 100, light 300; font-style italic (2) or normal; font-stretch condensed (2), expanded (6) or
//     normal (4). A label's fields come from the rules that match it, by specificity and order, and the ones it does not
//     set from its parent (inherited). `ui-scale` multiplies the font size of the panel and its descendants (its y value).
//   - the window's scale is its height / 1080 (the UI is laid out for 1080 lines; CTopLevelWindow; an aspect limit
//     exists but is 0 unless the game sets one).
//   - libpanorama_text_pango builds the Pango description from "<family>,Arial" with pango_font_description_from_string,
//     sets the size to (int)(size * 1024) (truncated), the style, weight and stretch, and asks the font map for it
//     (pango_font_map_load_font) and for its metrics (pango_context_get_metrics), with the context's language (the
//     game's, e.g. en-us) at PangoFT2's default 72 dpi and no matrix.
//   - text-overflow: shrink lowers the size of a label whose text does not fit to whole pixels (floor), so such a label
//     also asks for the whole sizes under its own.
// The rest of what the pre-warm prepares follows from these: Pango's metrics of each font a request loads make
// fontsets of their own (the font's own name at an absolute size), which the pre-warm recreates by asking for the
// metrics as the game does.
//
// Everything here is pure (no app globals): style and layout text in, ranked requests and the file's text out; tested
// in `make -C src test`. The files are the decompiled copies the bundled ValveResourceFormat CLI makes (TextLibs.swift);
// nothing of them is kept.
import Foundation

// MARK: - Style values (libpanorama's parsers)

/// The weight Panorama gives a font-weight value: the first of its names the value contains (ignoring case), in
/// libpanorama's order; nil: none (the field stays unset).
func panoramaWeight(_ value: String) -> Int? {
    let v = value.lowercased()
    if v.contains("normal") { return 400 }
    for (name, weight) in [("medium", 500), ("semi-bold", 600), ("bold", 700), ("black", 900), ("thin", 100), ("light", 300)]
    where v.contains(name) { return weight }
    return nil
}

/// font-style: italic 2 (Pango's PANGO_STYLE_ITALIC), normal 0; nil: neither.
func panoramaStyle(_ value: String) -> Int? {
    let v = value.lowercased()
    if v.contains("normal") { return 0 }
    if v.contains("italic") { return 2 }
    return nil
}

/// font-stretch: condensed 2, expanded 6, normal 4 (Pango's values); nil: none of them.
func panoramaStretch(_ value: String) -> Int? {
    let v = value.lowercased()
    if v.contains("normal") { return 4 }
    if v.contains("condensed") { return 2 }
    if v.contains("expanded") { return 6 }
    return nil
}

/// A font-family value as libpanorama stores it: quotes dropped, leading and trailing white space and white space next to
/// a comma dropped, other runs of white space made one space.
func panoramaFamily(_ value: String) -> String {
    var out = "", pending = false, afterComma = false
    for ch in value {
        if ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "\u{0B}" || ch == "\u{0C}" {
            if !out.isEmpty { pending = true }
            continue
        }
        if ch == "\"" || ch == "'" { continue }
        if pending && ch != "," && !afterComma { out.append(" ") }
        out.append(ch)
        pending = false
        afterComma = ch == ","
    }
    return out
}

/// "18px" or "18": the number; nil: another unit or not a number.
func panoramaPixels(_ value: String) -> Double? {
    var v = value.trimmingCharacters(in: .whitespaces)
    if v.hasSuffix("px") { v = String(v.dropLast(2)).trimmingCharacters(in: .whitespaces) }
    guard let d = Double(v), d.isFinite else { return nil }
    return d
}

/// The y factor of a ui-scale value ("80%", "50% 100% 150%": x y z); nil: not percentages.
func panoramaUIScaleY(_ value: String) -> Double? {
    let parts = value.split(whereSeparator: { $0 == " " || $0 == "\t" })
    var factors: [Double] = []
    for p in parts {
        guard p.hasSuffix("%"), let d = Double(p.dropLast()), d.isFinite else { return nil }
        factors.append(d / 100)
    }
    guard !factors.isEmpty else { return nil }
    return factors.count > 1 ? factors[1] : factors[0]
}

/// The UI's scale in a window of this height (CTopLevelWindow: height / 1080, in float).
func panoramaWindowScale(height: Int) -> Float { Float(max(height, 1)) / 1080 }

/// The size Pango gets for a font of `pixels` under a ui-scale product `uiScale` in a window of scale `scale`:
/// (int)(size * 1024), the size computed in float as the game does.
func panoramaPangoSize(pixels: Double, uiScale: Double, scale: Float) -> Int {
    let size = Float(Float(pixels) * Float(uiScale)) * scale
    return Int(size * 1024)
}

/// The language Pango's context has in the game for Steam's language name of Dota 2 (appmanifest_570.acf, UserConfig
/// "language"): libpanorama_text_pango's table maps the name to a locale, which Pango writes in lower case with "-".
func panoramaLanguage(_ steamLanguage: String?) -> String {
    let table: [String: String] = ["english": "en-us", "german": "de-de", "french": "fr-fr", "italian": "it-it", "koreana": "ko-kr",
                                   "spanish": "es-es", "schinese": "zh-cn", "tchinese": "zh-tw", "russian": "ru-ru", "thai": "th-th",
                                   "japanese": "ja-jp", "portuguese": "pt-pt", "polish": "pl-pl", "danish": "da-dk", "dutch": "nl-nl",
                                   "finnish": "fi-fi", "norwegian": "no-no", "swedish": "sv-se", "hungarian": "hu-hu", "czech": "cs-cz",
                                   "romanian": "ro-ro", "turkish": "tr-tr", "brazilian": "pt-br", "bulgarian": "bg-bg", "greek": "el-gr",
                                   "ukrainian": "uk-ua", "latam": "es-419", "vietnamese": "vi-vn", "indonesian": "id-id"]
    return table[(steamLanguage ?? "english").lowercased()] ?? "en-us"
}

// MARK: - Style files

/// One rule of a style file, for one selector: the selector, its specificity, its order and the font properties.
struct StyleRule {
    let selector: [SelectorPart]
    let specificity: Int        // ids * 10^6 + classes and states * 10^3 + types
    let order: Int
    let properties: [String: String]
    let pseudo: Bool            // it needs a state (:hover, :selected ...)
}

/// One compound of a selector and the combinator before it (" " descendant, ">" child).
struct SelectorPart {
    let combinator: Character
    let type: String?
    let ids: [String]
    let classes: [String]
    let states: [String]        // pseudo-classes but :not(...)
    let notClasses: [String]    // :not(.x)
}

/// The properties the derivation reads.
let fontStyleProperties: Set<String> = ["font-family", "font-size", "font-weight", "font-style", "font-stretch", "text-overflow",
                                        "ui-scale", "ui-scale-y"]
let fontInheritedProperties = ["font-family", "font-size", "font-weight", "font-style", "font-stretch"]

/// A decompiled style file: its rules with font properties and its @define names. Comments, @keyframes and other @ blocks
/// are left out (no keyframe of the game sets a font property).
func parseStyleFile(_ text: String) -> (rules: [StyleRule], defines: [String: String]) {
    let t = Array(stripStyleComments(text).utf8)
    var rules: [StyleRule] = [], defines: [String: String] = [:]
    var i = 0, order = 0
    func string(_ a: Int, _ b: Int) -> String { String(decoding: t[a..<b], as: UTF8.self) }
    func skipSpace() { while i < t.count, t[i] == 32 || t[i] == 9 || t[i] == 10 || t[i] == 13 { i += 1 } }
    func blockEnd(_ from: Int) -> Int { // index after the matching "}"; from is after "{"
        var depth = 1, j = from
        while j < t.count && depth > 0 { if t[j] == 123 { depth += 1 } else if t[j] == 125 { depth -= 1 }; j += 1 }
        return j
    }
    func find(_ byte: UInt8, _ from: Int) -> Int? { var j = from; while j < t.count { if t[j] == byte { return j }; j += 1 }; return nil }
    while true {
        skipSpace()
        guard i < t.count else { break }
        if t[i] == 64 { // "@"
            let semi = find(59, i), brace = find(123, i)
            if let s = semi, brace == nil || s < brace! {
                let body = string(i + 1, s)
                if body.hasPrefix("define"), let colon = body.firstIndex(of: ":") {
                    let name = body[body.index(body.startIndex, offsetBy: 6)..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
                    let value = body[body.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { defines[name] = value }
                }
                i = s + 1
                continue
            }
            guard let b = brace else { break }
            i = blockEnd(b + 1)
            continue
        }
        guard let b = find(123, i) else { break }
        let selectors = string(i, b)
        let end = blockEnd(b + 1)
        let body = string(b + 1, max(b + 1, end - 1))
        i = end
        var properties: [String: String] = [:]
        for declaration in body.split(separator: ";") {
            guard let colon = declaration.firstIndex(of: ":") else { continue }
            let name = declaration[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard fontStyleProperties.contains(name) else { continue }
            properties[name] = declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !properties.isEmpty else { continue }
        for s in selectors.split(separator: ",") {
            guard let parts = parseSelector(String(s)) else { continue }
            order += 1
            let ids = parts.reduce(0) { $0 + $1.ids.count }
            let classes = parts.reduce(0) { $0 + $1.classes.count + $1.states.count + $1.notClasses.count }
            let types = parts.reduce(0) { $0 + ($1.type == nil ? 0 : 1) }
            rules.append(StyleRule(selector: parts, specificity: ids * 1_000_000 + classes * 1000 + types, order: order,
                                   properties: properties, pseudo: parts.contains { !$0.states.isEmpty }))
        }
    }
    return (rules, defines)
}

func stripStyleComments(_ text: String) -> String {
    var out = "", rest = Substring(text)
    while let start = rest.range(of: "/*") {
        out += rest[..<start.lowerBound]
        guard let end = rest[start.upperBound...].range(of: "*/") else { return out }
        rest = rest[end.upperBound...]
    }
    return out + rest
}

/// A selector's compounds ("A.b #c > d:hover"); nil: a form this parser does not know (the rule is left out).
func parseSelector(_ text: String) -> [SelectorPart]? {
    let spaced = text.replacingOccurrences(of: ">", with: " > ")
    var parts: [SelectorPart] = []
    var combinator: Character = " "
    for token in spaced.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }) {
        if token == ">" { combinator = ">"; continue }
        guard let part = parseCompound(String(token), combinator) else { return nil }
        parts.append(part)
        combinator = " "
    }
    return parts.isEmpty ? nil : parts
}

private func isNameChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "-" || c == "_" }

func parseCompound(_ token: String, _ combinator: Character) -> SelectorPart? {
    let chars = Array(token)
    var i = 0
    var type: String?
    func name() -> String { var s = ""; while i < chars.count, isNameChar(chars[i]) { s.append(chars[i]); i += 1 }; return s }
    if i < chars.count, chars[i] == "*" { i += 1 } else if i < chars.count, chars[i].isLetter || chars[i] == "_" { type = name() }
    var ids: [String] = [], classes: [String] = [], states: [String] = [], notClasses: [String] = []
    while i < chars.count {
        let c = chars[i]; i += 1
        switch c {
        case "#": let n = name(); guard !n.isEmpty else { return nil }; ids.append(n)
        case ".": let n = name(); guard !n.isEmpty else { return nil }; classes.append(n)
        case ":":
            let n = name(); guard !n.isEmpty else { return nil }
            if i < chars.count, chars[i] == "(" {
                guard let close = chars[i...].firstIndex(of: ")") else { return nil }
                let inner = String(chars[(i + 1)..<close]).trimmingCharacters(in: .whitespaces)
                i = close + 1
                if n == "not" { if inner.hasPrefix(".") { notClasses.append(String(inner.dropFirst())) }; continue }
                states.append(n + "(" + inner + ")")
            } else { states.append(n) }
        default: return nil
        }
    }
    return SelectorPart(combinator: combinator, type: type, ids: ids, classes: classes, states: states, notClasses: notClasses)
}

/// A family value with the @define names replaced (the whole value, or each name of a list; at most 5 levels), as
/// libpanorama stores it, with ",Arial" as libpanorama_text_pango adds it.
func resolvedFamily(_ value: String, _ defines: [String: String]) -> String {
    func resolve(_ v: String, _ depth: Int) -> String {
        let x = v.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = x.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if depth < 5, let d = defines[bare] { return resolve(d, depth + 1) }
        if x.contains(",") { return x.split(separator: ",", omittingEmptySubsequences: false).map { resolve(String($0), depth + 1) }.joined(separator: ",") }
        return x
    }
    return panoramaFamily(resolve(value, 0)) + ",Arial"
}

// MARK: - Layout files

/// A panel of a layout file: its type, id and classes (the class attribute), and its place in the file.
final class LayoutPanel {
    let type: String
    let id: String?
    let classes: Set<String>
    weak var parent: LayoutPanel?
    var children: [LayoutPanel] = []
    var own: [(Int, Int, [String: String])]? // the static rules' properties, by (specificity, order); cached
    var conditional: [Int] = []              // the rules (indexes) that match it only conditionally; with own
    var merged: [String: String]?            // own, applied in order; cached
    init(type: String, id: String?, classes: Set<String>, parent: LayoutPanel?) {
        self.type = type; self.id = id; self.classes = classes; self.parent = parent
    }
    var isLabel: Bool { type.hasSuffix("Label") }
}

/// A decompiled layout file: the style files it includes (in order; paths under panorama/, ".css") and its panel trees
/// (the root's panel and each snippet's, whose parent is not known).
struct LayoutFile {
    var styles: [String] = []
    var trees: [LayoutPanel] = []
}

/// Reads a layout file's XML. Panels with a text attribute that are not labels (buttons, toggles) get a Label child, as
/// the game makes one for their text. nil: not XML.
func parseLayoutFile(_ data: Data) -> LayoutFile? {
    final class Reader: NSObject, XMLParserDelegate {
        var file = LayoutFile()
        var stack: [LayoutPanel?] = []   // nil: an element that is no panel (styles, scripts, include, snippets)
        var depth = 0
        var inSnippet = 0
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            depth += 1
            if name == "include", let src = attributes["src"], let css = layoutStyleInclude(src) { file.styles.append(css) }
            if ["root", "styles", "scripts", "include", "snippets"].contains(name) { stack.append(nil); return }
            if name == "snippet" { inSnippet += 1; stack.append(nil); return }
            let parent = stack.last ?? nil
            if parent == nil && stack.contains(where: { $0 != nil }) { stack.append(nil); return } // inside a non-panel in a panel
            let panel = LayoutPanel(type: name, id: attributes["id"], classes: Set((attributes["class"] ?? "").split(separator: " ").map(String.init)),
                                    parent: parent)
            if let p = parent { p.children.append(panel) } else { file.trees.append(panel) }
            if attributes["text"] != nil && !panel.isLabel {
                panel.children.append(LayoutPanel(type: "Label", id: nil, classes: [], parent: panel))
            }
            stack.append(panel)
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
            if name == "snippet" { inSnippet -= 1 }
            if !stack.isEmpty { stack.removeLast() }
        }
    }
    let parser = XMLParser(data: data)
    let reader = Reader()
    parser.delegate = reader
    guard parser.parse() else { return reader.file.trees.isEmpty ? nil : reader.file }
    return reader.file
}

/// "s2r://panorama/styles/x.vcss" -> "styles/x.css"; nil: not a style file.
func layoutStyleInclude(_ src: String) -> String? {
    guard src.hasPrefix("s2r://panorama/"), src.hasSuffix(".vcss") else { return nil }
    return String(src.dropFirst("s2r://panorama/".count).dropLast(".vcss".count)) + ".css"
}

// MARK: - The cascade

enum SelectorMatch { case no, yes, conditional }

/// Whether a compound matches the panel: yes, no, or conditional (a class, id or state the file does not show, which the
/// game may set: a class from code, :hover).
func compoundMatch(_ panel: LayoutPanel, _ part: SelectorPart) -> SelectorMatch {
    if let t = part.type, t != panel.type { return .no }
    var conditional = false
    for i in part.ids where panel.id != i {
        if panel.id != nil { return .no }
        conditional = true
    }
    for c in part.classes where !panel.classes.contains(c) { conditional = true }
    for c in part.notClasses where panel.classes.contains(c) { return .no }
    if !part.states.isEmpty { conditional = true }
    return conditional ? .conditional : .yes
}

/// Whether a selector matches the panel in its file: yes (by what the file shows), conditional (it needs a class, id or
/// state the file does not show, or an ancestor outside the file) or no.
func selectorMatch(_ panel: LayoutPanel, _ selector: [SelectorPart]) -> SelectorMatch {
    guard let last = selector.last else { return .no }
    let m = compoundMatch(panel, last)
    if m == .no { return .no }
    var conditional = m == .conditional
    var current = panel.parent
    var combinator = last.combinator
    var i = selector.count - 2
    while i >= 0 {
        let part = selector[i]
        if combinator == ">" {
            if let c = current {
                let r = compoundMatch(c, part)
                if r == .no { return .no }
                if r == .conditional { conditional = true }
                current = c.parent
            } else { conditional = true }
        } else {
            var a = current
            var found: LayoutPanel?
            while let x = a {
                if compoundMatch(x, part) == .yes { found = x; break }
                a = x.parent
            }
            if let f = found { current = f.parent } else { conditional = true }
        }
        combinator = part.combinator
        i -= 1
    }
    return conditional ? .conditional : .yes
}

/// A label's font as the game would ask for it, before the window's scale.
struct LabelFont: Hashable {
    var family: String?          // nil: none set (Label's own rule sets one in the game's styles)
    var pixels: Double?
    var weight = 400, style = 0, stretch = 4
    var uiScale = 1.0
    var shrink = false
    var shrinkMin: Double?
}

/// Matches every rule against the panel once: the static ones' properties and the conditional ones' indexes.
func matchRules(_ panel: LayoutPanel, _ rules: [StyleRule]) {
    guard panel.own == nil else { return }
    var own: [(Int, Int, [String: String])] = [], conditional: [Int] = []
    for (i, r) in rules.enumerated() {
        switch selectorMatch(panel, r.selector) {
        case .yes: own.append((r.specificity, r.order, r.properties))
        case .conditional: conditional.append(i)
        case .no: break
        }
    }
    panel.own = own
    panel.conditional = conditional
}

/// The fields a panel's own rules set: the static ones, and `extra` (a conditional rule) on top, by specificity and order.
func ownProperties(_ panel: LayoutPanel, _ rules: [StyleRule], extra: StyleRule? = nil) -> [String: String] {
    matchRules(panel, rules)
    if extra == nil, let merged = panel.merged { return merged }
    var matched = panel.own!
    if let e = extra { matched.append((e.specificity, e.order, e.properties)) }
    matched.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
    var own: [String: String] = [:]
    for m in matched { own.merge(m.2) { _, new in new } }
    if extra == nil { panel.merged = own }
    return own
}

/// The label's computed font: each field from the nearest panel up the tree that sets it (text-overflow from the label
/// only), ui-scale multiplied down the tree; `extra` applied at `extraAt`.
func computedFont(_ label: LayoutPanel, _ rules: [StyleRule], _ defines: [String: String], extra: StyleRule? = nil,
                  extraAt: LayoutPanel? = nil) -> LabelFont {
    var chain: [LayoutPanel] = []
    var p: LayoutPanel? = label
    while let x = p { chain.append(x); p = x.parent }
    var fields: [String: String] = [:]
    var scale = 1.0
    var overflow: String?
    for panel in chain.reversed() {
        let own = ownProperties(panel, rules, extra: panel === extraAt ? extra : nil)
        for k in fontInheritedProperties { if let v = own[k] { fields[k] = v } }
        if let us = own["ui-scale-y"] ?? own["ui-scale"], let y = panoramaUIScaleY(us) { scale *= y }
        overflow = panel === label ? own["text-overflow"] : nil
    }
    var f = LabelFont()
    f.family = fields["font-family"].map { resolvedFamily($0, defines) }
    f.pixels = fields["font-size"].flatMap(panoramaPixels)
    f.weight = fields["font-weight"].flatMap(panoramaWeight) ?? 400
    f.style = fields["font-style"].flatMap(panoramaStyle) ?? 0
    f.stretch = fields["font-stretch"].flatMap(panoramaStretch) ?? 4
    f.uiScale = scale
    if let o = overflow?.lowercased(), o.contains("shrink") {
        f.shrink = true
        if let r = o.range(of: #"min\(\s*([0-9.]+)\s*px\s*\)"#, options: .regularExpression) {
            f.shrinkMin = Double(o[r].filter { $0.isNumber || $0 == "." })
        }
    }
    return f
}

/// One label's fonts: its own (static) and one per conditional rule that changes it, with whether that rule needs a
/// state (:hover ...).
func labelFonts(_ label: LayoutPanel, _ rules: [StyleRule], _ defines: [String: String]) -> (base: LabelFont, variants: [(LabelFont, Bool)]) {
    let base = computedFont(label, rules, defines)
    var variants: [(LabelFont, Bool)] = []
    var chain: [LayoutPanel] = []
    var p: LayoutPanel? = label
    while let x = p { chain.append(x); p = x.parent }
    // each conditional rule at the nearest panel of the chain it matches conditionally
    var seen = Set<Int>()
    for panel in chain {
        matchRules(panel, rules)
        for i in panel.conditional where seen.insert(i).inserted {
            let rule = rules[i]
            if panel !== label && !fontInheritedProperties.contains(where: { rule.properties[$0] != nil }) &&
                rule.properties["ui-scale"] == nil && rule.properties["ui-scale-y"] == nil { continue }
            let v = computedFont(label, rules, defines, extra: rule, extraAt: panel)
            if v != base { variants.append((v, rule.pseudo)) }
        }
    }
    return (base, variants)
}

// MARK: - Requests and their order

/// A font request as libpanorama_text_pango makes it (the pre-warm's key; mask 63, en-us etc. added when written).
struct FontRequest: Hashable {
    let family: String
    let weight: Int
    let style: Int
    let stretch: Int
    let size: Int        // Pango units
}

/// The families Label's rule in the game's base style gives when nothing else sets one (dotastyles: Label { font-family:
/// defaultFont; font-size: 18px }); used only when a label's rules set none.
let panoramaDefaultLabelPixels = 18.0

/// The weights of the order (FINDINGS 2026-12-01, "Fonts derived..."; chosen on the owner's replay key at 2560x1440):
/// a label in a HUD file counts 4, one elsewhere 1; a variant by a conditional rule half of that (a state such as :hover a
/// tenth more); each whole size a shrinking label can take, the label's weight / (1 + the pixels under its own size),
/// down to 35% under it (or its min()).
struct RequestWeights {
    var hud = 4.0, variant = 0.5, state = 0.1, shrink = 1.0, shrinkDepth = 0.35
}

/// Adds one layout file's labels to the scores.
func scoreLabels(_ file: LayoutFile, styles: [String: (rules: [StyleRule], defines: [String: String])], hud: Bool,
                 defaultFamily: String, height: Int, weights: RequestWeights = RequestWeights(),
                 into scores: inout [FontRequest: Double], stop: () -> Bool = { false }) {
    var rules: [StyleRule] = [], defines: [String: String] = [:]
    var base = 0
    for css in file.styles {
        guard let s = styles[css] else { continue }
        for (k, v) in s.defines where defines[k] == nil { defines[k] = v }
        rules += s.rules.map { StyleRule(selector: $0.selector, specificity: $0.specificity, order: base + $0.order,
                                         properties: $0.properties, pseudo: $0.pseudo) }
        base += 1_000_000
    }
    let scale = panoramaWindowScale(height: height)
    let fileWeight = hud ? weights.hud : 1.0
    func add(_ f: LabelFont, _ w: Double) {
        let family = f.family ?? defaultFamily
        let pixels = f.pixels ?? panoramaDefaultLabelPixels
        guard pixels > 0 else { return }
        let size = panoramaPangoSize(pixels: pixels, uiScale: f.uiScale, scale: scale)
        guard size > 0 else { return }
        scores[FontRequest(family: family, weight: f.weight, style: f.style, stretch: f.stretch, size: size), default: 0] += w
        guard f.shrink else { return }
        let s = Double(size) / 1024
        let floorMin = f.shrinkMin.map { Double(panoramaPangoSize(pixels: $0, uiScale: 1, scale: scale)) / 1024 } ?? 1
        let low = max(Int(s * (1 - weights.shrinkDepth)), Int(floorMin))
        let top = Double(Int(s)) == s ? Int(s) - 1 : Int(s)
        guard top >= max(low, 1) else { return }
        for i in stride(from: top, through: max(low, 1), by: -1) {
            scores[FontRequest(family: family, weight: f.weight, style: f.style, stretch: f.stretch, size: i * 1024), default: 0] +=
                w * weights.shrink / (1 + (s - Double(i)))
        }
    }
    func walk(_ p: LayoutPanel) {
        if stop() { return }
        if p.isLabel {
            let (b, variants) = labelFonts(p, rules, defines)
            add(b, fileWeight)
            for (v, state) in variants { add(v, fileWeight * weights.variant * (state ? weights.state : 1)) }
        }
        for c in p.children { walk(c) }
    }
    for t in file.trees { walk(t) }
}

/// Whether a layout or style path is the match's HUD (layout/hud/, styles/hud/, or "hud" in the file's name).
func isHUDFile(_ path: String) -> Bool {
    path.contains("/hud/") || path.hasPrefix("hud/") || (path.split(separator: "/").last?.contains("hud") ?? false)
}

/// The requests by score, highest first (ties by family, size, weight: stable).
func rankedRequests(_ scores: [FontRequest: Double]) -> [FontRequest] {
    scores.sorted { a, b in
        if a.value != b.value { return a.value > b.value }
        if a.key.family != b.key.family { return a.key.family < b.key.family }
        if a.key.size != b.key.size { return a.key.size < b.key.size }
        if a.key.weight != b.key.weight { return a.key.weight < b.key.weight }
        if a.key.style != b.key.style { return a.key.style < b.key.style }
        return a.key.stretch < b.key.stretch
    }.map { $0.key }
}

// MARK: - The pre-warm's file

/// The pre-warm's limits (pangofc-prewarm.c): fontsets in the file.
let fontsSeenMaxEntries = 512

/// One entry of the file: its identity (the e line without the session and the font count) and its whole text.
struct FontsSeenEntry {
    let identity: String
    let text: String          // e line and its c/g/m/d lines, each ending in "\n"
    let derived: Bool
}

/// A fonts-seen file read: its header fields and entries; nil: no file, or not this version's.
struct FontsSeenFile {
    var session = 1
    var appFonts: Int?
    var hook: Int?
    var prewarm: String?
    var entries: [FontsSeenEntry] = []
    var learned: [FontsSeenEntry] { entries.filter { !$0.derived } }
    var derived: [FontsSeenEntry] { entries.filter { $0.derived } }
    /// The context language most learned entries have (the e line's fourth field); nil: none learned.
    var contextLanguage: String? {
        var counts: [String: Int] = [:]
        for e in learned { let f = e.identity.split(separator: "\t", omittingEmptySubsequences: false); if f.count > 1 { counts[String(f[1]), default: 0] += 1 } }
        return counts.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
    }
}

func parseFontsSeen(_ text: String?) -> FontsSeenFile? {
    guard let text = text else { return nil }
    var file = FontsSeenFile()
    var header = false
    var current: (identity: String, text: String, derived: Bool)?
    func flush() { if let c = current { file.entries.append(FontsSeenEntry(identity: c.identity, text: c.text, derived: c.derived)) }; current = nil }
    for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
        if line.hasPrefix("#") { continue }
        if !header { guard line == "fonts-seen 1" else { return nil }; header = true; continue }
        let f = line.split(separator: "\t", omittingEmptySubsequences: false)
        switch f[0] {
        case "session": if f.count == 2, let v = Int(f[1]) { file.session = v }
        case "appfonts": if f.count == 2 { file.appFonts = Int(f[1]) }
        case "hook": if f.count == 2 { file.hook = Int(f[1]) }
        case "prewarm": file.prewarm = String(line)
        case "e":
            flush()
            guard f.count == 19 else { continue }
            current = ((f[2...16] + [f[18]]).joined(separator: "\t"), String(line) + "\n", false)
        case "c", "g", "m": if current != nil { current!.text += line + "\n" }
        case "d": if current != nil { current!.derived = true; current!.text += line + "\n" }
        default: break
        }
    }
    flush()
    return header ? file : nil
}

/// A derived entry's text: the request as libpanorama_text_pango makes it (mask 63: family, style, variant, weight,
/// stretch, size; not absolute; 72 dpi; no matrix; one font), the characters to shape (printable ASCII; the pre-warm also
/// shapes the digits), the metrics of its first font, and the "d" line that marks it as derived.
func derivedEntryText(_ r: FontRequest, session: Int, language: String) -> (identity: String, text: String) {
    let fields = [language, language, "0x1.2p+6", "0x1p+0", "0x0p+0", "0x0p+0", "0x1p+0", "63", String(r.style), "0", String(r.weight),
                  String(r.stretch), "0", String(r.size), "0"]
    let family = "=" + r.family.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\t", with: "\\t")
        .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
    let identity = (fields + [family]).joined(separator: "\t")
    let e = (["e", String(max(session, 1))] + fields + ["1", family]).joined(separator: "\t")
    return (identity, e + "\nc\t0\t20-7e\nm\t0\t\(language)\nd\n")
}

/// The file with the derived part replaced: the learned entries first, unchanged (they win: a derived request the game
/// learned is left out), then the derived ones in order, up to the file's 512 fontsets. The header keeps the learned
/// values; a file without them gets `appFonts` (a lower bound: the font files the game adds) and the hook (the game always
/// sets its font-opening hook). The prewarm line is kept.
func mergedFontsSeen(_ existing: FontsSeenFile?, derived requests: [FontRequest], language: String, appFonts: Int,
                     limit: Int = fontsSeenMaxEntries) -> (text: String, learned: Int, derived: Int) {
    let file = existing ?? FontsSeenFile()
    let learned = file.learned
    var seen = Set(learned.map { $0.identity })
    var out = "# Dota 2 Launcher, experimental text libraries: the fonts the game's text used, learned by the app's Pango\n" +
        "# (pangofc-prewarm.c) and loaded again early in the next start of the game. Safe to delete.\n" +
        "fonts-seen 1\nsession\t\(file.session)\nappfonts\t\(file.appFonts ?? appFonts)\nhook\t\(file.hook ?? 1)\n"
    if let p = file.prewarm { out += p + "\n" }
    var count = 0
    for e in learned.prefix(limit) { out += e.text; count += 1 }
    var derived = 0
    for r in requests where count < limit {
        let (identity, text) = derivedEntryText(r, session: file.session, language: language)
        guard seen.insert(identity).inserted else { continue }
        out += text; count += 1; derived += 1
    }
    return (out, min(learned.count, limit), derived)
}

// MARK: - The game's settings

/// A value of the game's video.txt ("setting.defaultresheight"		"1440"); nil: not there.
func videoSetting(_ text: String, _ key: String) -> String? {
    for line in text.split(whereSeparator: \.isNewline) {
        let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
        if parts.count >= 5, parts[1] == key { return String(parts[3]) }
    }
    return nil
}

/// The language Steam runs an app in, from its app manifest (appmanifest_570.acf: "UserConfig" { "language" "..." });
/// nil: none named.
func appManifestLanguage(_ text: String) -> String? {
    guard let user = text.range(of: "\"UserConfig\"") else { return nil }
    let rest = text[user.upperBound...]
    guard let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") else { return nil }
    return videoSetting(String(rest[open...close]), "language").flatMap { $0.isEmpty ? nil : $0.lowercased() }
}
