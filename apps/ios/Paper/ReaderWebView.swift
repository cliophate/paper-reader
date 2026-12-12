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
    let controls: ReaderControls
    let stepBack: @MainActor () -> Bool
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

    func makeCoordinator() -> Coordinator { Coordinator(controls: controls) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: ReaderTemplate.scheme)
        configuration.allowsInlineMediaPlayback = true
        let controller = configuration.userContentController
        for name in ["ReaderPassage", "ReaderHighlights", "ReaderAppearance"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "js"),
               let source = try? String(contentsOf: url, encoding: .utf8) {
                controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd,
                                                      forMainFrameOnly: true, in: Coordinator.world))
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        if PaperAPI.simulatorFixtures != nil {
            controller.addUserScript(WKUserScript(source: """
                (() => {
                    for (const type of ["keydown", "keyup"]) {
                        addEventListener(type, event => {
                            if (!event.isTrusted || event.key !== "Escape") return;
                            webkit.messageHandlers.readerHighlights.postMessage({kind: "escape", type});
                        }, true);
                    }
                    let timer;
                    addEventListener("scroll", () => {
                        clearTimeout(timer);
                        timer = setTimeout(() => webkit.messageHandlers.readerHighlights.postMessage({kind: "scroll"}), 80);
                    }, { passive: true });
                })();
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Coordinator.world))
        }
        #endif
        controller.add(context.coordinator, contentWorld: Coordinator.world, name: "readerHighlights")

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

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        controls.webView = view
        controls.articleID = article.summary.id
        controls.originalURL = article.originalURL
        (view as? SelectionWebView)?.onEscape = { [controls, stepBack] key in
            controls.forwardEscape(key.keyCode, modifiers: key.modifierFlags, back: stepBack)
        }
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
        let palette = UIColor(theme.readerBackground)
        let style = ReaderTemplate.Style(
            theme: theme,
            fontSize: ReaderTemplate.fontSize(for: CGFloat(min(32, max(14, textSize))), typeSize: typeSize),
            font: font, lineSpacing: lineSpacing, column: column
        )
        view.backgroundColor = palette
        view.scrollView.backgroundColor = palette
        view.scrollView.indicatorStyle = theme.isDark ? .white : .black
        let styleChanged = coordinator.style != style
        coordinator.style = style
        coordinator.requestedArticle = article
        if coordinator.articleID != article.summary.id {
            coordinator.visit?.flush()
            coordinator.visit = ReadingVisit(id: article.summary.id, position: position, store: store)
            let html = ReaderTemplate.render(article, style: style, offline: offline, position: position, next: next?.headline)
            coordinator.render(html, style: style, in: view)
        } else {
            if footerChanged { coordinator.updateFooter(in: view) }
            if styleChanged { coordinator.updateStyle(in: view) }
            if !coordinator.updateBody(in: view), highlightsChanged { coordinator.paintHighlights(in: view) }
        }
        if scenePhase != .active { coordinator.visit?.flush() }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        (view as? SelectionWebView)?.onEscape = nil
        if coordinator.controls.webView === view { coordinator.resetEditing() }
        coordinator.visit?.flush()
        coordinator.readyFallback?.cancel()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "readerHighlights",
                                                                            contentWorld: Coordinator.world)
    }

    private final class SelectionWebView: WKWebView {
        var highlightSelection: (() -> Void)?
        var onEscape: ((UIKey) -> Bool)?
        private var handledPress: UIPress?

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            #if DEBUG && targetEnvironment(simulator)
            for press in presses {
                ReaderEscapeTrace.record("SelectionWebView.pressesBegan key=\(String(describing: press.key?.keyCode)) " +
                                         "modifiers=\(press.key?.modifierFlags.rawValue ?? 0) count=\(presses.count) " +
                                         "handler=\(onEscape != nil) firstResponder=\(isFirstResponder)")
            }
            #endif
            guard presses.count == 1, let press = presses.first, let key = press.key,
                  onEscape?(key) == true else {
                #if DEBUG && targetEnvironment(simulator)
                ReaderEscapeTrace.record("SelectionWebView.pressesBegan forwarded to super")
                #endif
                super.pressesBegan(presses, with: event)
                return
            }
            #if DEBUG && targetEnvironment(simulator)
            ReaderEscapeTrace.record("SelectionWebView.pressesBegan handled Escape")
            #endif
            handledPress = press
        }

        // Consume only the release paired with the Escape we handled, even
        // if the list has already regained focus or a sheet has appeared.
        private func remaining(_ presses: Set<UIPress>) -> Set<UIPress> {
            guard let handledPress, presses.contains(handledPress) else { return presses }
            self.handledPress = nil
            return presses.subtracting([handledPress])
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = remaining(presses)
            #if DEBUG && targetEnvironment(simulator)
            if presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) {
                ReaderEscapeTrace.record("SelectionWebView.pressesEnded Escape remaining=\(rest.count)")
            }
            #endif
            if !rest.isEmpty { super.pressesEnded(rest, with: event) }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = remaining(presses)
            if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
        }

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
        static let world = WKContentWorld.world(name: "Paper reader highlights")

        var highlights: [ReaderHighlight] = []
        var addHighlight: ((PassageAnchor) -> Void)?
        var removeHighlight: ((String) -> Void)?
        var highlightError: ((String) -> Void)?
        var onTestState: ((String) -> Void)?
        weak var highlightMenu: UIEditMenuInteraction?
        var openLink: ((URL) -> Void)?
        var onError: (() -> Void)?
        let controls: ReaderControls
        let pull: ReaderPullObserver

        init(controls: ReaderControls) {
            self.controls = controls
            pull = ReaderPullObserver(controls: controls)
        }

        var visit: ReadingVisit?
        var articleID: String? { visit?.id }
        var next: String?
        var reduceMotion = false
        private var cover: UIView?
        var style: ReaderTemplate.Style?

        var readyFallback: Task<Void, Never>?
        private var finished = false
        private var tappedHighlight: String?
        private var paintID = UUID()
        private var renderedStyle: ReaderTemplate.Style?
        var requestedArticle: Article?
        private var renderedArticle: Article?
        private var bodyUpdate = UUID()
        #if DEBUG && targetEnvironment(simulator)
        private var diagnosticID = UUID()
        #endif
        private var documentURL: URL?
        private var document = Data()
        private var allowDocumentLoad = false
        private var navigation: WKNavigation?

        func render(_ html: String, style: ReaderTemplate.Style, in view: WKWebView) {
            if documentURL != nil, cover == nil, let snapshot = view.snapshotView(afterScreenUpdates: false) {
                snapshot.frame = view.bounds
                snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                snapshot.accessibilityElementsHidden = true
                view.addSubview(snapshot)
                cover = snapshot
            }
            readyFallback?.cancel()
            finished = false
            resetEditing()
            tappedHighlight = nil
            (view as? SelectionWebView)?.hasPassageSelection = false
            highlightMenu?.dismissMenu()
            renderedStyle = style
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
            if !updateBody(in: view) { paintHighlights(in: view) }
            updateFooter(in: view)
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
            guard finished, let url = documentURL else { return }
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

        func paintHighlights(in view: WKWebView) {
            guard finished, let url = documentURL,
                  let data = try? JSONEncoder().encode(highlights),
                  let items = String(data: data, encoding: .utf8) else { return }
            let request = UUID()
            paintID = request
            view.callAsyncJavaScript(
                "if (location.href !== page) return null; return paperHighlights.render(JSON.parse(items));",
                arguments: ["page": url.absoluteString, "items": items], in: nil, in: Self.world
            ) { [weak self, weak view] result in
                guard let self, self.documentURL == url, self.paintID == request else { return }
                if case .failure = result {
                    self.highlightError?("Paper couldn't display highlights in this article.")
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
                    guard let anchor = try? JSONDecoder().decode(PassageAnchor.self, from: Data(value.utf8)),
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
                  let view = message.webView as? SelectionWebView,
                  let body = message.body as? [String: Any] else { return }
            switch body["kind"] as? String {
            case "ready":
                ready(in: view)
            case "position":
                if let value = body["value"] as? Double, value.isFinite {
                    visit?.scroll(to: value)
                }
            case "selection":
                view.hasPassageSelection = body["available"] as? Bool == true
                controls.hasSelection = body["selected"] as? Bool == true
            case "tap":
                guard let id = body["id"] as? String, highlights.contains(where: { $0.id == id }),
                      let x = body["x"] as? Double, x.isFinite,
                      let y = body["y"] as? Double, y.isFinite else { return }
                let point = CGPoint(x: x, y: y)
                guard view.bounds.contains(point) else { return }
                tappedHighlight = id
                highlightMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
            #if DEBUG && targetEnvironment(simulator)
            case "escape":
                ReaderEscapeTrace.record("WebKit DOM Escape \(body["type"] as? String ?? "unknown")")
            case "scroll":
                if finished, let url = documentURL { readTestState(in: view, url: url) }
            #endif
            default:
                break
            }
        }

        func resetEditing() {
            if controls.hasSelection { controls.hasSelection = false }
            if controls.showingEditMenu { controls.showingEditMenu = false }
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, willPresentMenuFor configuration: UIEditMenuConfiguration,
                                 animator: any UIEditMenuInteractionAnimating) {
            controls.showingEditMenu = true
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                                 animator: any UIEditMenuInteractionAnimating) {
            controls.showingEditMenu = false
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
            guard PaperAPI.simulatorFixtures != nil else { return }
            let request = UUID()
            diagnosticID = request
            view.callAsyncJavaScript(
                """
                await document.fonts.ready;
                const font = getComputedStyle(document.querySelector("main"));
                const paragraph = document.querySelector("article > p");
                const range = document.createRange();
                const word = paragraph?.firstChild;
                if (word?.nodeType === Node.TEXT_NODE) {
                    range.setStart(word, 0);
                    range.setEnd(word, Math.min(3, word.length));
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
                return [font.fontSize, font.fontFamily, CSS.highlights.get("paper-passages")?.size ?? 0,
                        rect.x + rect.width / 2, rect.y + rect.height / 2, loaded, location.pathname,
                        font.getPropertyValue("--reader-line").trim(), visible, top, scrollY,
                        mark.x + mark.width / 2, mark.y + mark.height / 2, font.width,
                        font.getPropertyValue("--reader-percent").trim()].join(" | ");
                """,
                arguments: [:], in: nil, in: Self.world
            ) { [weak self] result in
                if self?.documentURL == url, self?.diagnosticID == request, case let .success(value as String) = result {
                    self?.onTestState?(value)
                }
            }
        }
        #endif

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            if self.navigation === navigation { onError?() }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            if self.navigation === navigation { onError?() }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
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
            guard let resource = Bundle.main.url(forResource: file, withExtension: nil),
                  let data = try? Data(contentsOf: resource) else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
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
