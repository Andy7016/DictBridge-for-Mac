import XCTest
import Compression
@testable import DictBridgeCore
@testable import MDictKit

final class HTMLTransformerTests: XCTestCase {

    private let bundleID = "org.dictbridge.dict.test"

    private func transformer(headwords: [String] = ["apple", "banana", "cherry"],
                             redirects: [(String, String)] = [("Bananas", "banana")],
                             headwordMode: HeadwordMode = .never,
                             markControls: Bool = true) -> HTMLTransformer {
        let resolver = LinkResolver(headwords: headwords, redirects: redirects.map { (alias: $0.0, target: $0.1) })
        return HTMLTransformer(resolver: resolver,
                               context: .init(bundleIdentifier: bundleID, headwordMode: headwordMode, markControls: markControls))
    }

    private func xhtml(_ html: String, headword: String = "apple", _ t: HTMLTransformer? = nil) -> String {
        (t ?? transformer()).transform(html: html, headword: headword).xhtml
    }

    /// The output must be well-formed XML inside the DDK's namespaces.
    private func assertWellFormed(_ fragment: String, file: StaticString = #filePath, line: UInt = #line) {
        let doc = "<d:entry xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:d=\"http://www.apple.com/DTDs/DictionaryService-1.0.rng\" id=\"x\">"
            + fragment + "</d:entry>"
        let parser = XMLParser(data: Data(doc.utf8))
        XCTAssertTrue(parser.parse(), "not well-formed: \(parser.parserError?.localizedDescription ?? "?")\n\(fragment)",
                      file: file, line: line)
    }

    func testWrapsInEntryDiv() {
        let out = xhtml("<b>hi</b>")
        let scope = CSSProcessor.scopeName(bundleIdentifier: bundleID)
        XCTAssertNotEqual(scope, CSSProcessor.scopeName(bundleIdentifier: bundleID + ".other"))
        XCTAssertTrue(out.hasPrefix("<div class=\"dictbridge-entry \(scope)\">"), out)
        XCTAssertTrue(out.hasSuffix("</div>"), out)
        assertWellFormed(out)
    }

    func testWhitespaceBetweenInlineElementsBecomesNBSP() {
        let out = xhtml("<span>one</span> <span>two</span>")
        XCTAssertTrue(out.contains("<span>one</span>\u{00A0}<span>two</span>"), out)
    }

    func testWhitespaceBetweenBlocksIsDropped() {
        let out = xhtml("<div>one</div>\n  <div>two</div>")
        XCTAssertTrue(out.contains("<div>one</div><div>two</div>"), out)
    }

    func testCustomTagsAreKeptAndLowercased() {
        let out = xhtml("<EN>a round fruit</EN><TRAN>苹果</TRAN><exat></exat>")
        XCTAssertTrue(out.contains("<en>a round fruit</en>"), out)
        XCTAssertTrue(out.contains("<tran>苹果</tran>"), out)
        XCTAssertTrue(out.contains("<exat></exat>"), "empty elements must not self-close: \(out)")
        assertWellFormed(out)
    }

    func testVoidElementsSelfClose() {
        let out = xhtml("line<br>next <img src=\"a.png\"> end")
        XCTAssertTrue(out.contains("<br/>"), out)
        XCTAssertTrue(out.contains("<img src=\"a.png\"/>"), out)
        assertWellFormed(out)
    }

    func testEntities() {
        let out = xhtml("<p>a&nbsp;b &amp; c &lt;d&gt; &copy;</p>")
        XCTAssertTrue(out.contains("a\u{00A0}b &amp; c &lt;d&gt; ©"), out)
        assertWellFormed(out)
    }

    func testSoundLink() {
        let r = transformer().transform(html: "<a href=\"sound://snd/apple.mp3\"><img src=\"img/spk.png\"></a>", headword: "apple")
        XCTAssertEqual(r.audioLinks, 1)
        XCTAssertTrue(r.xhtml.contains("href=\"javascript:void(0)\""), r.xhtml)
        XCTAssertTrue(r.xhtml.contains("new Audio('snd/apple.mp3').play();return false;"), r.xhtml)
        XCTAssertTrue(r.xhtml.contains("dictbridge-sound"), r.xhtml)
        assertWellFormed(r.xhtml)
    }

