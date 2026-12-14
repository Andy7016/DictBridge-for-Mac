import AppKit
import CryptoKit
import DictBridgeCore
import Foundation
import zlib

struct Problem: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

enum EntryLayout {
  case standard, grouped, inflected, boxed
  var separateIndents: Bool { self == .grouped || self == .inflected }
}

struct Style: Codable, Equatable {
  var definitionIndent: Double?, exampleIndent: Double?, usageIndent: Double?
  var summarySize: Double?
  var systemBackground: Bool?
  var scale = 100.0
  var word = 20.0, lemma = 15.0, heading = 19.0, body = 17.0, example = 16.0
  var leading = 1.45, gap = 2.0, chinese = 100.0
  var font = "原字体", ink = "系统", blue = "原色"
  var headInk: String?
  var referenceWeight: Bool?
  static let fonts =
    ["原字体", "系统字体", "系统衬线体"]
    + NSFontManager.shared.availableFontFamilies.sorted {
      $0.localizedStandardCompare($1) == .orderedAscending
    }

  static var systemReference: Style {
    var result = Style()
    result.systemBackground = true
    result.word = 17.28
    result.heading = result.word
    result.body = 14.4
    result.example = result.body
    result.lemma = result.body
    result.leading = 1.4
    result.gap = 0
    result.font = "系统衬线体"
    result.headInk = "系统"
    result.blue = "次要文字"
    result.referenceWeight = true
    return result
  }

