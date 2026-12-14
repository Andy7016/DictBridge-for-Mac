import Foundation
import MDictKit

public enum ConversionError: Error, LocalizedError {
    case sourceNotFound(String)
    case noMDX(String)
    case notMDict(String)
    case emptyDictionary
    case notEnoughSpace(needed: Int64, available: Int64)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .sourceNotFound(let p): return "File not found: \(p)"
        case .noMDX(let p): return "No .mdx file found for \(p)"
        case .notMDict(let n): return "\(n) is not an MDict .mdx/.mdd file"
        case .emptyDictionary: return "The dictionary contains no entries."
        case let .notEnoughSpace(needed, available):
            let f = ByteCountFormatter()
            return "Not enough free disk space: about \(f.string(fromByteCount: needed)) is needed, \(f.string(fromByteCount: available)) is available."
        case .cancelled: return "Cancelled."
        }
    }
}

public struct ConversionOptions: Sendable {
    /// Name shown in Dictionary.app.
    public var displayName: String
    /// Copy pronunciation audio from the .mdd (can be most of the size).
    public var includeAudio = true
    public var headwordMode: HeadwordMode = .auto
    /// Add Simplified/Traditional Chinese counterparts of headwords as search keys.
    public var chineseVariants = true
    /// How the dictionary looks in Dark Mode.
    public var darkMode: DarkMode = .auto
    /// Move the result into ~/Library/Dictionaries.
    public var install = true
    /// When not installing: where to put the built `.dictionary`.
    public var outputDirectory: URL?
    /// Keep the intermediate DDK sources (for debugging).
    public var keepWorkDirectory = false

    public init(displayName: String) { self.displayName = displayName }
}

public enum ConversionStage: String, Sendable, CaseIterable {
    case indexing, resources, converting, compiling, installing, finished
}

public struct ConversionProgress: Sendable {
    public var stage: ConversionStage
    /// Overall progress 0...1.
    public var fraction: Double
    /// Extra text for the stage. While compiling it is the current step of Apple's build tool
    /// in English (for example "Building key_text index"), empty until the first step starts.
    public var detail: String
}

public struct ConversionReport: Sendable {
    public var bundleURL: URL
    public var installed: Bool
    public var entries = 0
    public var searchKeys = 0
    public var resources = 0
    public var audioLinks = 0
    public var crossLinks = 0
    public var unresolvedLinks = 0
    public var unresolvedRedirects = 0
    public var seconds: Double = 0
    public var warnings: [String] = []
}

/// Converts one MDict dictionary into an Apple Dictionary bundle.
public final class Converter: @unchecked Sendable {
    public let source: SourceDictionary
    public let options: ConversionOptions
    public let toolkit: DDKToolkit

    private let lock = NSLock()
    private var cancelled = false
    private var runner: ProcessRunner?

    static let audioExtensions: Set<String> = ["mp3", "wav", "spx", "ogg", "oga", "opus", "m4a", "aac", "amr"]
    static let reservedNames: Set<String> = [
        "body.data", "defaultstyle.css", "keytext.index", "keytext.data", "entryid.index", "entryid.data", "info.plist",
    ]
    /// Picks the style sheets the dictionary actually uses: the ones its entries link to, plus
    /// `<name>.css` (which GoldenDict loads automatically). Other sheets in the `.mdd` are often
    /// alternatives (`*_large.css`, `*_switch.css`) that would override the real one if merged.
    /// If none of those exist, the style sheets placed next to the `.mdx` are used.
    static func chooseStylesheets(_ names: [String], referenced: Set<String>, baseName: String,
                                  folderNames: [String]) -> [String] {
        let refKeys = Set(referenced.filter(ResourcePath.isLocal).map { ResourcePath.key($0) })
        let refFiles = Set(refKeys.map { ($0 as NSString).lastPathComponent })
        let base = (baseName + ".css").lowercased()
        var chosen = names.filter { name in
            let key = ResourcePath.key(name)
            let file = (key as NSString).lastPathComponent
            return refKeys.contains(key) || refFiles.contains(file) || file == base
        }
        if chosen.isEmpty {
            let folder = Set(folderNames.map { $0.lowercased() })
            chosen = names.filter { !$0.contains("/") && folder.contains($0.lowercased()) }
        }
        return chosen
    }