    func testSoundLinkWithBackslashes() {
        let out = xhtml("<a href=\"sound://\\snd\\b.mp3\">x</a>")
        XCTAssertTrue(out.contains("new Audio('snd/b.mp3')"), out)
    }

    func testEntryLinkResolvesThroughRedirect() {
        let r = transformer().transform(html: "<a href=\"entry://Bananas#sense1\">bananas</a>", headword: "apple")
        XCTAssertTrue(r.xhtml.contains("href=\"x-dictionary:r:e1:\(bundleID)\""), r.xhtml)
        XCTAssertEqual(r.crossLinks, 1)
    }

    func testEntryLinkPercentEncoded() {
        let t = transformer(headwords: ["cooking apple"], redirects: [])
        let out = t.transform(html: "<a href=\"entry://cooking%20apple\">x</a>", headword: "x").xhtml
        XCTAssertTrue(out.contains("x-dictionary:r:e0:"), out)
    }

    func testBwordAndUnresolvedLinks() {
        let r = transformer().transform(html: "<a href=\"bword://cherry\">c</a><a href=\"entry://zzz\">z</a>", headword: "apple")
        XCTAssertTrue(r.xhtml.contains("x-dictionary:r:e2:"), r.xhtml)
        XCTAssertTrue(r.xhtml.contains("href=\"x-dictionary:d:zzz\""), r.xhtml)
        XCTAssertEqual(r.unresolvedLinks, 1)
    }

    func testFragmentLinksScroll() {
        let out = xhtml("<a href=\"entry://#s2\">go</a> <a href=\"#s3\">go</a><a name=\"s2\"></a>")
        XCTAssertTrue(out.contains("getElementById('s2')"), out)
        XCTAssertTrue(out.contains("getElementById('s3')"), out)
        XCTAssertTrue(out.contains("<span id=\"s2\"></span>"), out)
        assertWellFormed(out)
    }

    func testClickableSpanGetsInnerLink() {
        let out = xhtml("<span class=\"btn\" onclick=\"x.toggle(this)\">Examples</span><div class=\"pop\">hidden</div>")
        XCTAssertTrue(out.contains("<span class=\"btn dictbridge-control\" onclick=\"x.toggle(this)\"><a class=\"dictbridge-click\" href=\"javascript:void(0)\">Examples</a></span>"), out)
        assertWellFormed(out)
    }

    func testClickableElementWithLinkInsideIsNotWrapped() {
        let out = xhtml("<div onclick=\"f()\"><a href=\"http://example.com\">x</a></div>")
        XCTAssertFalse(out.contains("dictbridge-click"), out)
    }

    func testImageHandlersAreKept() {
        let out = xhtml("<img src=\"/img/a.jpg\" onclick=\"this.style.maxHeight='none'\">")
        XCTAssertTrue(out.contains("<img src=\"img/a.jpg\" onclick=\"this.style.maxHeight='none'\"/>"), out)
    }

    func testResourcePaths() {
        let out = xhtml("<img src=\"\\img\\a.png\"><img src=\"/img/b.png\"><img src=\"file://c.png\"><img src=\"data:image/png;base64,AA==\">")
        XCTAssertTrue(out.contains("src=\"img/a.png\""), out)
        XCTAssertTrue(out.contains("src=\"img/b.png\""), out)
        XCTAssertTrue(out.contains("src=\"c.png\""), out)
        XCTAssertTrue(out.contains("src=\"data:image/png;base64,AA==\""), out)
    }