  static let colors = [
    "次要文字": "-apple-system-secondary-label", "砖红": "light-dark(#b42318,#ff8574)",
    "系统": "CanvasText", "原色": "light-dark(steelblue,#77b4e9)", "墨蓝": "light-dark(#193953,#b7d7fa)",
    "深灰": "light-dark(#393939,#ddd)", "青绿": "light-dark(#00665b,#76dccc)",
    "靛蓝": "light-dark(#3346ac,#aabbff)",
  ]
  func rules(layout: EntryLayout, scope: String = "") -> String {
    var family = font == "系统字体" ? "system-ui" : "inherit"
    if font == "系统衬线体" { family = "ui-serif" }
    if Self.fonts.dropFirst(3).contains(font) {
      let escaped = font.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(
        of: "'", with: "\\'")
      family = "'\(escaped)'"
    }
    var css = ""
    if chinese != 100 {
      css =
        "@font-face {font-family:DictStyleHan;src:local('PingFangSC-Regular');unicode-range:U+3400-9FFF,U+F900-FAFF;size-adjust:\(chinese)%;}\n"
      family = "DictStyleHan," + (family == "inherit" ? "serif" : family)
    }
    css +=
      ".dictbridge-entry {zoom:\(scale / 100);font-size:\(body)px!important;line-height:\(leading)!important;font-family:\(family)!important;color:\(Self.colors[ink] ?? "CanvasText")!important;}\n"
    if font != "原字体" {
      css +=
        ".dictbridge-entry :is(div,p,span,b,i,a):not([class*=icon]) {font-family:inherit!important;}\n"
    }
    if layout == .inflected {
      let heads =
        ".dictbridge-entry > div:first-child, .dictbridge-entry [class$='-definition'] > b[style*=\"font-size\"]"
      if let headInk, headInk != "原色", let color = Self.colors[headInk] {
        css += "\(heads) {color:\(color)!important;}\n"
      }
      if referenceWeight == true {
        css += "\(heads) {font-weight:500!important;line-height:1.3!important;}\n"
        css +=
          ".dictbridge-entry > div:nth-child(2):not([class$='-definition']) {color:-apple-system-secondary-label!important;}\n"
      }
      css += ".dictbridge-entry > div:first-child {font-size:\(word)px!important;}\n"
      css +=
        ".dictbridge-entry > div:nth-child(2):not([class$='-definition']) {font-size:\(lemma)px!important;}\n"
      css +=
        ".dictbridge-entry [class$='-definition'] > b[style*=\"font-size\"] {font-size:\(heading)px!important;}\n"
      css += ".dictbridge-entry [class$='-definition'] div {margin-block-end:\(gap)px;}\n"
      css +=
        ".dictbridge-entry [class$='-definition'] .ex {font-size:\(example)px!important;color:\(Self.colors[blue] ?? "inherit")!important;}\n"
    } else {
      css +=
        ".dictbridge-entry .content, .dictbridge-entry p {font-size:inherit!important;line-height:inherit!important;font-family:inherit!important;color:inherit!important;} .dictbridge-entry p {margin-block-end:\(gap)px!important;}\n"
    }
    if layout == .boxed {
      css += """
        .dictbridge-entry .translation-summary-item {font-size:\(summarySize ?? body)px!important;line-height:\(leading)!important;margin-top:\(gap)px!important;color:\(Self.colors[ink] ?? "CanvasText")!important;}
        .dictbridge-entry .translation-summary-item :is(.translation-summary-index,.translation-summary-text,ch) {font-size:inherit!important;line-height:inherit!important;font-family:inherit!important;}
        .dictbridge-entry .translation-summary-text, .dictbridge-entry .translation-summary-text ch {color:inherit!important;}
        """
      let head = ".dictbridge-entry .head_box .word"
      let definitions =
        ".dictbridge-entry .boby_box, .dictbridge-entry .boby_box :is(.def, .def ch, .fs_16)"
      let examples = ".dictbridge-entry .exampleModel .exampleSen :is(.exa-word, .exa-word ch)"
      css += "\(head) {font-size:\(word)px!important;line-height:1.3!important;}\n"
      css +=
        "\(definitions) {font-size:\(body)px!important;line-height:\(leading)!important;color:\(Self.colors[ink] ?? "CanvasText")!important;}\n"
      css += "\(examples) {font-size:\(example)px!important;line-height:\(leading)!important;}\n"
      if let headInk, headInk != "原色", let color = Self.colors[headInk] {
        css += "\(head) {color:\(color)!important;}\n"
      }
      if blue != "原色", let color = Self.colors[blue] {
        css += "\(examples) {color:\(color)!important;}\n"
      }
      if referenceWeight == true {
        css += "\(head) {font-weight:500!important;}\n\(definitions) {font-weight:400!important;}\n"
      }
      if font != "原字体" { css += ".dictbridge-entry ch {font-family:inherit!important;}\n" }
    }
    if let definitionIndent {
      if layout == .grouped {
        css += ".dictbridge-entry .def-g {padding-left:\(definitionIndent)px!important;}\n"
      } else if layout == .inflected {
        css +=
          ".dictbridge-entry [class$='-definition'] div[style*='margin-left']:not(.ex) {margin-left:\(definitionIndent)px!important;}\n"
      } else {
        css += ".dictbridge-entry {padding-inline-start:\(definitionIndent)px!important;}\n"
      }
    }
    if let exampleIndent {
      if layout == .grouped {
        css += ".dictbridge-entry :is(.x-g,.para) {padding-left:\(exampleIndent)px!important;}\n"
      } else if layout == .inflected {
        css +=
          ".dictbridge-entry [class$='-definition'] .ex {margin-left:\(exampleIndent)px!important;}\n"
      }
    }
    if layout == .grouped, let usageIndent {
      css += ".dictbridge-entry .unbox {padding-left:\(usageIndent)px!important;}\n"
      // The patterns box normally hangs 24px into the usage gutter.
      css +=
        ".dictbridge-entry .unbox .patterns {margin-left:-\(min(24,usageIndent))px!important;}\n"
    }
    if systemBackground == true && (layout == .boxed || layout == .grouped) {
      let surfaces = layout == .boxed ? "#app, .translation-summary, .bianwei_box, .example-box, .footer_box, .polytab" : "main"
      css += ".dictbridge-entry :is(\(surfaces)) {background:transparent!important;}\n"
      if !scope.isEmpty {
        css += ".dictbridge-entry {background:transparent!important;}\n"
      } else {
        let marker = layout == .boxed ? "#app .head_box" : "main"
        css += "html:has(.dictbridge-entry \(marker)), body:has(.dictbridge-entry \(marker)) {background:transparent!important;}\n"
      }
    }
    if !scope.isEmpty {
      css = css.replacingOccurrences(of: ".dictbridge-entry", with: ".\(scope)")
    }
    return css
  }
}