    /// Regular files next to the `.mdx` (other than the MDict files), keyed by lower-cased name.
    static func filesNextTo(_ source: SourceDictionary) -> [String: URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: source.folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [:] }
        var map: [String: URL] = [:]
        for url in items {
            let ext = url.pathExtension.lowercased()
            guard ext != "mdx", ext != "mdd",
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  (values.fileSize ?? 0) < 50 << 20 else { continue }
            map[url.lastPathComponent.lowercased()] = url
        }
        return map
    }

    /// Disk space the files extracted from an `.mdd` take: the record lengths from its index,
    /// rounded up to whole 4 KB file-system blocks (many resources are tiny). Audio counts only
    /// when it is included. The last record, whose length the index does not give, is left out.
    static func extractedSize(of keys: [MDictKey], includeAudio: Bool) -> Int64 {
        var total: Int64 = 0
        // Keys are in record order; a record runs up to the next key's offset.
        for (key, next) in zip(keys, keys.dropFirst()) {
            let length = next.offset - key.offset
            guard length > 0 else { continue }  // keys that share one record
            if !includeAudio && audioExtensions.contains((key.text as NSString).pathExtension.lowercased()) { continue }
            total += Int64((length + 4095) / 4096 * 4096)
        }
        return total
    }

    public init(source: SourceDictionary, options: ConversionOptions, toolkit: DDKToolkit) {
        self.source = source
        self.options = options
        self.toolkit = toolkit
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        let r = runner
        lock.unlock()
        r?.cancel()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    private func checkCancelled() throws {
        if isCancelled { throw ConversionError.cancelled }
    }

    public var bundleName: String { Slug.bundleName(for: source.baseName) }
    public var bundleIdentifier: String { DictBridge.bundleIdentifierPrefix + bundleName.lowercased() }

    // MARK: - Run

    public func run(progress: @escaping (ConversionProgress) -> Void,
                    log rawLog: @escaping (String) -> Void) throws -> ConversionReport {
        let started = Date()
        let log: (String) -> Void = { line in
            rawLog(String(format: "[%6.1fs] ", Date().timeIntervalSince(started)) + line)
        }
        let fm = FileManager.default
        var warnings: [String] = []
        func report(_ stage: ConversionStage, _ fraction: Double, _ detail: String) {
            progress(ConversionProgress(stage: stage, fraction: min(1, max(0, fraction)), detail: detail))
        }
        func warn(_ message: String) {
            warnings.append(message)
            log("warning: " + message)
        }

        let leftovers = WorkDirectory.removeLeftovers()
        let work = try WorkDirectory()
        let workDir = work.url
        defer { work.finish(keep: options.keepWorkDirectory) }
        log("DictBridge \(DictBridge.version) — converting \(source.mdx.lastPathComponent)")
        log("work directory: \(workDir.path)")
        if leftovers > 0 { log("removed \(leftovers) build folders left behind by unfinished conversions") }

        // 1. Index: headwords and @@@LINK redirects -------------------------------------
        report(.indexing, 0, source.mdx.lastPathComponent)
        let mdx = try MDictFile(url: source.mdx)
        log("MDict engine \(mdx.header.engineVersion), encoding \(mdx.effectiveEncodingName), \(mdx.entryCount) keys")
        let encoding = mdx.encoding
        let linkPrefix = "@@@LINK=".data(using: encoding) ?? Data("@@@LINK=".utf8)
        func isRedirect(_ record: Data) -> Bool { record.starts(with: linkPrefix) }

        var headwords: [String] = []
        var redirects: [(alias: String, target: String)] = []
        var textBytes = 0
        let total = max(1, mdx.entryCount)
        try mdx.forEachRecord { i, key, record in
            if isRedirect(record) {
                let target = String(mdx.text(of: record).dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
                redirects.append((key, target))
            } else {
                headwords.append(key)
                textBytes += record.count
            }
            if i % 5000 == 0 {
                report(.indexing, 0.05 * Double(i) / Double(total), "\(i)/\(total)")
                if self.isCancelled { return false }
            }
            return true
        }
        try checkCancelled()
        guard !headwords.isEmpty else { throw ConversionError.emptyDictionary }
        let resolver = LinkResolver(headwords: headwords, redirects: redirects)
        let (aliases, unresolvedRedirects) = resolver.aliasesByEntry()
        log("\(headwords.count) entries, \(redirects.count) redirects (\(unresolvedRedirects) point nowhere)")

        // Disk space: the entries' XHTML plus the DDK's intermediates (~3x the text), and the
        // resources, which are extracted once and then moved (not copied) into the bundle.
        var mdds = try source.mdds.map { try MDictFile(url: $0) }
        let resourceBytes = mdds.reduce(Int64(0)) { $0 + Self.extractedSize(of: $1.keys, includeAudio: options.includeAudio) }
        let needed = Int64(textBytes) * 4 + resourceBytes + 300_000_000
        if let values = try? workDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage, available < needed {
            throw ConversionError.notEnoughSpace(needed: needed, available: available)
        }

        // 2. Resources from .mdd files and the dictionary folder ------------------------
        report(.resources, 0.05, "")
        let resDir = workDir.appendingPathComponent("OtherResources", isDirectory: true)
        try fm.createDirectory(at: resDir, withIntermediateDirectories: true)
        var written = Set<String>()
        var createdDirs = Set<String>()
        var stylesheets: [(String, String)] = []  // (name, css)
        var scriptCount = 0
        var resourceCount = 0
        var skippedAudio = 0

        func decodeText(_ data: Data) -> String {
            if data.starts(with: [0xFF, 0xFE]) { return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) ?? "" }
            if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
            return String(data: data, encoding: .utf8) ?? String(data: data, encoding: encoding) ?? String(decoding: data, as: UTF8.self)
        }

        func store(_ relPath: String, _ data: Data) throws {
            let path = ResourcePath.normalize(relPath)
            let components = path.split(separator: "/")
            guard !path.isEmpty, !components.contains(".."), !components.contains(".") else { return }
            // Finder/Windows clutter that some .mdd files carry along.
            if components.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }) || path.lowercased().hasSuffix("thumbs.db") {
                return
            }
            let lower = path.lowercased()
            guard written.insert(lower).inserted else { return }
            let ext = (path as NSString).pathExtension.lowercased()
            if ext == "css" { stylesheets.append((path, decodeText(data))) }
            if ext == "js" { scriptCount += 1 }
            if !options.includeAudio && Self.audioExtensions.contains(ext) { skippedAudio += 1; return }
            if components.count == 1 && Self.reservedNames.contains(lower) {
                warn("skipped resource \(path) (name reserved by the dictionary bundle)")
                return
            }
            let dest = resDir.appendingPathComponent(path)
            let dir = dest.deletingLastPathComponent().path
            if !createdDirs.contains(dir) {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                createdDirs.insert(dir)
            }
            try data.write(to: dest)
            resourceCount += 1
        }

        // Files next to the .mdx win over same-named files inside the .mdd (as in MDict and
        // GoldenDict, where people drop an updated style sheet next to the dictionary), so
        // they are stored first.
        for url in source.stylesheets + source.scripts + source.looseResources {
            if let data = try? Data(contentsOf: url) { try store(url.lastPathComponent, data) }
        }
        for (n, mdd) in mdds.enumerated() {
            let mddURL = mdd.url
            log("\(mddURL.lastPathComponent): \(mdd.entryCount) resources")
            let count = max(1, mdd.entryCount)
            var failure: Error?
            try mdd.forEachRecord { i, key, data in
                do { try store(key, data) } catch { failure = error; return false }
                if i % 2000 == 0 {
                    let part = (Double(n) + Double(i) / Double(count)) / Double(max(1, source.mdds.count))
                    report(.resources, 0.05 + 0.15 * part, "\(mddURL.lastPathComponent) \(i)/\(count)")
                    if self.isCancelled { return false }
                }
                return true
            }
            if let failure { throw failure }
            try checkCancelled()
        }
        mdds.removeAll()  // unmap the .mdd files before the long build
        if skippedAudio > 0 { log("left out \(skippedAudio) audio files (audio disabled)") }
        log("\(resourceCount) resource files, \(stylesheets.count) style sheets, \(scriptCount) scripts")

        // 3. Entries ---------------------------------------------------------------------
        report(.converting, 0.20, "")
        let xmlURL = workDir.appendingPathComponent("dict.xml")
        let writer = try DDKSourceWriter(url: xmlURL)
        let scope = CSSProcessor.scopeName(bundleIdentifier: bundleIdentifier)
        let transformer = HTMLTransformer(
            resolver: resolver,
            context: .init(bundleIdentifier: bundleIdentifier, headwordMode: options.headwordMode,
                           adaptColors: options.darkMode == .auto))

        writer.writeFrontMatter(body: frontMatter(mdx: mdx, transformer: transformer))

        var inlineStyles: [String] = []
        var seenStyles = Set<String>()
        var stylesheetRefs = Set<String>()
        var scriptRefs = Set<String>()
        var stats = (audio: 0, cross: 0, unresolved: 0, keys: 0)
        var batch: [(index: Int, key: String, record: Data)] = []
        var batchBytes = 0
        var entryIndex = -1

        struct Prepared {
            var result: HTMLTransformer.Result
            var title: String
            var keys: [String]
        }
        let chinese = options.chineseVariants
        func flush() {
            guard !batch.isEmpty else { return }
            let n = batch.count
            let results = UnsafeMutableBufferPointer<Prepared?>.allocate(capacity: n)
            results.initialize(repeating: nil)
            defer {
                results.deinitialize()
                results.deallocate()
            }
            let work = batch
            DispatchQueue.concurrentPerform(iterations: n) { k in
                let item = work[k]
                let r = transformer.transform(html: mdx.text(of: item.record), headword: item.key)
                var keys = [item.key] + (aliases[item.index] ?? [])
                var extra: [String] = []
                for key in keys { extra += SearchKeys.variants(of: key, chinese: chinese) }
                keys += extra
                results[k] = Prepared(result: r, title: SearchKeys.displayTitle(for: item.key), keys: keys)
            }
            for k in 0..<n {
                guard let p = results[k] else { continue }
                let item = work[k]
                let r = p.result
                writer.writeEntry(id: DDKSourceWriter.entryID(item.index), title: p.title, searchKeys: p.keys, body: r.xhtml)
                stats.keys += Set(p.keys + [p.title]).count
                stats.audio += r.audioLinks
                stats.cross += r.crossLinks
                stats.unresolved += r.unresolvedLinks
                for style in r.inlineStyles where seenStyles.insert(style).inserted {
                    inlineStyles.append(style)
                }
                stylesheetRefs.formUnion(r.stylesheetRefs)
                scriptRefs.formUnion(r.scriptRefs)
            }
            batch.removeAll(keepingCapacity: true)
            batchBytes = 0
        }

        try mdx.forEachRecord { _, key, record in
            if isRedirect(record) { return true }
            entryIndex += 1
            batch.append((entryIndex, key, record))
            batchBytes += record.count
            if batch.count >= 512 || batchBytes >= 16 << 20 {
                flush()
                report(.converting, 0.20 + 0.25 * Double(entryIndex) / Double(headwords.count),
                       "\(entryIndex)/\(headwords.count)")
                if self.isCancelled { return false }
            }
            return true
        }
        try checkCancelled()
        flush()
        try writer.finish()
        log("wrote \(writer.entriesWritten) entries (\(writer.bytesWritten / 1_048_576) MB of XHTML)")

        // Files the entries load that were not in the .mdd: look for them next to the .mdx
        // (for example a script config such as `oalecd8e.ini`).
        let folderFiles = Self.filesNextTo(source)
        var missing: [String] = []
        for ref in stylesheetRefs.union(scriptRefs).sorted() where ResourcePath.isLocal(ref) {
            let path = ResourcePath.normalize(ref)
            let decoded = path.removingPercentEncoding ?? path
            if written.contains(path.lowercased()) || written.contains(decoded.lowercased()) { continue }
            if let url = folderFiles[(decoded as NSString).lastPathComponent.lowercased()],
               let data = try? Data(contentsOf: url) {
                try store(decoded, data)
                log("added \(decoded) from the dictionary folder")
            } else {
                missing.append(decoded)
            }
        }
        if !missing.isEmpty {
            log("entries refer to files that are neither in the .mdd nor in the folder: "
                + missing.prefix(8).joined(separator: ", "))
        }

        // 4. Style sheet and Info.plist ------------------------------------------------------
        let chosen = Self.chooseStylesheets(stylesheets.map { $0.0 }, referenced: stylesheetRefs,
                                            baseName: source.baseName,
                                            folderNames: source.stylesheets.map(\.lastPathComponent))
        let leftOut = stylesheets.map { $0.0 }.filter { !chosen.contains($0) }
        log("style sheets: " + (chosen.isEmpty ? "none" : chosen.joined(separator: ", "))
            + (leftOut.isEmpty ? "" : " (not used by any entry: " + leftOut.joined(separator: ", ") + ")"))
        var css = ""
        var seenCSS = Set<String>()
        let adapt = options.darkMode == .auto
        for (name, text) in stylesheets where chosen.contains(name) && seenCSS.insert(text).inserted {
            css += "/* \(name) */\n" + CSSProcessor.process(text, adaptColors: adapt, scope: scope) + "\n"
        }
        for style in inlineStyles where seenCSS.insert(style).inserted {
            css += CSSProcessor.process(style, adaptColors: adapt, scope: scope) + "\n"
        }
        css += CSSProcessor.additions(darkMode: options.darkMode) + "\n"
        log("dark mode: " + (adapt ? "colors adapted" : "always light"))
        try css.write(to: workDir.appendingPathComponent("dict.css"), atomically: true, encoding: .utf8)

        let version = mdx.header.attributes["CreationDate"].flatMap { $0.isEmpty ? nil : $0 } ?? "1.0"
        try DictionaryPlist.write(
            to: workDir.appendingPathComponent("dict.plist"),
            displayName: options.displayName,
            bundleIdentifier: bundleIdentifier,
            version: version,
            copyright: "Converted from \(source.mdx.lastPathComponent) with DictBridge. Content © its respective owners.",
            sourceFile: source.mdx.lastPathComponent,
            frontMatter: true)

        // 5. Apple's build tool ----------------------------------------------------------
        // Hand the runner over and check for cancellation under one lock, so a cancel() either
        // finds the runner and stops it, or came first and is caught here.
        let runner = ProcessRunner()
        lock.lock()
        self.runner = runner
        let cancelledEarlier = cancelled
        lock.unlock()
        if cancelledEarlier { throw ConversionError.cancelled }
        report(.compiling, 0.45, "")
        let built: URL
        do {
            built = try toolkit.build(
                name: bundleName, workDirectory: workDir, xml: "dict.xml", css: "dict.css", plist: "dict.plist",
                runner: runner,
                progress: { f, step in report(.compiling, 0.45 + 0.52 * f, step) },
                log: log)
        } catch {
            if error is CancellationError || isCancelled { throw ConversionError.cancelled }
            throw error
        }
        try checkCancelled()

        // 6. Install / deliver -------------------------------------------------------------
        report(.installing, 0.97, "")
        let finalURL: URL
        if options.install {
            finalURL = try DictionaryLibrary.install(bundleAt: built)
            log("installed to \(finalURL.path)")
        } else {
            let dir = options.outputDirectory ?? source.folder
            let dest = dir.appendingPathComponent(built.lastPathComponent)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: built, to: dest)
            finalURL = dest
            log("saved to \(dest.path)")
        }

        var result = ConversionReport(bundleURL: finalURL, installed: options.install)
        result.entries = headwords.count
        result.searchKeys = stats.keys
        result.resources = resourceCount
        result.audioLinks = stats.audio
        result.crossLinks = stats.cross
        result.unresolvedLinks = stats.unresolved
        result.unresolvedRedirects = unresolvedRedirects
        result.seconds = Date().timeIntervalSince(started)
        result.warnings = warnings
        report(.finished, 1, "")
        log(String(format: "done in %.0f s", result.seconds))
        return result
    }

    private func frontMatter(mdx: MDictFile, transformer: HTMLTransformer) -> String {
        var html = "<h1>" + escape(options.displayName) + "</h1>"
        if let title = mdx.header.usableTitle, title != options.displayName {
            html += "<p><b>" + escape(title) + "</b></p>"
        }
        html += mdx.header.descriptionHTML
        html += "<hr/><p style=\"color:#888;font-size:85%\">Converted from " + escape(source.mdx.lastPathComponent)
            + " by DictBridge \(DictBridge.version). The dictionary content belongs to its respective owners.</p>"
        return transformer.transform(html: html, headword: "").xhtml
    }

    private func escape(_ s: String) -> String {
        var out = ""
        HTMLTransformer.escapeText(s, into: &out)
        return out
    }
}