    func testStylesheetsScriptsAndStylesAreCollected() {
        let html = "<link rel=\"stylesheet\" href=\"/sample.css\"><script src=\"sample.js\"></script><style>.a{color:red}</style><p>x</p>"
        let r = transformer().transform(html: html, headword: "apple")
        XCTAssertEqual(r.stylesheetRefs, ["sample.css"])
        XCTAssertEqual(r.scriptRefs, ["sample.js"])
        XCTAssertEqual(r.inlineStyles, [".a{color:red}"])
        XCTAssertFalse(r.xhtml.contains("<link"), r.xhtml)
        XCTAssertFalse(r.xhtml.contains("<style"), r.xhtml)
        XCTAssertTrue(r.xhtml.contains("<script type=\"text/javascript\" src=\"sample.js\"></script>"), r.xhtml)
    }

    func testScriptFilesAreReferencedNotCopied() {
        let html = "<html><head><script src=\"/js/jquery.js\"></script><script src=\"\\conf.ini\"></script></head>"
            + "<body><p>x</p><script src=\"main.js\"></script></body></html>"
        let r = transformer().transform(html: html, headword: "apple")
        XCTAssertEqual(r.scriptRefs, ["js/jquery.js", "conf.ini", "main.js"])
        let jquery = r.xhtml.range(of: "src=\"js/jquery.js\"")
        let conf = r.xhtml.range(of: "src=\"conf.ini\"")
        let main = r.xhtml.range(of: "src=\"main.js\"")
        XCTAssertNotNil(jquery, r.xhtml)
        XCTAssertNotNil(conf, r.xhtml)
        XCTAssertNotNil(main, r.xhtml)
        if let jquery, let conf, let main {
            XCTAssertTrue(jquery.lowerBound < conf.lowerBound && conf.lowerBound < main.lowerBound, "order: \(r.xhtml)")
        }
        XCTAssertFalse(r.xhtml.contains("CDATA"), "nothing is inlined: \(r.xhtml)")
        assertWellFormed(r.xhtml)
    }

    func testClickOnlyControlsAreMarked() {
        func marked(_ html: String, headword: String = "apple", _ t: HTMLTransformer? = nil) -> Bool {
            xhtml(html, headword: headword, t).contains("dictbridge-control")
        }
        XCTAssertTrue(marked("<span class=\"popup-button\" onclick=\"x.show(this)\">Collocations</span>"))
        XCTAssertTrue(marked("<a href=\"sound://a.mp3\"><img src=\"spk.png\"></a>"))
        XCTAssertTrue(marked("<a href=\"#phrases\">Phrases</a>"))
        // Content that expands, phonetics, the headword, pictures and real links stay visible.
        XCTAssertFalse(marked("<span onclick=\"x.toggle(this)\">► earn £30,000 a year in this job</span>"))
        XCTAssertFalse(marked("<a href=\"sound://a.mp3\">ˈæpl</a>"))
        XCTAssertFalse(marked("<a href=\"sound://a.mp3\">/ˈæp.əl/</a>"))
        XCTAssertFalse(marked("<span onclick=\"play()\">Apple</span>"))
        XCTAssertFalse(marked("<img src=\"a.jpg\" onclick=\"zoom(this)\">"))
        XCTAssertFalse(marked("<a href=\"entry://banana\">banana</a>"))
        XCTAssertFalse(marked("<span onclick=\"x()\">Menu</span>", headword: "apple", transformer(markControls: false)))
    }

    func testInlineScriptKeptAsCDATA() {
        let out = xhtml("<script>if (a < b) { c = '&'; }</script><b>x</b>")
        XCTAssertTrue(out.contains("/*<![CDATA[*/\nif (a < b) { c = '&'; }\n/*]]>*/"), out)
        assertWellFormed(out)
    }

    func testHeadwordAuto() {
        let t = transformer(headwordMode: .auto)
        XCTAssertTrue(t.transform(html: "<p>only a definition</p>", headword: "zebra").xhtml.contains("dictbridge-headword"))
        XCTAssertFalse(t.transform(html: "<p><b>zebra</b> an animal</p>", headword: "zebra").xhtml.contains("dictbridge-headword"))
    }

    func testControlCharactersAndBadAttributesAreDropped() {
        let out = xhtml("<p data-x=\"1\" foo:bar=\"2\" class=\"a\">ok\u{0001}</p>")
        XCTAssertFalse(out.contains("foo:bar"), out)
        XCTAssertFalse(out.contains("\u{0001}"), out)
        assertWellFormed(out)
    }

