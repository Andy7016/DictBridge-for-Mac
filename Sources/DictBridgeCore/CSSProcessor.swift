import CryptoKit
import Foundation

/// Adapts dictionary style sheets to the converted XHTML.
///
/// The HTML parser lower-cases element names (`<EN>` → `<en>`), but CSS type selectors are
/// case-sensitive in XHTML, so selectors such as `EXAMPLE{…}` are lower-cased to match.
/// `url(...)` references are rewritten to bundle-relative paths.
public enum CSSProcessor {

    public static func scopeName(bundleIdentifier: String) -> String {
        let digest = SHA256.hash(data: Data(bundleIdentifier.utf8))
            .prefix(6).map { String(format: "%02x", $0) }.joined()
        return "dbs-\(digest)"
    }

    /// Extra rules appended to every converted dictionary.
    public static func additions(darkMode: DarkMode) -> String {
        baseAdditions + "\n" + darkMode.styleAdditions
    }

    static let baseAdditions = """

    /* ---- added by DictBridge ---- */
    a.dictbridge-click { color: inherit; text-decoration: inherit; cursor: pointer; }
    a.dictbridge-sound { cursor: pointer; }
    .dictbridge-headword { font-size: 150%; font-weight: bold; margin: 0 0 0.4em 0; }
    /* The look-up popover (force click) shows only the start of each entry and ignores clicks,
       so click-only buttons, tabs and speaker icons are hidden there to bring the definition up. */
    html.apple_client-panel .dictbridge-control { display: none !important; }
    """

    /// - Parameter adaptColors: give the colors in declarations a Dark Mode counterpart
    ///   (see `DarkColors`).
    public static func process(_ css: String, adaptColors: Bool = false, scope: String? = nil) -> String {
        let s = Array(stripComments(css).unicodeScalars)
        var out = String.UnicodeScalarView()
        // Declarations of the current top-level block, adapted as a whole when it closes.
        var declarations = String.UnicodeScalarView()
        func flushDeclarations() {
            guard !declarations.isEmpty else { return }
            let text = String(declarations)
            out.append(contentsOf: (adaptColors ? DarkColors.adaptDeclarations(text) : text).unicodeScalars)
            declarations = String.UnicodeScalarView()
        }
        var prelude = String.UnicodeScalarView()
        // true: block contains rules (top level, @media...); false: declarations
        var stack: [Bool] = []
        var quote: Unicode.Scalar?
        var i = 0

        func inRules() -> Bool { stack.last ?? true }

        while i < s.count {
            let c = s[i]
            i += 1
            if let q = quote {
                if inRules() { prelude.append(c) } else { declarations.append(c) }
                if c == "\\" && i < s.count {
                    if inRules() { prelude.append(s[i]) } else { declarations.append(s[i]) }
                    i += 1
                } else if c == q {
                    quote = nil
                }
                continue
            }
            if c == "\"" || c == "'" {
                quote = c
                if inRules() { prelude.append(c) } else { declarations.append(c) }
                continue
            }
            if inRules() {
                switch c {
                case "{":
                    let p = String(prelude)
                    let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.hasPrefix("@") {
                        let keyword = trimmed.dropFirst().prefix { $0.isLetter || $0 == "-" }.lowercased()
                        out.append(contentsOf: p.unicodeScalars)
                        out.append("{")
                        stack.append(["media", "supports", "document", "layer", "container", "-moz-document"].contains(keyword))
                    } else {
                        let selector = lowercaseTypeSelectors(p)
                        out.append(contentsOf: (scope.map { scopeSelectors(selector, to: $0) } ?? selector).unicodeScalars)
                        out.append("{")
                        stack.append(false)
                    }
                    prelude = String.UnicodeScalarView()
                case "}":
                    out.append(contentsOf: prelude)
                    out.append("}")
                    prelude = String.UnicodeScalarView()
                    if !stack.isEmpty { stack.removeLast() }
                case ";":
                    let statement = String(prelude).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !(statement.hasPrefix("@charset") || statement.hasPrefix("@import")) {
                        out.append(contentsOf: prelude)
                        out.append(";")
                    }
                    prelude = String.UnicodeScalarView()
                default:
                    prelude.append(c)
                }
            } else {
                declarations.append(c)
                if c == "{" {
                    stack.append(false)
                } else if c == "}" {
                    stack.removeLast()
                    if inRules() { flushDeclarations() }
                }
            }
        }
        flushDeclarations()
        out.append(contentsOf: prelude)
        // Close blocks the sheet left open, so whatever follows it (the next sheet, DictBridge's
        // additions) is not swallowed by an unfinished rule.
        if !stack.isEmpty {
            if let last = out.last, last != "}" && last != ";" && last != "{" && !stack.last! { out.append(";") }
            out.append(contentsOf: String(repeating: "}", count: stack.count).unicodeScalars)
        }
        return rewriteURLs(in: String(out))
    }

