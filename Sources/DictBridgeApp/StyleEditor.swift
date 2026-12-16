import DictBridgeCore
import SwiftUI
import WebKit

struct StyleEditor: View {
    let dictionary: InstalledDictionary
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @State private var book: Book?
    @State private var style = Style()
    @FocusState private var editingName: Bool
    @State private var name = ""
    @State private var browser: EntryBrowser?
    @State private var showingName = false
    @State private var moving = false
    @State private var enabled: Bool?
    @State private var errorText = ""
    @State private var dark = false
    @State private var compare = false
    @State private var restoring = false
    @State private var applying = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("词典样式").font(.title2.bold())
                Spacer()
                Text(dictionary.url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
            }.padding(18)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        Text("查词浮窗的标题字号由 macOS 控制").font(.caption).foregroundStyle(.secondary)
                        Divider()
                        slider("整体缩放", $style.scale, 60...200, "%", 5)
                        slider("正文", $style.body, 10...32)
                        if book?.layout == .boxed {
                            slider(
                                "前置释义",
                                Binding(
                                    get: { style.summarySize ?? style.body },
                                    set: { style.summarySize = $0 }), 10...32)
                            Button("跟随正文字号") { style.summarySize = nil }.disabled(
                                style.summarySize == nil)
                        }
                        if book?.layout == .boxed || book?.layout == .grouped {
                            Toggle(
                                "使用系统背景",
                                isOn: Binding(
                                    get: { style.systemBackground == true },
                                    set: { style.systemBackground = $0 }))
                        }
                        if book?.layout == .inflected {
                            slider("查询词", $style.word, 12...36)
                            slider("原型提示", $style.lemma, 10...26)
                            slider("释义词头", $style.heading, 12...32)
                        } else if book?.layout == .boxed {
                            slider("词头", $style.word, 12...36)
                        }
                        if book?.layout == .inflected || book?.layout == .boxed {
                            slider("例句", $style.example, 10...32)
                        }
                        slider("中文比例", $style.chinese, 75...150, "%", 5)
                        slider("行距", $style.leading, 1...2.4, "×", 0.05)
                        slider("段间距", $style.gap, 0...16)
                        if let book {
                            Divider()
                            HStack {
                                Text("左缩进").font(.headline)
                                Spacer()
                                Button("清零") {
                                    style.definitionIndent = 0
                                    if book.layout.separateIndents { style.exampleIndent = 0 }
                                    if book.layout == .grouped { style.usageIndent = 0 }
                                }
                                Button("原缩进") {
                                    style.definitionIndent = nil
                                    style.exampleIndent = nil
                                    style.usageIndent = nil
                                }
                            }
                            indent(
                                book.layout.separateIndents ? "释义" : "整体", $style.definitionIndent,
                                book.layout == .grouped
                                    ? 8 : (book.layout == .inflected ? style.body : 0))
                            if book.layout.separateIndents {
                                indent(
                                    "例句", $style.exampleIndent,
                                    book.layout == .grouped ? 16 : style.body * 2)
                            }
                            if book.layout == .grouped { indent("用法框", $style.usageIndent, 36) }
                        }
                        Divider()
                        Picker("字体", selection: $style.font) {
                            ForEach(Style.fonts, id: \.self) { family in
                                Text(
                                    NSFontManager.shared.localizedName(forFamily: family, face: nil)
                                )
                                .tag(family)
                            }
                        }
                        colorMenu("正文色", $style.ink, original: false)
                        if book?.layout == .inflected || book?.layout == .boxed {
                            colorMenu(
                                "词头色",
                                Binding(get: { style.headInk ?? "原色" }, set: { style.headInk = $0 })
                            )
                            colorMenu("例句色", $style.blue)
                        }
                        HStack {
                            Button("建议值") { style = Style() }
                            Menu("复制样式自") {
                                ForEach(
                                    model.installed.filter {
                                        $0.isDictBridge && $0.id != dictionary.id
                                    }
                                ) {
                                    item in
                                    Button(item.name) {
                                        if let other = try? Book(item.url).saved {
                                            style = other
                                        } else {
                                            errorText = "这本词典还没有保存过样式。"
                                        }
                                    }
                                }
                            }
                        }
                        Text(
                            L.zh
                                ? "从本机其他 DictBridge 词典复制已保存的样式。"
                                : "Copy a saved style from another dictionary imported with DictBridge on this Mac."
                        )
                        .font(.caption).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    }.padding(18).disabled(compare)
                }.frame(width: 310)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Toggle("原始样式", isOn: $compare)
                        Spacer()
                        Toggle("深色预览", isOn: $dark)
                    }.toggleStyle(.switch).controlSize(.small)
                    nameEditor
                    HStack {
                        if !compare {
                            Text(
                                "正文设定 \((style.body * style.scale / 100).formatted(.number.precision(.fractionLength(0...2)))) px"
                            )
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Spacer()
                        Button {
                            move(forward: false)
                        } label: {
                            Label("上一条", systemImage: "chevron.up")
                        }
                        .help("上一个词条").disabled(moving || browser?.hasPrevious != true)
                        Button {
                            move(forward: true)
                        } label: {
                            Label("下一条", systemImage: "chevron.down")
                        }
                        .help("下一个词条").disabled(moving || browser?.hasNext != true)
                    }.controlSize(.small)
                    if let book, let browser {
                        EntryPreview(
                            html: browser.html, base: book.base,
                            rules: compare
                                ? "" : style.rules(layout: book.layout, scope: book.scope),
                            dark: dark
                        )
                        .id(browser.html)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else if errorText.isEmpty {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Spacer()
                    }
                }.padding(18).frame(maxWidth: .infinity)
                Divider()
                SystemReference(dark: dark) {
                    compare = false
                    style = .systemReference
                }.padding(18).frame(width: 335)
            }
            Divider()
            HStack {
                Button("恢复原始样式") { restoring = true }.disabled(
                    book?.original == nil || book?.original == book?.snapshot)
                Spacer()
                Text(errorText.isEmpty ? lookupHint : errorText).font(.caption).foregroundColor(
                    errorText.isEmpty ? .secondary : .red
                ).lineLimit(2)
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(applying ? "正在应用…" : "保存并应用") { commit(false) }.keyboardShortcut(
                    editingName ? nil : .defaultAction
                )
                .disabled(
                    compare || browser == nil
                        || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(16)
        }.frame(width: min(1080, (NSScreen.main?.visibleFrame.width ?? 1100) - 24), height: 640)
            .disabled(applying)
            .interactiveDismissDisabled(applying)
            .confirmationDialog(
                "恢复首次保存前的名称和样式？", isPresented: $restoring, titleVisibility: .visible
            ) {
                Button("恢复") { commit(true) }
            }
            .onChange(of: browser?.position) { position in
                if let position { book?.remember(position) }
            }
            .task {
                do {
                    enabled = DictionaryLibrary.isEnabled(dictionary)
                    let current = try Book(dictionary.url)
                    book = current
                    style = current.saved ?? Style()
                    name = current.name
                    let read = Task.detached(priority: .userInitiated) {
                        try EntryBrowser(
                            current.id, scope: current.scope,
                            start: .sample(current.previewPosition()))
                    }
                    browser = try await withTaskCancellationHandler(
                        operation: { try await read.value }, onCancel: { read.cancel() })
                    if let browser { current.remember(browser.position) }
                } catch { errorText = error.localizedDescription }
            }
    }

    @ViewBuilder private var nameEditor: some View {
        if compare {
            Text(originalTitle).font(.title3).lineLimit(1)
        } else {
            Button {
                if showingName { editingName = true }
                showingName = true
            } label: {
                HStack {
                    Text(name.isEmpty ? "词典名称" : name).font(.system(size: 18, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "pencil").foregroundStyle(Color.accentColor)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("点击修改词典名称")
            if showingName {
                VStack(alignment: .leading, spacing: 5) {
                    Text("在这里修改词典名称，点击「保存并应用」后生效。")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        TextField("输入词典名称", text: $name).textFieldStyle(.roundedBorder)
                            .focused($editingName)
                            .onAppear { DispatchQueue.main.async { editingName = true } }
                            .onSubmit { showingName = false }
                        Button("完成") { showingName = false }
                    }
                }
            }
        }
    }

    private func move(forward: Bool) {
        guard let browser, !moving else { return }
        moving = true
        Task {
            defer { moving = false }
            do {
                self.browser = try await Task.detached(priority: .userInitiated) {
                    var next = browser
                    try next.move(forward: forward)
                    return next
                }.value
                errorText = ""
            } catch { errorText = error.localizedDescription }
        }
    }

    private var lookupHint: String {
        enabled == false
            ? "这本词典尚未启用。请在「词典」的设置中勾选它，再用三指查词。"
            : "保存后会关闭查词浮窗，并重新启动已打开的「词典」。"
    }

    private var originalTitle: String {
        guard let data = book?.original?.info,
            let fields = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any]
        else { return dictionary.name }
        return fields["CFBundleDisplayName"] as? String ?? dictionary.name
    }

    private func commit(_ restore: Bool) {
        guard let book, !applying else { return }
        do {
            if restore {
                try book.restore()
            } else {
                try book.apply(style, name: name.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            applying = true
            Task { @MainActor in
                defer { applying = false }
                await refreshReaders()
                dismiss()
            }
        } catch { errorText = error.localizedDescription }
    }

    // Dictionary.app caches localized dictionary names independently of Info.plist.
    @MainActor private func refreshReaders() async {
        let readers = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.LookupViewService"
        )
        .filter { $0.executableURL?.path.hasPrefix("/System/Library/") == true }
        for reader in readers { reader.terminate() }
        for _ in 0..<5 where readers.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        for reader in readers where !reader.isTerminated {
            let pid = reader.processIdentifier
            guard pid > 0, let current = NSRunningApplication(processIdentifier: pid),
                current == reader, current.executableURL == reader.executableURL
            else { continue }
            kill(pid, SIGKILL)
        }
        await DictionaryLibrary.updateDictionaryApp()
    }

    private func colorMenu(_ title: String, _ value: Binding<String>, original: Bool = true)
        -> some View
    {
        Picker(title, selection: value) {
            ForEach(Style.colors.keys.sorted().filter { original || $0 != "原色" }, id: \.self) {
                Text($0)
            }
        }
    }

    private func indent(_ title: String, _ setting: Binding<Double?>, _ fallback: Double)
        -> some View
    {
        slider(
            title,
            Binding(get: { setting.wrappedValue ?? fallback }, set: { setting.wrappedValue = $0 }),
            0...64)
    }

    private func slider(
        _ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
        _ unit: String = "px",
        _ step: Double = 1
    ) -> some View {
        HStack {
            Text(label).frame(width: 58, alignment: .leading)
            Slider(value: value, in: range, step: step).accessibilityLabel(label)
            Text(
                value.wrappedValue.formatted(.number.precision(.fractionLength(0...2))) + unit
            )
            .monospacedDigit().frame(width: 65, alignment: .trailing)
        }
    }
}

private struct ReferenceContent: Decodable {
    let html: String
    let css: String
}

private struct ReferenceDictionary: Identifiable {
    let id: String
    let title: String
    let word: String

    static let examples = [
        Self(id: "Simplified Chinese - English", title: "牛津英汉汉英词典", word: "apple"),
        Self(id: "The Standard Dictionary of Contemporary Chinese", title: "现代汉语规范词典", word: "爱"),
        Self(id: "Russian", title: "俄语详解词典", word: "добро"),
        Self(id: "French", title: "法语词典 · Multidictionnaire", word: "abeille"),
        Self(id: "Spanish", title: "西班牙语词典 · Larousse", word: "abeja"),
    ]

    func load() throws -> ReferenceContent {
        let root = URL(
            fileURLWithPath:
                "/System/Library/AssetsV2/com_apple_MobileAsset_DictionaryServices_dictionary3macOS"
        )
        let assets = try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil)
        for asset in assets where asset.pathExtension == "asset" {
            let url = asset.appendingPathComponent("AssetData/\(id).dictionary")
            let stylesheet = url.appendingPathComponent("Contents/Resources/DefaultStyle.css")
            guard let css = try? String(contentsOf: stylesheet, encoding: .utf8) else { continue }
            let html = try Book.entry(in: url, word: word, system: true)
            return ReferenceContent(html: html, css: css)
        }
        let cached = DictBridge.supportDirectory.appendingPathComponent(
            "StyleReferences/\(id).json")
        guard let data = try? Data(contentsOf: cached) else { throw Problem("未找到《\(title)》的示例") }
        return try JSONDecoder().decode(ReferenceContent.self, from: data)
    }
}