    func testBrokenHTMLStillWellFormed() {
        let samples = [
            "<p>unclosed <b>bold <i>italic</p> tail",
            "</span>stray close<div>",
            "<table><tr><td>a<td>b</table>",
            "<a href=\"entry://x\"><a href=\"entry://y\">nested</a></a>",
            "<span onclick=\"f('<x>')\">quote \" test</span>",
            "<o:p>office</o:p><svg:rect/>",
            "plain text & more < less",
        ]
        for s in samples { assertWellFormed(xhtml(s)) }
    }
}

final class CSSProcessorTests: XCTestCase {
    func testRootConditionsStayAboveTheEntryScope() {
        let rules = [
            ("body.night .x", "body.night .entry .x"),
            ("html.dark .y", "html.dark .entry .y"),
            ("body#reader .x", "body#reader .entry .x"),
            ("BODY[data-theme='dark > blue, red'] .x", "body[data-theme='dark > blue, red'] .entry .x"),
            ("html.dark body.night .x", "html.dark body.night .entry .x"),
            ("html > body.night > .x", "html > body.night .entry > .x"),
            (":root:not(.a, .b) body .x", ":root:not(.a, .b) body .entry .x"),
            ("body.night", "body.night .entry"),
            ("body > .word", ".entry > .word"),
            ("html body .word", ".entry .word"),
            ("bodytext .x", ".entry bodytext .x"),
        ]
        for (selector, expected) in rules {
            XCTAssertEqual(CSSProcessor.process(selector + "{color:red}", scope: "entry"),
                           expected + "{color:red}", selector)
        }
    }

    func testCompoundRootsInListsAndMediaRules() {
        let css = "@media screen {body.night .x, html[lang='en'] .y, .word:is(i,b){color:red}}"
        let expected = "@media screen {body.night .entry .x, html[lang='en'] .entry .y, .entry .word:is(i,b){color:red}}"
        XCTAssertEqual(CSSProcessor.process(css, scope: "entry"), expected)
        XCTAssertEqual(CSSProcessor.process(css), css)
    }

    func testScopedSelectors() {
        let css = "body, .word:is(b,i), table td {color:red} @media screen { html .note {margin:0} }"
        let output = CSSProcessor.process(css, scope: "dbs-test")
        XCTAssertEqual(output, ".dbs-test, .dbs-test .word:is(b,i), .dbs-test table td {color:red} @media screen { .dbs-test .note {margin:0} }")
        XCTAssertEqual(CSSProcessor.process("bodytext{padding:0}", scope: "entry"), ".entry bodytext{padding:0}")
    }

    func testTypeSelectorsAreLowercased() {
        XCTAssertEqual(CSSProcessor.process("EXAMPLE{margin-left:5px;font-style:normal;}"), "example{margin-left:5px;font-style:normal;}")
        XCTAssertEqual(CSSProcessor.lowercaseTypeSelectors(".Foo EN > TRAN, div.X:hover, #Id"), ".Foo en > tran, div.X:hover, #Id")
        XCTAssertEqual(CSSProcessor.lowercaseTypeSelectors("img[src*=\"Spkr_\"]"), "img[src*=\"Spkr_\"]")
        XCTAssertEqual(CSSProcessor.lowercaseTypeSelectors("SPAN:not(EN)"), "span:not(en)")
    }

    func testDeclarationsAndMediaBlocks() {
        let css = "@media screen { EN { color: RED } }\n.A{background:URL(/img/x.png)}"
        let out = CSSProcessor.process(css)
        XCTAssertTrue(out.contains("@media screen { en { color: RED } }"), out)
        XCTAssertTrue(out.contains(".A{background:url(img/x.png)}"), out)
    }

    func testUnclosedBlocksAreClosed() {
        XCTAssertEqual(CSSProcessor.process(".a{color:red} .b{margin:0"), ".a{color:red} .b{margin:0;}")
        XCTAssertEqual(CSSProcessor.process("@media print{.a{color:red}"), "@media print{.a{color:red}}")
        XCTAssertEqual(CSSProcessor.process(".a{color:red}"), ".a{color:red}")
    }