struct Snapshot: Codable, Equatable {
  let info: Data, css: Data
  init(_ book: URL) throws {
    info = try Data(contentsOf: book.appendingPathComponent("Contents/Info.plist"))
    css = try Data(contentsOf: book.appendingPathComponent("Contents/Resources/DefaultStyle.css"))
  }
  init(info: Data, css: Data) {
    self.info = info
    self.css = css
  }
}

struct Book {
  let id: URL, snapshot: Snapshot, original: Snapshot?, layout: EntryLayout, name: String,
    scope: String,
    base: String,
    saved: Style?, backup: URL, cssMode: Int, infoMode: Int, contentsMode: Int
  static let marker = "\n/* DictStyle:v1 "
  static let end = "\n/* End DictStyle */\n"
  init(_ url: URL, backupDirectory: URL? = nil) throws {
    id = url
    snapshot = try Snapshot(url)
    let attributes = FileManager.default
    cssMode =
      ((try? attributes.attributesOfItem(
        atPath: url.appendingPathComponent("Contents/Resources/DefaultStyle.css").path)[
        .posixPermissions]) as? NSNumber)?.intValue ?? 0o644
    infoMode =
      ((try? attributes.attributesOfItem(
        atPath: url.appendingPathComponent("Contents/Info.plist").path)[.posixPermissions])
      as? NSNumber)?.intValue ?? 0o644
    contentsMode =
      ((try? attributes.attributesOfItem(atPath: url.appendingPathComponent("Contents").path)[
        .posixPermissions]) as? NSNumber)?.intValue ?? 0o755
    let p =
      try PropertyListSerialization.propertyList(from: snapshot.info, format: nil) as? [String: Any]
    guard let created = p?["DictBridgeCreated"] as? String,
      p?["DCSDictionaryCSS"] as? String == "DefaultStyle.css",
      let title = p?["CFBundleDisplayName"] as? String,
      let bundleIdentifier = p?["CFBundleIdentifier"] as? String,
      let css = String(data: snapshot.css, encoding: .utf8)
    else { throw Problem("不支持的词典格式") }
    name = title
    // Older bundles use only the shared wrapper. Index offsets depend on the exact
    // compressed bytes, so match the installed markup and never rewrite Body.data.
    let first = try Self.entry(in: url, word: nil, system: false)
    let candidate = CSSProcessor.scopeName(bundleIdentifier: bundleIdentifier)
    scope = first.hasPrefix("<div class=\"dictbridge-entry\">") ? "" : candidate
    let digest = SHA256.hash(data: Data((url.path + created).utf8)).map {
      String(format: "%02x", $0)
    }.joined()
    let folder =
      backupDirectory
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support/DictBridge/StyleBackups", isDirectory: true)
    backup = folder.appendingPathComponent("\(digest).plist")
    original = try? PropertyListDecoder().decode(Snapshot.self, from: Data(contentsOf: backup))
    if let start = css.range(of: Self.marker) {
      guard let finish = css.range(of: Self.end, range: start.upperBound..<css.endIndex),
        let data = Data(
          base64Encoded: String(css[start.upperBound..<finish.lowerBound].prefix { $0 != " " }))
      else { throw Problem("样式记录不完整") }
      saved = try JSONDecoder().decode(Style.self, from: data)
      base = String(css[..<start.lowerBound]) + String(css[finish.upperBound...])
    } else {
      saved = nil
      base = css
    }
    if base.contains(".def-g") && base.contains(".x-g") {
      layout = .grouped
    } else if base.contains(".head_box .word") && base.contains(".boby_box") {
      layout = .boxed
    } else if first.contains("-definition\""), first.contains("原型")
    {
      layout = .inflected
    } else {
      layout = .standard
    }
  }

  func apply(_ style: Style, name: String) throws {
    let encoded = try JSONEncoder().encode(style).base64EncodedString()
    let renameOnly = name != self.name && saved == nil && style == Style()
    let css =
      base + Self.marker + encoded + " */\n" + style.rules(layout: layout, scope: scope) + Self.end
    guard
      var info = try PropertyListSerialization.propertyList(from: snapshot.info, format: nil)
        as? [String: Any]
    else { throw Problem("词典信息读取失败") }
    info["CFBundleDisplayName"] = name
    info["CFBundleName"] = name
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try replace(with: Snapshot(info: data, css: renameOnly ? snapshot.css : Data(css.utf8)))
  }