private struct SystemReference: View {
    let dark: Bool
    let apply: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("macOS 词典参考").font(.headline)
                Spacer()
                Button("套用参考样式", action: apply)
            }
            Text("系统衬线体 · 词头与释义用系统文字色，例句用次要文字色。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
            Text("按各词典的浮窗样式测量词头和首条释义，单位为 CSS 像素。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(ReferenceDictionary.examples) { example in
                        Divider()
                        SystemEntry(example: example, dark: dark)
                    }
                }
            }
        }
    }
}

private struct SystemEntry: View {
    let example: ReferenceDictionary
    let dark: Bool
    @State private var content: ReferenceContent?
    @State private var message = "正在读取…"
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(example.title).font(.headline)
            Text(message).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            if let content {
                EntryPreview(
                    html: content.html, base: content.css,
                    rules: "body{margin:0!important;padding:8px!important;}html{overflow:hidden}",
                    dark: dark,
                    measured: { message = $0 }
                )
                .frame(height: 148).allowsHitTesting(false).clipShape(
                    RoundedRectangle(cornerRadius: 8))
            }
        }.task {
            let selected = example
            do { content = try await Task.detached { try selected.load() }.value } catch {
                message = error.localizedDescription
            }
        }
    }
}

struct EntryPreview: NSViewRepresentable {
    let html: String, base: String, rules: String, dark: Bool
    var measured: ((String) -> Void)? = nil
    final class Coordinator: NSObject, WKNavigationDelegate {
        var css = ""
        var measured: ((String) -> Void)?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            update(webView)
            guard let measured else { return }
            webView.evaluateJavaScript(
                """
                (() => {
                  const size = selector => Number(parseFloat(getComputedStyle(document.querySelector(selector)).fontSize).toFixed(2));
                  return `词头 ${size('.hw')} px · 释义 ${size('.df, .trans')} px`;
                })()
                """
            ) { value, _ in measured(value as? String ?? "无法读取该词条的字号") }
        }
        func update(_ view: WKWebView) {
            view.callAsyncJavaScript(
                "document.getElementById('live').textContent = css", arguments: ["css": css],
                in: nil,
                in: .defaultClient, completionHandler: nil)
        }
        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(action.request.url?.scheme == "about" ? .allow : .cancel)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    // Reconstruct the summary from local markup while dictionary scripts are blocked.
    static let summaryPreview = """
        for (const root of document.querySelectorAll('.dictbridge-entry')) {
          const body = root.querySelector('.boby_box');
          if (!body || root.querySelector('.translation-summary')) continue;
          const summary = document.createElement('div');
          summary.className = 'translation-summary';
          body.querySelectorAll('.sense').forEach((sense, i) => {
            const fields = sense.querySelectorAll('.sense_bd > :is(.pos,.field,.defBefore,.def,.ref)');
            const text = Array.from(fields, node => node.textContent.trim()).filter(Boolean).join(' ');
            if (!text) return;
            const row = document.createElement('div');
            row.className = 'translation-summary-item';
            const number = document.createElement('span');
            number.className = 'translation-summary-index';
            number.textContent = sense.querySelector('.flex_hd')?.textContent.trim() || String(i + 1);
            const meaning = document.createElement('span');
            meaning.className = 'translation-summary-text';
            meaning.textContent = text;
            row.append(number, meaning);
            summary.append(row);
          });
          if (summary.childElementCount) (root.querySelector('.btn_box') || body).before(summary);
        }
        """

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = .nonPersistent()
        if base.contains(".translation-summary") && html.contains("boby_box") {
            config.userContentController.addUserScript(
                WKUserScript(
                    source: Self.summaryPreview, injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true,
                    in: .defaultClient))
        }
        let view = WKWebView(frame: .zero, configuration: config)
        context.coordinator.measured = measured
        view.navigationDelegate = context.coordinator
        view.loadHTMLString(
            """
            <html class="apple_client-panel"><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; font-src data:">
            <style>body {margin:16px;font-size:13px;}</style><style>\(base)</style><style id="live"></style></head><body>\(html)</body></html>
            """, baseURL: nil)
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        let css =
            "html{color-scheme:\(dark ? "dark":"light")!important;background:Canvas;color:CanvasText;}\n"
            + rules
        guard css != context.coordinator.css else { return }
        context.coordinator.css = css
        if !view.isLoading { context.coordinator.update(view) }
    }
}