    func testFontFaceUrlsAndImportsAndComments() {
        let css = "/* c */@charset \"utf-8\";@import url(other.css);@font-face{font-family:X;src:url('/fonts/a.ttf')}"
        let out = CSSProcessor.process(css)
        XCTAssertFalse(out.contains("@import"), out)
        XCTAssertFalse(out.contains("@charset"), out)
        XCTAssertFalse(out.contains("/* c */"), out)
        XCTAssertTrue(out.contains("src:url('fonts/a.ttf')"), out)
    }
}

final class EntryBrowserTests: XCTestCase {
    func testPreviewScoringPrefersCompleteEntriesAcrossLanguages() {
        let entries = [
            "<d:entry d:title=\"maison\"><div class=\"word\">maison</div><div>Une habitation où vivent des personnes. La maison est grande.</div><div class=\"example\">J'habite dans une maison.</div></d:entry>",
            "<d:entry d:title=\"发展\"><div class=\"headword\">发展</div><p>事物由小到大、由简单到复杂、由低级到高级的变化。</p><p>促进经济发展。</p></d:entry>",
            "<d:entry d:title=\"勉強\"><div class=\"headword\">勉強</div><p>学問や技術を学び、身につけること。知識を得るために努力すること。</p></d:entry>",
        ]
        for entry in entries {
            XCTAssertGreaterThan(PreviewScore.rate(entry), 0, entry)
        }
        XCTAssertGreaterThan(
            PreviewScore.rate(entries[0]),
            PreviewScore.rate("<d:entry d:title=\"alias\"><div>See also.</div></d:entry>"))
        XCTAssertEqual(
            PreviewScore.rate("<d:entry d:title=\"alias\"><div></div></d:entry>"), -1)
        XCTAssertEqual(
            PreviewScore.rate("<d:entry id=\"front_back_matter\" d:title=\"Front/Back Matter\"><div>Long copyright text that should not be treated as a regular word entry.</div></d:entry>"),
            Int.min)
    }

    func testPreviewUsesTheOuterWrapperForLegacyAndScopedImports() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let body = resources.appendingPathComponent("Body.data")