  func restore() throws {
    guard let original else { throw Problem("未找到备份") }
    try replace(with: original)
  }

  private func replace(with next: Snapshot) throws {
    let fm = FileManager.default
    let directory = backup.deletingLastPathComponent()
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let lock = open(directory.path, O_RDONLY)
    guard lock >= 0 else { throw Problem("备份目录无法打开") }
    defer { close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0, try Snapshot(id) == snapshot else {
      throw Problem("词典已变化，请重新打开样式面板")
    }
    if original == nil {
      guard saved == nil else { throw Problem("原始备份缺失") }
      try PropertyListEncoder().encode(snapshot).write(to: backup, options: .withoutOverwriting)
    }
    let css = id.appendingPathComponent("Contents/Resources/DefaultStyle.css")
    let info = id.appendingPathComponent("Contents/Info.plist")
    let originalCSS = try Data(contentsOf: css)
    let originalInfo = try Data(contentsOf: info)
    do {
      try write(next.css, to: css, mode: cssMode)
      try write(next.info, to: info, mode: infoMode)
      guard try Snapshot(id) == next else { throw Problem("保存后回读的词典名称或样式与写入内容不一致") }
      try fm.setAttributes(
        [.posixPermissions: contentsMode], ofItemAtPath: id.appendingPathComponent("Contents").path)
      // DictionaryServices checks the containing directory for changes to installed bundles.
      let now = Date()
      try fm.setAttributes([.modificationDate: now], ofItemAtPath: id.path)
      try fm.setAttributes(
        [.modificationDate: now], ofItemAtPath: id.deletingLastPathComponent().path)
    } catch {
      let writeError = error
      var rollbackErrors: [String] = []
      do { try write(originalCSS, to: css, mode: cssMode) } catch {
        rollbackErrors.append("CSS：\(error.localizedDescription)")
      }
      do { try write(originalInfo, to: info, mode: infoMode) } catch {
        rollbackErrors.append("Info.plist：\(error.localizedDescription)")
      }
      do {
        try fm.setAttributes(
          [.posixPermissions: contentsMode],
          ofItemAtPath: id.appendingPathComponent("Contents").path)
      } catch { rollbackErrors.append("Contents 权限：\(error.localizedDescription)") }
      if rollbackErrors.isEmpty { throw writeError }
      throw Problem(
        "保存失败：\(writeError.localizedDescription)。回滚失败：\(rollbackErrors.joined(separator:", "))")
    }

  }

  private func write(_ data: Data, to url: URL, mode: Int) throws {
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
  }

  static func entry(in url: URL, word: String?, system: Bool) throws -> String {
    try EntryBrowser(url, target: word, system: system).html
  }
}

// Keep only the current decompressed block and offsets of previously visited blocks.
struct EntryBrowser {
  private var url: URL
  private var offsets: [UInt64] = []
  private var nextOffset: UInt64 = 96
  private var entries: [String] = []
  private var index = 0
  private var fileSize: UInt64 = 0
  private var scope = ""
  var html: String { entries[index] }
  var hasPrevious: Bool { index > 0 || offsets.count > 1 }
  var hasNext: Bool { index + 1 < entries.count || nextOffset + 4 < fileSize }

