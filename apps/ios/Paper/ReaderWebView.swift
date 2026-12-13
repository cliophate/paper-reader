import SwiftUI
import WebKit

struct ReaderWebView: UIViewRepresentable {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let article: Article
    let offline: Bool
    let textSize: Int
    let font: ReaderFont
    let lineSpacing: Int
    let column: ReaderColumn
    let position: Double
    let store: OfflineLibrary
    let selected: Bool
    let next: Entry?
    let onPull: (ReaderPull) -> Void
    let advance: () -> Void
    let highlights: [ReaderHighlight]
    let addHighlight: (PassageAnchor) -> Void
    let removeHighlight: (String) -> Void
    let highlightError: (String) -> Void
    let onTestState: (String) -> Void
    let openLink: (URL) -> Void
    let onError: () -> Void
    var passage: PassageAnchor? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        PerformanceTrace.measure("ReaderWebView.makeUIView") {
            let configuration = Self.configuration(coordinator: context.coordinator,
                                                  scripts: ["ReaderPassage", "ReaderHighlights", "ReaderAppearance"])
            configuration.allowsInlineMediaPlayback = true
            #if DEBUG && targetEnvironment(simulator)
            if PaperAPI.hasSimulatorFixtures {
                configuration.userContentController.addUserScript(WKUserScript(source: """
                    (() => {
                        let timer;
                        function reportViewport() {
                            clearTimeout(timer);
                            timer = setTimeout(() => webkit.messageHandlers.readerHighlights.postMessage({kind: "scroll"}), 80);
                        }
                        addEventListener("scroll", reportViewport, { passive: true });
                        addEventListener("resize", reportViewport);
                    })();
                    """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Coordinator.world))
            }
            #endif
            let view = SelectionWebView(frame: .zero, configuration: configuration)
            view.isOpaque = false
            view.allowsLinkPreview = false
            view.scrollView.topEdgeEffect.style = .hard
            view.scrollView.bottomEdgeEffect.style = .hard
            context.coordinator.pull.attach(to: view)
            view.navigationDelegate = context.coordinator
            view.uiDelegate = context.coordinator
            view.highlightSelection = { [weak view, weak coordinator = context.coordinator] in
                guard let view else { return }
                coordinator?.highlightSelection(in: view)
            }
            let highlightMenu = UIEditMenuInteraction(delegate: context.coordinator)
            view.addInteraction(highlightMenu)
            context.coordinator.highlightMenu = highlightMenu
            view.accessibilityIdentifier = "article-web-view"
            return view
        }
    }

    static func configuration(coordinator: Coordinator, scripts: [String]) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(coordinator, forURLScheme: ReaderTemplate.scheme)
        let controller = configuration.userContentController
        for name in scripts {
            if let source = Coordinator.scriptSource(named: name) {
                controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd,
                                                      forMainFrameOnly: true, in: Coordinator.world))
            }
        }
        controller.add(coordinator, contentWorld: Coordinator.world, name: "readerHighlights")
        return configuration
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.reduceMotion = reduceMotion
        coordinator.pull.onPull = onPull
        coordinator.pull.advance = advance
        let footerChanged = selected && coordinator.next != next?.headline
        if selected { coordinator.next = next?.headline }
        coordinator.pull.enabled = selected && next != nil
        coordinator.openLink = openLink
        coordinator.onError = onError
        coordinator.addHighlight = addHighlight
        coordinator.removeHighlight = removeHighlight
        coordinator.highlightError = highlightError
        coordinator.onTestState = onTestState
        let highlightsChanged = coordinator.highlights != highlights
        coordinator.highlights = highlights
        let (style, styleChanged) = coordinator.applyStyle(
            theme: theme, textSize: textSize, typeSize: typeSize,
            font: font, lineSpacing: lineSpacing, column: column, to: view
        )
        coordinator.requestedArticle = article
        if coordinator.articleID != article.summary.id {
            coordinator.visit?.flush()
            coordinator.pendingPassage = passage
            coordinator.visit = ReadingVisit(id: article.summary.id, position: position, store: store)
            let html = ReaderTemplate.render(article, style: style, offline: offline, position: position, next: next?.headline)
            coordinator.render(html, style: style, next: next?.headline, in: view)
        } else {
            if footerChanged { coordinator.updateFooter(in: view) }
            if styleChanged { coordinator.updateStyle(in: view) }
            if !coordinator.updateBody(in: view), highlightsChanged { coordinator.paintHighlights(in: view) }
        }
        if scenePhase != .active { coordinator.visit?.flush() }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.teardown(in: view)
    }

    private final class SelectionWebView: WKWebView {
        var highlightSelection: (() -> Void)?
        var hasPassageSelection = false {
            didSet {
                if oldValue != hasPassageSelection { UIMenuSystem.context.setNeedsRebuild() }
            }
        }

        override func buildMenu(with builder: any UIMenuBuilder) {
            super.buildMenu(with: builder)
            guard builder.system == .context, hasPassageSelection else { return }
            let highlight = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self] _ in
                self?.highlightSelection?()
            }
            let menu = UIMenu(title: "", options: .displayInline, children: [highlight])
            builder.insertChild(menu, atStartOfMenu: .root)
        }

        override var keyCommands: [UIKeyCommand]? {
            let commands = super.keyCommands ?? []
            guard hasPassageSelection else { return commands }
            return commands + [UIKeyCommand(title: "Highlight", action: #selector(highlightFromKeyboard),
                                            input: "h", modifierFlags: [.command, .shift])]
        }

        @objc private func highlightFromKeyboard() {
            highlightSelection?()
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKURLSchemeHandler,
                             WKScriptMessageHandler, @MainActor UIEditMenuInteractionDelegate {
        struct StyleInputs: Equatable {
            let readerBackground: Color
            let ink: Color
            let accent: Color
            let signal: Color
            let muted: Color
            let line: Color
            let isDark: Bool
            let textSize: Int
            let typeSize: DynamicTypeSize
            let font: ReaderFont
            let lineSpacing: Int
            let column: ReaderColumn
        }

        static let world = WKContentWorld.world(name: "Paper reader highlights")
        private static var scriptCache: [String: String] = [:]
        private static let fontCache: NSCache<NSString, NSData> = {
            let cache = NSCache<NSString, NSData>()
            cache.totalCostLimit = 8 * 1024 * 1024
            return cache
        }()

        static func scriptSource(named name: String) -> String? {
            if let cached = scriptCache[name] { return cached }
            guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
                  let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            scriptCache[name] = source
            return source
        }

        private let decoder = JSONDecoder()
        var highlights: [ReaderHighlight] = []
        var addHighlight: ((PassageAnchor) -> Void)?
        var removeHighlight: ((String) -> Void)?
        var highlightError: ((String) -> Void)?
        var onTestState: ((String) -> Void)?
        weak var highlightMenu: UIEditMenuInteraction?
        var openLink: ((URL) -> Void)?
        var onError: (() -> Void)?
        let pull = ReaderPullObserver()
        var visit: ReadingVisit?
        var articleID: String? { visit?.id }
        var next: String?
        var reduceMotion = false
        private var cover: UIView?
        var styleInputs: StyleInputs?
        var style: ReaderTemplate.Style?

        var readyFallback: Task<Void, Never>?
        private var finished = false
        private var tappedHighlight: String?
        private var paintID = UUID()
        private var highlightPaintTask: Task<Void, Never>?
        private var hasPaintedHighlights = false
        private var renderedStyle: ReaderTemplate.Style?
        private var renderedNext: String?
        var requestedArticle: Article?
        var pendingPassage: PassageAnchor?
        private var renderedArticle: Article?
        private var bodyUpdate = UUID()
        #if DEBUG && targetEnvironment(simulator)
        private var diagnosticID = UUID()
        #endif
        private var documentURL: URL?
        private var document = Data()
        private var allowDocumentLoad = false
        private var navigation: WKNavigation?

        func applyStyle(
            theme: PaperTheme, textSize: Int, typeSize: DynamicTypeSize, font: ReaderFont,
            lineSpacing: Int, column: ReaderColumn, to view: WKWebView
        ) -> (style: ReaderTemplate.Style, changed: Bool) {
            let clampedTextSize = min(32, max(14, textSize))
            let inputs = StyleInputs(
                readerBackground: theme.readerBackground, ink: theme.ink, accent: theme.accent,
                signal: theme.signal, muted: theme.muted, line: theme.line, isDark: theme.isDark,
                textSize: clampedTextSize, typeSize: typeSize, font: font, lineSpacing: lineSpacing, column: column
            )
            if styleInputs == inputs, let cached = style {
                return (cached, false)
            }
            styleInputs = inputs
            let palette = UIColor(theme.readerBackground)
            view.backgroundColor = palette
            view.scrollView.backgroundColor = palette
            view.scrollView.indicatorStyle = theme.isDark ? .white : .black
            let updated = ReaderTemplate.Style(
                theme: theme,
                fontSize: ReaderTemplate.fontSize(for: CGFloat(clampedTextSize), typeSize: typeSize),
                font: font, lineSpacing: lineSpacing, column: column
            )
            let changed = style != updated
            style = updated
            return (updated, changed)
        }

        func teardown(in view: WKWebView) {
            pull.detach(from: view)
            pull.onPull = nil
            pull.advance = nil
            visit?.flush()
            visit = nil
            readyFallback?.cancel()
            readyFallback = nil
            cancelHighlightPaint()
            pendingPassage = nil
            clearCover()
            document = Data()
            documentURL = nil
            navigation = nil
            finished = false
            openLink = nil
            onError = nil
            addHighlight = nil
            removeHighlight = nil
            highlightError = nil
            onTestState = nil
            view.navigationDelegate = nil
            view.uiDelegate = nil
            (view as? SelectionWebView)?.highlightSelection = nil
            view.configuration.userContentController.removeScriptMessageHandler(forName: "readerHighlights",
                                                                                contentWorld: Self.world)
        }

        private func clearCover() {
            cover?.removeFromSuperview()
            cover = nil
        }

        func render(_ html: String, style: ReaderTemplate.Style, next: String? = nil, in view: WKWebView) {
            if cover == nil {
                let snapshot = documentURL != nil ? view.snapshotView(afterScreenUpdates: false) : nil
                if let placeholder = snapshot ?? (pendingPassage != nil ? UIView() : nil) {
                    placeholder.backgroundColor = view.backgroundColor
                    placeholder.frame = view.bounds
                    placeholder.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    placeholder.accessibilityElementsHidden = true
                    view.addSubview(placeholder)
                    cover = placeholder
                }
            }
            readyFallback?.cancel()
            cancelHighlightPaint()
            finished = false
            hasPaintedHighlights = false
            pull.hasSelection = false
            pull.showingEditMenu = false
            tappedHighlight = nil
            (view as? SelectionWebView)?.hasPassageSelection = false
            highlightMenu?.dismissMenu()
            renderedStyle = style
            renderedNext = next
            self.next = next
            renderedArticle = requestedArticle
            let url = URL(string: "\(ReaderTemplate.origin)/\(UUID().uuidString)")!
            document = Data(html.utf8)
            documentURL = url
            allowDocumentLoad = true
            navigation = view.load(URLRequest(url: url))
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            let url = action.request.url
            if allowDocumentLoad, url == documentURL, action.navigationType == .other,
               action.targetFrame?.isMainFrame == true {
                allowDocumentLoad = false
                return .allow
            }
            if action.navigationType == .linkActivated, let link = url?.readerLink {
                openLink?(link)
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard self.navigation === navigation, !finished else { return }
            // WebKit can finish navigation before the reader restores its position.
            // Only uncover here if the script fails to send its ready message.
            readyFallback = Task { [weak self, weak webView] in
                do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                guard let webView else { return }
                self?.ready(in: webView)
            }
        }

        private func ready(in view: WKWebView) {
            guard !finished else { return }
            readyFallback?.cancel()
            readyFallback = nil
            finished = true
            visit?.begin()
            updateStyle(in: view)
            if requestedArticle != nil, !updateBody(in: view) { paintHighlights(in: view) }
            updateFooter(in: view)
            if pendingPassage == nil { uncover() }
        }

        private func uncover() {
            Diagnostics.visible(articleID)
            guard let snapshot = cover else { return }
            cover = nil
            if reduceMotion {
                snapshot.removeFromSuperview()
            } else {
                UIView.animate(withDuration: 0.16) { snapshot.alpha = 0 } completion: { _ in
                    snapshot.removeFromSuperview()
                }
            }
        }

        // A feed/full switch keeps this document, the scroll view and the reading visit.
        func updateBody(in view: WKWebView) -> Bool {
            guard finished, let url = documentURL, let article = requestedArticle,
                  renderedArticle?.fullText != article.fullText || renderedArticle?.content != article.content
            else { return false }
            renderedArticle = article
            let request = UUID()
            bodyUpdate = request
            cancelHighlightPaint()
            tappedHighlight = nil
            highlightMenu?.dismissMenu()
            view.callAsyncJavaScript(
                "if (location.href === page) await paperAppearance.replaceBody(html, source, metadata);",
                arguments: ["page": url.absoluteString, "html": ReaderTemplate.body(article),
                            "source": ReaderTemplate.passageSource(article), "metadata": ReaderTemplate.metadata(article)],
                in: nil, in: Self.world
            ) { [weak self, weak view] result in
                guard let self, let view, self.documentURL == url, self.bodyUpdate == request else { return }
                if case .failure = result { self.onError?(); return }
                self.paintHighlights(in: view)
            }
            return true
        }

        func updateFooter(in view: WKWebView) {
            guard finished, let url = documentURL, renderedNext != next else { return }
            renderedNext = next
            view.callAsyncJavaScript(
                "if (location.href === page) document.querySelector('main > footer').textContent = title;",
                arguments: ["page": url.absoluteString, "title": next.map { "Next: " + $0 } ?? ""],
                in: nil, in: Self.world, completionHandler: nil
            )
        }

        func updateStyle(in view: WKWebView) {
            guard finished, let url = documentURL, let style, renderedStyle != style else { return }
            renderedStyle = style
            view.callAsyncJavaScript(
                "if (location.href === page) await paperAppearance.apply(root, main);",
                arguments: ["page": url.absoluteString, "root": style.root, "main": style.main], in: nil, in: Self.world
            ) { [weak self, weak view] result in
                guard let self, self.documentURL == url, self.style == style else { return }
                if case .failure = result { self.onError?() }
                #if DEBUG && targetEnvironment(simulator)
                if let view { self.readTestState(in: view, url: url) }
                #endif
            }
        }

        func cancelHighlightPaint() {
            highlightPaintTask?.cancel()
            highlightPaintTask = nil
            paintID = UUID()
        }

        func paintHighlights(in view: WKWebView) {
            guard finished, let url = documentURL else { return }
            cancelHighlightPaint()
            if highlights.isEmpty, !hasPaintedHighlights, pendingPassage == nil {
                #if DEBUG && targetEnvironment(simulator)
                readTestState(in: view, url: url)
                #endif
                return
            }
            let request = UUID()
            paintID = request
            let current = highlights
            let target = pendingPassage
            let expectedPainted = !current.isEmpty
            highlightPaintTask = Task { [weak self, weak view] in
                let payload = await Self.encodeHighlights(current, passage: target)
                guard !Task.isCancelled, let self, let view, self.documentURL == url, self.paintID == request else { return }
                self.highlightPaintTask = nil
                guard let payload else {
                    self.uncover()
                    return
                }
                self.applyHighlights(payload, expectedPainted: expectedPainted, in: view, url: url, request: request)
            }
        }

        @concurrent nonisolated
        private static func encodeHighlights(_ items: [ReaderHighlight], passage: PassageAnchor?) async
        -> (items: String, passage: String?)? {
            let encoder = JSONEncoder()
            guard !Task.isCancelled, let data = try? encoder.encode(items) else { return nil }
            let anchor = passage.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
            return (String(decoding: data, as: UTF8.self), anchor)
        }

        private func applyHighlights(_ payload: (items: String, passage: String?), expectedPainted: Bool,
                                     in view: WKWebView, url: URL, request: UUID) {
            var arguments = ["page": url.absoluteString, "items": payload.items]
            var script = "if (location.href !== page) return null; return paperHighlights.render(JSON.parse(items));"
            if let passage = payload.passage {
                arguments["passage"] = passage
                script = """
                    if (location.href !== page) return false;
                    paperHighlights.render(JSON.parse(items));
                    return paperHighlights.reveal(JSON.parse(passage));
                    """
            }
            view.callAsyncJavaScript(
                script, arguments: arguments, in: nil, in: Self.world
            ) { [weak self, weak view] result in
                guard let self, self.documentURL == url, self.paintID == request else { return }
                switch result {
                case .success:
                    self.hasPaintedHighlights = expectedPainted
                case .failure:
                    self.highlightError?("Paper couldn't display highlights in this article.")
                }
                if payload.passage != nil {
                    if case let .success(value as Bool) = result, value { self.pendingPassage = nil }
                    self.uncover()
                }
                #if DEBUG && targetEnvironment(simulator)
                if let view { self.readTestState(in: view, url: url) }
                #endif
            }
        }

        func highlightSelection(in view: WKWebView) {
            guard finished, let url = documentURL else { return }
            view.callAsyncJavaScript(
                "return location.href === page ? paperHighlights.takeSelection() : null;",
                arguments: ["page": url.absoluteString], in: nil, in: Self.world
            ) { [weak self] result in
                guard let self, self.documentURL == url else { return }
                switch result {
                case let .success(value as String):
                    guard let anchor = try? self.decoder.decode(PassageAnchor.self, from: Data(value.utf8)),
                          anchor.quote.exact.utf16.count <= 32_000 else {
                        self.highlightError?("Select a passage of up to 32,000 characters.")
                        return
                    }
                    self.addHighlight?(anchor)
                default:
                    self.highlightError?("Select some article text to highlight.")
                }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url == documentURL,
                  let webView = message.webView,
                  let body = message.body as? [String: Any] else { return }
            if body["kind"] as? String == "ready" {
                ready(in: webView)
                return
            }
            guard let view = webView as? SelectionWebView else { return }
            switch body["kind"] as? String {
            case "position":
                if let value = body["value"] as? Double, value.isFinite {
                    visit?.scroll(to: value)
                }
            case "selection":
                view.hasPassageSelection = body["available"] as? Bool == true
                pull.hasSelection = body["selected"] as? Bool == true
                #if DEBUG && targetEnvironment(simulator)
                if finished, let url = documentURL { readTestState(in: view, url: url) }
                #endif
            case "firstHighlight":
                guard let id = body["id"] as? String,
                      let highlight = highlights.first(where: { $0.id == id }) else {
                    highlightError?("No highlighted passage was found in this version of the article.")
                    return
                }
                pendingPassage = highlight.anchor
                paintHighlights(in: view)
            case "tap":
                guard let id = body["id"] as? String, highlights.contains(where: { $0.id == id }),
                      let x = body["x"] as? Double, x.isFinite,
                      let y = body["y"] as? Double, y.isFinite else { return }
                let point = CGPoint(x: x, y: y)
                guard view.bounds.contains(point) else { return }
                tappedHighlight = id
                highlightMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
            #if DEBUG && targetEnvironment(simulator)
            case "scroll":
                if finished, let url = documentURL { readTestState(in: view, url: url) }
            #endif
            default:
                break
            }
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, willPresentMenuFor configuration: UIEditMenuConfiguration,
                                 animator: any UIEditMenuInteractionAnimating) {
            pull.showingEditMenu = true
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                                 animator: any UIEditMenuInteractionAnimating) {
            pull.showingEditMenu = false
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                                 suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let tappedHighlight, let item = highlights.first(where: { $0.id == tappedHighlight }) else { return nil }
            let copy = UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = item.anchor.quote.exact
            }
            let remove = UIAction(title: "Remove", image: UIImage(systemName: "trash"), attributes: .destructive) {
                [weak self] _ in self?.removeHighlight?(tappedHighlight)
            }
            return UIMenu(children: [copy, remove])
        }

        #if DEBUG && targetEnvironment(simulator)
        private func readTestState(in view: WKWebView, url: URL) {
            guard PaperAPI.hasSimulatorFixtures else { return }
            let request = UUID()
            diagnosticID = request
            view.callAsyncJavaScript(
                """
                await document.fonts.ready;
                const font = getComputedStyle(document.querySelector("main"));
                const paragraph = document.querySelector("article > p:nth-of-type(2)");
                const range = document.createRange();
                const word = paragraph?.firstChild;
                if (word?.nodeType === Node.TEXT_NODE) {
                    const target = word.textContent.match(/[A-Za-z]{5,}/);
                    const start = target?.index ?? 0;
                    range.setStart(word, start);
                    range.setEnd(word, start + (target?.[0].length ?? Math.min(3, word.length)));
                }
                const rect = range.getBoundingClientRect();
                const loaded = [...document.fonts].some(face =>
                    face.family.replaceAll(/['"]/g, "") === font.fontFamily.split(",")[0].replaceAll(/['"]/g, "") &&
                    face.status === "loaded");
                const paragraphs = [...document.querySelectorAll("article p")];
                const visible = paragraphs.findIndex(p => {
                    const bounds = p.getBoundingClientRect();
                    return bounds.bottom > 0 && bounds.top < innerHeight;
                });
                const top = paragraphs[visible]?.getBoundingClientRect().top ?? -1;
                const marked = document.querySelector("#fixture-highlight-start")?.firstChild;
                if (marked?.nodeType === Node.TEXT_NODE) {
                    range.setStart(marked, 0);
                    range.setEnd(marked, 3);
                }
                const mark = range.getBoundingClientRect();
                const targetBounds = document.querySelector("#fixture-highlight-target")?.getBoundingClientRect();
                const targetVisible = Boolean(targetBounds && targetBounds.top >= 0 && targetBounds.top < innerHeight);
                return [font.fontSize, font.fontFamily, CSS.highlights.get("paper-passages")?.size ?? 0,
                        rect.x + rect.width / 2, rect.y + rect.height / 2, loaded, location.pathname,
                        font.getPropertyValue("--reader-line").trim(), visible, top, scrollY,
                        mark.x + mark.width / 2, mark.y + mark.height / 2, font.width,
                        targetVisible, innerWidth, hasPassageSelection,
                        font.getPropertyValue("--reader-percent").trim()].join(" | ");
                """,
                arguments: ["hasPassageSelection": (view as? SelectionWebView)?.hasPassageSelection == true],
                in: nil, in: Self.world
            ) { [weak self] result in
                if self?.documentURL == url, self?.diagnosticID == request, case let .success(value as String) = result {
                    self?.onTestState?(value)
                }
            }
        }
        #endif

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            if self.navigation === navigation { failLoad() }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            if self.navigation === navigation { failLoad() }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            failLoad()
        }

        private func failLoad() {
            readyFallback?.cancel()
            readyFallback = nil
            cancelHighlightPaint()
            pendingPassage = nil
            finished = false
            clearCover()
            onError?()
        }

        func webView(
            _ webView: WKWebView, contextMenuConfigurationFor elementInfo: WKContextMenuElementInfo
        ) async -> UIContextMenuConfiguration? {
            nil
        }

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            guard let url = task.request.url else {
                task.didFailWithError(URLError(.badURL))
                return
            }
            if url == documentURL {
                serve(document, mime: "text/html", encoding: "utf-8", url: url, task: task)
                return
            }

            let file = url.lastPathComponent
            guard url.absoluteString == "\(ReaderTemplate.origin)/\(file)", ReaderTemplate.fontFiles.contains(file) else {
                task.didFailWithError(URLError(.resourceUnavailable))
                return
            }
            let cacheKey = file as NSString
            if let cached = Self.fontCache.object(forKey: cacheKey) {
                serve(cached as Data, mime: "font/woff2", encoding: nil, url: url, task: task)
                return
            }
            guard let resource = Bundle.main.url(forResource: file, withExtension: nil),
                  let data = try? Data(contentsOf: resource) else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            Self.fontCache.setObject(data as NSData, forKey: cacheKey, cost: data.count)
            serve(data, mime: "font/woff2", encoding: nil, url: url, task: task)
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

        private func serve(_ data: Data, mime: String, encoding: String?, url: URL, task: any WKURLSchemeTask) {
            task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count,
                                        textEncodingName: encoding))
            task.didReceive(data)
            task.didFinish()
        }
    }
}