        for wrapper in ["dictbridge-entry", "dictbridge-entry dbs-test", "dbs-test"] {
            let html = """
            <div class="\(wrapper)"><h1>42</h1><div class="">A number.</div><div class="dbs-test">Note</div></div>
            """
            let block = "<d:entry d:title=\"42\">\(html)</d:entry>"
            try makeBodyData([block]).write(to: body)
            let first = try EntryBrowser(bundle, scope: "dbs-test", start: .first)
            XCTAssertEqual(first.hasScope, wrapper.contains("dbs-test"), wrapper)
            let preview = try EntryBrowser(
                bundle, scope: first.hasScope ? "dbs-test" : "", start: .sample(nil))
            XCTAssertTrue(preview.html.hasPrefix("<div class=\"\(wrapper)\""), wrapper)
            XCTAssertTrue(preview.html.contains("<h1>42</h1>"), wrapper)
        }
    }

    func testEntryBrowserSamplesAndRestoresARealDictionaryPosition() throws {
        let richEntries = [
            entry("maison", "A building where people live. The old house has a garden.", "She returned to her home after work."),
            entry("beautiful", "Pleasing the senses or mind aesthetically.", "A beautiful view across the valley."),
            entry("experience", "Practical contact with and observation of facts or events.", "She gained experience through years of study."),
        ]
        let frontMatter = "<d:entry id=\"front_back_matter\" d:title=\"Front/Back Matter\"><div>Copyright information.</div></d:entry>"
        let blocks = [
            frontMatter + entry("a", "A short alias."),
            richEntries.joined(),
        ]
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".dictionary", isDirectory: true)
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        try makeBodyData(blocks).write(to: resources.appendingPathComponent("Body.data"))

        var browser = try EntryBrowser(bundle, scope: "entry", start: .sample(nil))
        let selectedTitle = title(in: browser.html)
        XCTAssertTrue(["maison", "beautiful", "experience"].contains(selectedTitle))
        let selectedHTML = browser.html
        let saved = browser.position
        try browser.move(forward: true)
        XCTAssertNotEqual(browser.position, saved)

        let reopened = try EntryBrowser(bundle, scope: "entry", start: .sample(saved))
        XCTAssertEqual(reopened.position, saved)
        XCTAssertEqual(reopened.html, selectedHTML)

        let exact = try EntryBrowser(bundle, scope: "entry", start: .system("maison"))
        XCTAssertTrue(exact.html.contains("A building where people live"))
    }

    private func entry(_ title: String, _ definition: String, _ example: String? = nil) -> String {
        "<d:entry d:title=\"\(title)\"><div class=\"dictbridge-entry entry\"><h1>\(title)</h1><div class=\"definition\">\(definition)</div>\(example.map { "<div class=\"example\">\($0)</div>" } ?? "")</div></d:entry>"
    }

    private func makeBodyData(_ blocks: [String]) throws -> Data {
        var output = Data(repeating: 0, count: 96)
        for text in blocks {
            let raw = Data(text.utf8)
            var compressed = Data(repeating: 0, count: raw.count + 256)
            let capacity = compressed.count
            let count = raw.withUnsafeBytes { source in
                compressed.withUnsafeMutableBytes { destination in
                    compression_encode_buffer(
                        destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                        source.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil,
                        COMPRESSION_ZLIB)
                }
            }
            guard count > 0 else { throw CocoaError(.fileWriteUnknown) }
            compressed.count = count
            var zlib = Data([0x78, 0x9c])
            zlib.append(compressed)
            var adlerA: UInt32 = 1
            var adlerB: UInt32 = 0
            for byte in raw {
                adlerA = (adlerA + UInt32(byte)) % 65_521
                adlerB = (adlerB + adlerA) % 65_521
            }
            zlib.appendBE((adlerB << 16) | adlerA)
            output.appendLE(UInt32(zlib.count + 8))
            output.appendLE(UInt32(zlib.count))
            output.appendLE(UInt32(raw.count))
            output.append(zlib)
        }
        return output
    }

    private func title(in html: String) -> String {
        guard let marker = html.range(of: "data-dictbridge-title=\""),
            let end = html[marker.upperBound...].firstIndex(of: "\"")
        else { return "" }
        return String(html[marker.upperBound..<end])
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt32) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }

    mutating func appendBE(_ value: UInt32) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }
}

final class LinkResolverTests: XCTestCase {
    func testResolution() {
        let r = LinkResolver(headwords: ["apple", "eleven-plus", "Twelve Step", "apple"],
                             redirects: [("11-plus", "eleven-plus"), ("12 step", "Twelve Step"), ("loop", "loop2"), ("loop2", "loop")])
        XCTAssertEqual(r.resolve("APPLE"), [0, 3])
        XCTAssertEqual(r.resolve("11-plus"), [1])
        XCTAssertEqual(r.resolve("11 plus"), [1], "loose match ignores punctuation")
        XCTAssertEqual(r.resolve("twelve  step"), [2])
        XCTAssertNil(r.resolve("loop"), "cycles terminate")
        XCTAssertNil(r.resolve("nothing"))
        let (aliases, unresolved) = r.aliasesByEntry()
        XCTAssertEqual(aliases[1], ["11-plus"])
        XCTAssertEqual(aliases[2], ["12 step"])
        XCTAssertEqual(unresolved, 2)
    }
}

final class SlugTests: XCTestCase {
    func testSlugs() {
        XCTAssertEqual(Slug.make("LDOCE6++ En-Cn V2-19"), "LDOCE6-En-Cn-V2-19")
        XCTAssertEqual(Slug.make("朗文"), "")
        XCTAssertEqual(Slug.bundleName(for: "LDOCE6++ En-Cn V2-19"), "LDOCE6-En-Cn-V2-19")
        XCTAssertEqual(Slug.bundleName(for: "朗文"), "lang-wen")
        let c21 = Slug.bundleName(for: "21世纪英汉汉英双向词典")
        XCTAssertTrue(c21.hasPrefix("21") && c21.hasSuffix("ci-dian"), c21)
        XCTAssertTrue(Slug.bundleName(for: "ab").hasPrefix("ab-"))
        XCTAssertTrue(Slug.bundleName(for: "!!").hasPrefix("Dictionary-"))
    }
}