  init(_ url: URL, layout: EntryLayout = .standard, target: String? = nil, system: Bool = false)
    throws
  {
    self.url = url.appendingPathComponent("Contents/Resources/Body.data")
    let infoURL = url.appendingPathComponent("Contents/Info.plist")
    let info =
      (try? PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), format: nil))
      as? [String: Any]
    let scope = info?["CFBundleIdentifier"].flatMap { $0 as? String }.map { CSSProcessor.scopeName(bundleIdentifier: $0) } ?? ""
    self.scope = scope
    let file = try FileHandle(forReadingFrom: self.url)
    defer { try? file.close() }
    fileSize = try file.seekToEnd()
    let word = layout == .inflected ? "добро" : target
    let key = word.map { Data("d:title=\"\($0)\"".utf8) }
    var fallback: EntryBrowser?
    while nextOffset + 4 < fileSize {
      let offset = nextOffset
      let raw = try readBlock(file, at: offset)
      if let key, let match = raw.range(of: key),
        let end = raw.range(of: Data("</d:entry>".utf8), in: match.upperBound..<raw.count)
      {
        if system {
          entries = [
            "<div" + String(decoding: raw[match.upperBound..<end.lowerBound], as: UTF8.self)
              + "</div>"
          ]
          return
        }
        entries = Self.parse(raw, scope: scope)
        index = Self.parse(raw.prefix(match.lowerBound), scope: scope).count
        if index < entries.count {
          offsets.append(offset)
          return
        }
      }
      if system { continue }
      if fallback != nil {
        offsets.append(offset)
        continue
      }
      entries = Self.parse(raw, scope: scope)
      guard !entries.isEmpty else { continue }
      offsets.append(offset)
      if layout == .boxed { index = entries.firstIndex { $0.contains("sense_bd") } ?? 0 }
      if layout == .grouped {
        index =
          entries.firstIndex {
            $0.contains("class=\"unbox\"") && $0.contains("class=\"x-g\"")
              && $0.contains("class=\"def-g\"")
          } ?? 0
      }
      if key == nil { return }
      fallback = self
    }
    guard let fallback else { throw Problem("无法读取预览词条") }
    self = fallback
  }

  mutating func move(forward: Bool) throws {
    let destination = index + (forward ? 1 : -1)
    if entries.indices.contains(destination) {
      index = destination
      return
    }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    while forward ? hasNext : hasPrevious {
      if !forward { offsets.removeLast() }
      let offset = forward ? nextOffset : offsets.last!
      let block = try readBlock(file, at: offset)
      let parsed = Self.parse(block, scope: scope)
      guard !parsed.isEmpty else { continue }
      if forward { offsets.append(offset) }
      entries = parsed
      index = forward ? 0 : entries.count - 1
      return
    }
  }

  private static func parse(_ raw: Data, scope: String) -> [String] {
    let start = Data("<div class=\"dictbridge-entry\">".utf8)
    let combinedStart = Data("<div class=\"dictbridge-entry \(scope)\">".utf8)
    let scopedStart = Data("<div class=\"\(scope)\">".utf8)
    let end = Data("</d:entry>".utf8)
    let front = Data("id=\"front_back_matter\"".utf8)
    var result: [String] = []
    var cursor = raw.startIndex
    while let stop = raw.range(of: end, in: cursor..<raw.endIndex) {
      let range = cursor..<stop.lowerBound
      cursor = stop.upperBound
      guard let body = raw.range(of: combinedStart, in: range)
        ?? raw.range(of: scopedStart, in: range) ?? raw.range(of: start, in: range),
        raw.range(of: front, in: range.lowerBound..<body.lowerBound) == nil,
        let html = String(data: raw[body.lowerBound..<stop.lowerBound], encoding: .utf8)
      else { continue }
      result.append(html)
    }
    return result
  }

  private mutating func readBlock(_ file: FileHandle, at offset: UInt64) throws -> Data {
    try Task.checkCancellation()
    try file.seek(toOffset: offset)
    guard let header = try file.read(upToCount: 4), header.count == 4 else {
      throw Problem("无法读取词条块")
    }
    let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
    guard length > 8, length < 16_777_216, let block = try file.read(upToCount: length),
      block.count == length
    else {
      nextOffset = fileSize
      return Data()
    }
    nextOffset = offset + UInt64(length + 4)
    let size = Int(block.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) })
    guard size > 0, size <= 32_000_000 else { return Data() }
    var raw = Data(count: size)
    var actual = UInt(size)
    let result = block.withUnsafeBytes { input in
      raw.withUnsafeMutableBytes { output in
        uncompress(
          output.bindMemory(to: Bytef.self).baseAddress, &actual,
          input.bindMemory(to: Bytef.self).baseAddress?.advanced(by: 8), UInt(length - 8))
      }
    }
    return result == Z_OK && actual == size ? raw : Data()
  }
}
