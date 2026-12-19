import Foundation
import MDictKit

/// Reads compiled Apple Dictionary entries for the style editor without loading them all.
package struct EntryBrowser: Sendable {
    package enum Start {
        case first
        case sample(Position?)
        case system(String)
    }

    package struct Position: Codable, Equatable, Sendable {
        package let blockIndex: Int
        package let entryIndex: Int
        package let fingerprint: String
    }

    private let url: URL
    private let scope: String
    private var offsets: [UInt64]
    private var blockIndex = 0
    private var entries: [String] = []
    private var entryIndex = 0

    package var html: String { entries[entryIndex] }
    // The preview adds title metadata after the class attribute.
    package var hasScope: Bool {
        !scope.isEmpty
            && (html.hasPrefix("<div class=\"dictbridge-entry \(scope)\"")
                || html.hasPrefix("<div class=\"\(scope)\""))
    }
    package var hasPrevious: Bool { entryIndex > 0 || blockIndex > 0 }
    package var hasNext: Bool {
        entryIndex + 1 < entries.count || blockIndex + 1 < offsets.count
    }
    package var position: Position {
        Position(blockIndex: blockIndex, entryIndex: entryIndex, fingerprint: Slug.hash(html))
    }

    package init(_ dictionary: URL, scope: String = "", start: Start) throws {
        url = dictionary.appendingPathComponent("Contents/Resources/Body.data")
        self.scope = scope
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let fileSize = try file.seekToEnd()
        let firstOnly: Bool
        if case .first = start {
            firstOnly = true
        } else {
            firstOnly = false
        }
        offsets = try Self.blockOffsets(file, fileSize: fileSize, limit: firstOnly ? 8 : nil)
        guard !offsets.isEmpty else { throw CocoaError(.fileReadCorruptFile) }

        switch start {
        case .first:
            if !loadFirstEntry(file) {
                offsets = try Self.blockOffsets(file, fileSize: fileSize)
                guard loadFirstEntry(file) else { throw CocoaError(.fileReadCorruptFile) }
            }
        case .sample(let saved):
            if let saved, resume(saved, file) { return }
            try loadRepresentativeEntry(file)
        case .system(let word):
            guard findEntry(word, file) else { throw CocoaError(.fileNoSuchFile) }
        }
    }

    package mutating func move(forward: Bool) throws {
        let destination = entryIndex + (forward ? 1 : -1)
        if entries.indices.contains(destination) {
            entryIndex = destination
            return
        }

        var candidate = blockIndex + (forward ? 1 : -1)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        while offsets.indices.contains(candidate) {
            let parsed = try Self.parse(Self.readBlock(file, offset: offsets[candidate]), scope: scope)
            if !parsed.isEmpty {
                blockIndex = candidate
                entries = parsed
                entryIndex = forward ? 0 : entries.count - 1
                return
            }
            candidate += forward ? 1 : -1
        }
    }

    private mutating func loadFirstEntry(_ file: FileHandle) -> Bool {
        for index in offsets.indices {
            guard let parsed = try? Self.parse(Self.readBlock(file, offset: offsets[index]), scope: scope),
                !parsed.isEmpty
            else { continue }
            blockIndex = index
            entries = parsed
            entryIndex = 0
            return true
        }
        return false
    }

    private mutating func loadRepresentativeEntry(_ file: FileHandle) throws {
        let sampleCount = min(32, offsets.count)
        var bestScore = Int.min

        for sample in 0..<sampleCount {
            try Task.checkCancellation()
            let block = sampleCount == 1
                ? offsets.count / 2
                : sample * (offsets.count - 1) / (sampleCount - 1)
            let parsed = try Self.parse(Self.readBlock(file, offset: offsets[block]), scope: scope)
            guard !parsed.isEmpty else { continue }
            let step = max(1, (parsed.count + 15) / 16)
            for index in Swift.stride(from: 0, to: parsed.count, by: step) {
                let score = PreviewScore.rate(parsed[index])
                // Even a dictionary with only numeric or symbolic headwords is browsable.
                if entries.isEmpty || score > bestScore {
                    bestScore = score
                    blockIndex = block
                    entries = parsed
                    entryIndex = index
                }
            }
        }

        if entries.isEmpty && !loadFirstEntry(file) {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private mutating func resume(_ position: Position, _ file: FileHandle) -> Bool {
        guard offsets.indices.contains(position.blockIndex), position.entryIndex >= 0,
            let parsed = try? Self.parse(
                Self.readBlock(file, offset: offsets[position.blockIndex]), scope: scope),
            parsed.indices.contains(position.entryIndex),
            Slug.hash(parsed[position.entryIndex]) == position.fingerprint
        else { return false }

        blockIndex = position.blockIndex
        entries = parsed
        entryIndex = position.entryIndex
        return true
    }

    private mutating func findEntry(_ word: String, _ file: FileHandle) -> Bool {
        let key = Data("d:title=\"\(word)\"".utf8)
        for (index, offset) in offsets.enumerated() {
            guard let raw = try? Self.readBlock(file, offset: offset),
                let match = raw.range(of: key),
                let end = raw.range(of: Data("</d:entry>".utf8), in: match.upperBound..<raw.endIndex)
            else { continue }
            let body = String(decoding: raw[match.upperBound..<end.lowerBound], as: UTF8.self)
            blockIndex = index
            entries = ["<div" + body + "</div>"]
            entryIndex = 0
            return true
        }
        return false
    }

    private static func blockOffsets(
        _ file: FileHandle, fileSize: UInt64, limit: Int? = nil
    ) throws -> [UInt64] {
        var result: [UInt64] = []
        var offset: UInt64 = 96
        while offset + 4 < fileSize && result.count < (limit ?? Int.max) {
            try Task.checkCancellation()
            try file.seek(toOffset: offset)
            guard let header = try file.read(upToCount: 4), header.count == 4 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            guard length > 8, length < 16_777_216,
                offset + UInt64(length + 4) <= fileSize
            else { break }
            result.append(offset)
            offset += UInt64(length + 4)
        }
        return result
    }

    private static func readBlock(_ file: FileHandle, offset: UInt64) throws -> Data {
        try file.seek(toOffset: offset)
        guard let header = try file.read(upToCount: 4), header.count == 4 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard length > 8, length < 16_777_216,
            let block = try file.read(upToCount: length), block.count == length
        else { throw CocoaError(.fileReadCorruptFile) }
        let size = Int(block.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) })
        guard size > 0, size <= 32_000_000 else { throw CocoaError(.fileReadCorruptFile) }
        return try MDictCodec.inflate(block.subdata(in: 8..<block.count), expectedSize: size)
    }

    private static func parse(_ raw: Data, scope: String) throws -> [String] {
        var wrappers = ["dictbridge-entry"]
        if !scope.isEmpty {
            wrappers += ["dictbridge-entry \(scope)", scope]
        }
        let openings = wrappers.map { Data("<div class=\"\($0)\">".utf8) }
        let end = Data("</d:entry>".utf8)
        let front = Data("id=\"front_back_matter\"".utf8)
        let titlePattern = try! NSRegularExpression(pattern: #"d:title="([^"]+)""#)
        var result: [String] = []
        var cursor = raw.startIndex
        while let stop = raw.range(of: end, in: cursor..<raw.endIndex) {
            let range = cursor..<stop.lowerBound
            cursor = stop.upperBound
            // The first matching wrapper owns the entry, even if a nested div reuses a class.
            guard let body = openings.compactMap({ raw.range(of: $0, in: range)?.lowerBound }).min(),
                raw.range(of: front, in: range.lowerBound..<body) == nil,
                var html = String(data: raw[body..<stop.lowerBound], encoding: .utf8)
            else { continue }
            let entryPrefix = String(decoding: raw[range.lowerBound..<body], as: UTF8.self)
            let prefixSource = entryPrefix as NSString
            let prefixRange = NSRange(location: 0, length: prefixSource.length)
            if let match = titlePattern.firstMatch(in: entryPrefix, range: prefixRange),
                let titleRange = Range(match.range(at: 1), in: entryPrefix),
                let openingTagEnd = html.firstIndex(of: ">")
            {
                let title = htmlAttribute(String(entryPrefix[titleRange]))
                html.insert(contentsOf: " data-dictbridge-title=\"\(title)\"", at: openingTagEnd)
            }
            result.append(html)
        }
        return result
    }

    private static func htmlAttribute(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// Rates real entry HTML without using a language-specific fallback word.
enum PreviewScore {
    private static let tags = try! NSRegularExpression(
        pattern: "<[^>]+>", options: [.dotMatchesLineSeparators])
    private static let scripts = try! NSRegularExpression(
        pattern: "<(script|style)\\b[^>]*>.*?</\\1\\s*>",
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let title = try! NSRegularExpression(
        pattern: #"(?:data-dictbridge-title|d:title)="([^"]+)""#)
    private static let senses = try! NSRegularExpression(
        pattern: #"class="[^"]*\b(sense|definition|meaning|translation|trans|sense-g|def-g)\b[^"]*""#)
    private static let examples = try! NSRegularExpression(
        pattern: #"class="[^"]*\b(example|examples|ex-g|x-g)\b[^"]*""#)

    static func rate(_ html: String) -> Int {
        let source = html as NSString
        let range = NSRange(location: 0, length: source.length)
        guard let match = title.firstMatch(in: html, range: range),
            let titleRange = Range(match.range(at: 1), in: html)
        else { return Int.min }
        let titleText = String(html[titleRange])
        let titleLetters = titleText.filter(\.isLetter).count
        guard (1...48).contains(titleLetters), !titleText.allSatisfy(\.isNumber),
            !titleText.localizedCaseInsensitiveContains("front/back matter")
        else { return Int.min }

        let withoutScripts = scripts.stringByReplacingMatches(
            in: html, range: range, withTemplate: " ") as NSString
        let visibleRange = NSRange(location: 0, length: withoutScripts.length)
        var visible = tags.stringByReplacingMatches(
            in: withoutScripts as String, range: visibleRange, withTemplate: " ")
        for (entity, replacement) in [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"),
            ("&gt;", ">"), ("&quot;", " "), ("&#39;", " "),
        ] {
            visible = visible.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
        }
        let words = visible.split { !$0.isLetter }
        let letters = visible.filter(\.isLetter).count
        let cjkLetters = visible.unicodeScalars.filter {
            (0x3400...0x9FFF).contains($0.value)
                || (0x3040...0x30FF).contains($0.value)
                || (0xAC00...0xD7AF).contains($0.value)
        }.count
        guard letters > 0 else { return -1 }

        let senseCount = senses.numberOfMatches(in: html, range: range)
        let exampleCount = examples.numberOfMatches(in: html, range: range)
        let phoneticCount = "ˈˌəɪʊæʌɔɒɜθðʃʒŋɑɛɐɚɝ".filter(html.contains).count
        return max(0, min(max(words.count, cjkLetters / 3), 48) * 2
            + min(senseCount, 8) * 8
            + min(exampleCount, 8) * 5
            + min(phoneticCount, 4) * 2
            - max(0, letters - 700) / 80)
    }
}