final class SearchKeysTests: XCTestCase {
    func testSyllableMarks() {
        XCTAssertEqual(SearchKeys.withoutSyllableMarks("ap.ple"), "apple")
        XCTAssertEqual(SearchKeys.withoutSyllableMarks("beau·ti·ful"), "beautiful")
        XCTAssertEqual(SearchKeys.withoutSyllableMarks("dic‧tion‧ar‧y"), "dictionary")
        XCTAssertEqual(SearchKeys.withoutSyllableMarks("ˈapple"), "apple")
        XCTAssertNil(SearchKeys.withoutSyllableMarks("St. Louis"))
        XCTAssertNil(SearchKeys.withoutSyllableMarks("apple"))
        XCTAssertTrue(SearchKeys.isSyllabified("ap.ple"))
        XCTAssertFalse(SearchKeys.isSyllabified("St. Louis"))
        XCTAssertFalse(SearchKeys.isSyllabified("e.g."))
        XCTAssertEqual(SearchKeys.displayTitle(for: "dic.tio.nar.y"), "dictionary")
        XCTAssertEqual(SearchKeys.displayTitle(for: "e.g."), "e.g.")
        XCTAssertEqual(SearchKeys.variants(of: "ap.ple", chinese: false), ["apple"])
    }

    func testChineseVariants() {
        XCTAssertTrue(ChineseScript.isAvailable, "ICU Simplified/Traditional transforms are missing")
        XCTAssertTrue(ChineseScript.variants(of: "蘋果").contains("苹果"))
        XCTAssertTrue(ChineseScript.variants(of: "苹果").contains("蘋果"))
        XCTAssertEqual(ChineseScript.variants(of: "apple"), [])
        XCTAssertTrue(SearchKeys.variants(of: "詞典").contains("词典"))
    }
}

final class StylesheetChoiceTests: XCTestCase {
    func testOnlyReferencedSheetsAndBaseNameAreUsed() {
        let names = ["LM5style.css", "LM5style_switch.css", "css/extra.css", "Dict.css"]
        let chosen = Converter.chooseStylesheets(names, referenced: ["/LM5style.css", "http://x.org/a.css"],
                                                 baseName: "dict", folderNames: ["LM5style.css", "LM5style_switch.css"])
        XCTAssertEqual(chosen, ["LM5style.css", "Dict.css"])
    }

    func testReferenceMatchesByFileName() {
        let chosen = Converter.chooseStylesheets(["css/oalecd8e.css"], referenced: ["oalecd8e.css"],
                                                 baseName: "oald8", folderNames: [])
        XCTAssertEqual(chosen, ["css/oalecd8e.css"])
    }

    func testUnreferencedSheetsInsideTheMddAreLeftOut() {
        // OALD7: two alternative sheets in the .mdd, entries use inline formatting only.
        let chosen = Converter.chooseStylesheets(["oa_genie_style.css", "oa_genie_style_large.css"], referenced: [],
                                                 baseName: "OALD7", folderNames: [])
        XCTAssertEqual(chosen, [])
    }

    func testFolderSheetsAreTheFallback() {
        // Entries link to a sheet that does not exist; the one next to the .mdx is used instead.
        let chosen = Converter.chooseStylesheets(["custom.css", "inner/old.css"], referenced: ["coca.css"],
                                                 baseName: "COCA", folderNames: ["custom.css"])
        XCTAssertEqual(chosen, ["custom.css"])
    }
}