    private static func scopeSelectors(_ selectors: String, to scope: String) -> String {
        splitSelector(selectors[...], at: { $0 == "," }).map { selector in
            scopedSelector(String(selector), scope: scope)
        }.joined(separator: ",")
    }

    // Only split at the top level. Attribute values and functional pseudo-classes can
    // contain commas, whitespace and combinators of their own.
    private static func splitSelector(_ text: Substring, at separator: (Character) -> Bool) -> [Substring] {
        var parts: [Substring] = []
        var start = text.startIndex
        var depth = 0
        var quote: Character?
        var escaped = false
        for index in text.indices {
            let character = text[index]
            if escaped || character == "\\" {
                escaped = !escaped
            } else if let active = quote {
                if character == active { quote = nil }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character == "[" || character == "(" {
                depth += 1
            } else if character == "]" || character == ")" {
                depth = max(0, depth - 1)
            } else if depth == 0 && separator(character) {
                parts.append(text[start..<index])
                start = text.index(after: index)
            }
        }
        parts.append(text[start...])
        return parts
    }

    private static func scopedSelector(_ selector: String, scope: String) -> String {
        let characters = Array(selector)
        var start = 0
        while start < characters.count && characters[start].isWhitespace { start += 1 }
        let leading = String(characters[..<start])
        var cursor = start
        var roots = ""
        var hasCondition = false
        var connector = ""

        while let root = rootName(in: characters, at: cursor) {
            let compoundStart = cursor
            cursor += root.count
            let rootEnd = cursor
            var squareDepth = 0
            var roundDepth = 0
            var quote: Character?
            var escaped = false
            while cursor < characters.count {
                let character = characters[cursor]
                if escaped {
                    escaped = false
                    cursor += 1
                    continue
                }
                if character == "\\" {
                    escaped = true
                    cursor += 1
                    continue
                }
                if let activeQuote = quote {
                    if character == activeQuote { quote = nil }
                    cursor += 1
                    continue
                }
                if character == "'" || character == "\"" {
                    quote = character
                } else if character == "[" {
                    squareDepth += 1
                } else if character == "]" {
                    squareDepth = max(0, squareDepth - 1)
                } else if character == "(" {
                    roundDepth += 1
                } else if character == ")" {
                    roundDepth = max(0, roundDepth - 1)
                } else if squareDepth == 0 && roundDepth == 0
                    && (character.isWhitespace || ">+~".contains(character)) {
                    break
                }
                cursor += 1
            }

            let compound = String(characters[compoundStart..<cursor])
            hasCondition = hasCondition || cursor > rootEnd || root == ":root"
            roots += compound

            let separatorStart = cursor
            while cursor < characters.count && characters[cursor].isWhitespace { cursor += 1 }
            if cursor < characters.count && ">+~".contains(characters[cursor]) {
                cursor += 1
                while cursor < characters.count && characters[cursor].isWhitespace { cursor += 1 }
            }
            let nextConnector = String(characters[separatorStart..<cursor])
            guard rootName(in: characters, at: cursor) != nil else {
                connector = nextConnector
                break
            }
            roots += nextConnector
        }

        guard !roots.isEmpty else {
            return leading + ".\(scope) " + String(characters[start...])
        }
        let remainder = cursor < characters.count ? String(characters[cursor...]) : ""
        let prefix = hasCondition ? roots : ""
        guard !remainder.isEmpty else {
            let relation = hasCondition ? " " : ""
            return leading + prefix + relation + ".\(scope)"
        }
        if hasCondition {
            // Root state belongs to the serving document. Keep it as an ancestor condition,
            // then preserve the original relationship inside the scoped entry.
            return leading + prefix + " " + ".\(scope)" + connector + remainder
        }
        return leading + ".\(scope)" + connector + remainder
    }

    private static func rootName(in selector: [Character], at index: Int) -> String? {
        guard index < selector.count else { return nil }
        let candidates = [":root", "html", "body"]
        for root in candidates {
            let characters = Array(root)
            guard index + characters.count <= selector.count,
                Array(selector[index..<(index + characters.count)]) == characters
            else { continue }
            let end = index + characters.count
            if end == selector.count { return root }
            let next = selector[end]
            if next.isWhitespace || ">+~.#[:".contains(next) { return root }
        }
        return nil
    }

    static func stripComments(_ css: String) -> String {
        guard css.contains("/*") else { return css }
        var out = ""
        var rest = Substring(css)
        while let start = rest.range(of: "/*") {
            out += rest[rest.startIndex..<start.lowerBound]
            let after = rest[start.upperBound...]
            if let end = after.range(of: "*/") {
                rest = after[end.upperBound...]
            } else {
                rest = ""
            }
        }
        out += rest
        return out
    }

    private static func isIdentStart(_ c: Unicode.Scalar) -> Bool {
        (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c == "_"
    }

    private static func isIdentChar(_ c: Unicode.Scalar) -> Bool {
        isIdentStart(c) || (c >= "0" && c <= "9") || c == "-"
    }

    /// Lower-cases element names in a selector list, leaving classes, ids, attribute
    /// selectors and pseudo-classes alone.
    public static func lowercaseTypeSelectors(_ selector: String) -> String {
        let s = Array(selector.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        var bracket = 0
        var quote: Unicode.Scalar?
        let separators = Set(" \t\n\r\u{0C},>+~(".unicodeScalars)
        while i < s.count {
            let c = s[i]
            if let q = quote {
                out.append(c)
                if c == q { quote = nil }
                i += 1
                continue
            }
            if c == "\"" || c == "'" { quote = c; out.append(c); i += 1; continue }
            if c == "[" { bracket += 1 } else if c == "]" { bracket = max(0, bracket - 1) }
            if bracket == 0 && isIdentStart(c) {
                let prev: Unicode.Scalar? = i > 0 ? s[i - 1] : nil
                let isType = prev == nil || separators.contains(prev!)
                var j = i
                while j < s.count && isIdentChar(s[j]) { j += 1 }
                let word = String(String.UnicodeScalarView(s[i..<j]))
                out.append(contentsOf: (isType ? word.lowercased() : word).unicodeScalars)
                i = j
                continue
            }
            out.append(c)
            i += 1
        }
        return String(out)
    }

    private static let urlRegex = try! NSRegularExpression(pattern: "url\\(\\s*(['\"]?)(.*?)\\1\\s*\\)", options: [.caseInsensitive])

    /// Rewrites every `url(...)` to a bundle-relative path.
    public static func rewriteURLs(in css: String) -> String {
        guard css.range(of: "url(", options: .caseInsensitive) != nil else { return css }
        let ns = css as NSString
        var out = ""
        var last = 0
        for m in urlRegex.matches(in: css, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let quote = ns.substring(with: m.range(at: 1))
            let path = ResourcePath.normalize(ns.substring(with: m.range(at: 2)))
            out += "url(" + quote + path + quote + ")"
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}