final class ResourceMergeTests: XCTestCase {
    func testMergesFoldersAndReplacesFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("dictbridge-merge-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src"), dst = root.appendingPathComponent("dst")
        func write(_ url: URL, _ path: String, _ text: String) throws {
            let file = url.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        try write(dst, "Body.data", "body")
        try write(dst, "img/old.png", "old")
        try write(dst, "a.css", "stale")
        for i in 0..<500 { try write(src, "\(i).mp3", "\(i)") }
        try write(src, "img/new.png", "new")
        try write(src, "a.css", "fresh")

        try DDKToolkit.merge(src, into: dst)

        func read(_ path: String) -> String? {
            (try? Data(contentsOf: dst.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
        }
        XCTAssertEqual(read("Body.data"), "body")
        XCTAssertEqual(read("img/old.png"), "old")
        XCTAssertEqual(read("img/new.png"), "new")
        XCTAssertEqual(read("a.css"), "fresh")
        XCTAssertEqual(read("499.mp3"), "499")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: src.path), [])
    }
}

final class WorkDirectoryTests: XCTestCase {
    func testLeftoversAreRemovedAndFoldersInUseKept() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("dictbridge-work-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func folder(_ name: String, lockFile: Bool, age: TimeInterval) throws -> URL {
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            if lockFile { fm.createFile(atPath: url.appendingPathComponent(WorkDirectory.lockName).path, contents: nil) }
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url
        }
        // The lock is held through another descriptor of this process, as when the app cleans
        // up at launch while a conversion runs.
        let inUse = try WorkDirectory(in: root)
        let abandoned = try folder("build-abandoned", lockFile: true, age: 0)
        let kept = try folder("build-kept", lockFile: false, age: 3600)
        let old = try folder("build-old", lockFile: false, age: 8 * 24 * 3600)
        let other = try folder("other", lockFile: false, age: 30 * 24 * 3600)

        XCTAssertEqual(WorkDirectory.removeLeftovers(in: root), 2)
        XCTAssertTrue(fm.fileExists(atPath: inUse.url.path))
        XCTAssertFalse(fm.fileExists(atPath: abandoned.path))
        XCTAssertTrue(fm.fileExists(atPath: kept.path))
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertTrue(fm.fileExists(atPath: other.path))

        // --keep-work: the folder stays, without its lock file, and is not a leftover yet.
        inUse.finish(keep: true)
        XCTAssertFalse(fm.fileExists(atPath: inUse.url.appendingPathComponent(WorkDirectory.lockName).path))
        XCTAssertEqual(WorkDirectory.removeLeftovers(in: root), 0)
        XCTAssertTrue(fm.fileExists(atPath: inUse.url.path))

        let finished = try WorkDirectory(in: root)
        finished.finish(keep: false)
        XCTAssertFalse(fm.fileExists(atPath: finished.url.path))
    }
}

final class DiskEstimateTests: XCTestCase {
    func testExtractedSizeCountsRecordsInWholeBlocks() {
        let keys = [
            MDictKey(text: "\\a.css", offset: 0),             // 100 bytes: 1 block
            MDictKey(text: "\\img\\b.png", offset: 100),      // 5,000 bytes: 2 blocks
            MDictKey(text: "\\img\\c.png", offset: 5_100),    // shares its record with the next key
            MDictKey(text: "\\img\\c2.png", offset: 5_100),   // 10,000 bytes: 3 blocks
            MDictKey(text: "\\snd\\d.mp3", offset: 15_100),   // 20,000 bytes: 5 blocks
            MDictKey(text: "\\snd\\e.mp3", offset: 35_100),   // last record: length unknown
        ]
        XCTAssertEqual(Converter.extractedSize(of: keys, includeAudio: true), 11 * 4096)
        XCTAssertEqual(Converter.extractedSize(of: keys, includeAudio: false), 6 * 4096)
        XCTAssertEqual(Converter.extractedSize(of: [], includeAudio: true), 0)
    }
}

final class DDKBuildStepTests: XCTestCase {
    func testBuildStepsAreNamedWithoutTheirDash() {
        for (marker, _) in DDKToolkit.buildMilestones {
            XCTAssertTrue(marker.hasPrefix("- "), marker)
        }
    }
}
