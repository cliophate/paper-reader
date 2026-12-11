import SwiftUI
import WebKit

struct ReaderWebView: UIViewRepresentable {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let article: Article
    @AppStorage("readerTextSize") private var textSize = 19
    let settings: ReadingSettings
    let highlights: [ReaderHighlight]
    let addHighlight: (PassageAnchor) -> Void
    let removeHighlight: (String) -> Void
    let highlightError: (String) -> Void
    let onTestState: (String) -> Void
    let openLink: (URL) -> Void
    let onError: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: ReaderTemplate.scheme)
        configuration.allowsInlineMediaPlayback = true
        let controller = configuration.userContentController
        for name in ["ReaderPassage", "ReaderHighlights"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "js"),
               let source = try? String(contentsOf: url, encoding: .utf8) {
                controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd,
                                                      forMainFrameOnly: true, in: Coordinator.world))
            }
        }
        controller.add(context.coordinator, contentWorld: Coordinator.world, name: "readerHighlights")

        let view = SelectionWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.allowsLinkPreview = false
        view.scrollView.topEdgeEffect.style = .hard
        view.scrollView.bottomEdgeEffect.style = .hard
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.highlightSelection = { [weak view, weak coordinator = context.coordinator] in
            guard let view else { return }
            coordinator?.highlightSelection(in: view)
        }
        let removeMenu = UIEditMenuInteraction(delegate: context.coordinator)
        view.addInteraction(removeMenu)
        context.coordinator.removeMenu = removeMenu
        view.accessibilityIdentifier = "article-web-view"
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.openLink = openLink
        coordinator.onError = onError
        coordinator.addHighlight = addHighlight
        coordinator.removeHighlight = removeHighlight
        coordinator.highlightError = highlightError
        coordinator.onTestState = onTestState
        let highlightsChanged = coordinator.highlights != highlights
        coordinator.highlights = highlights
        let palette = UIColor(theme.readerBackground)
        let typography = Typography(
            size: ReaderTemplate.fontSize(for: CGFloat(min(32, max(14, textSize))), typeSize: typeSize),
            font: settings.font, lineSpacing: settings.lineSpacing, column: settings.column
        )
        guard coordinator.palette != palette || coordinator.typography != typography else {
            if highlightsChanged { coordinator.paintHighlights(in: view) }
            return
        }
        coordinator.palette = palette
        coordinator.typography = typography
        view.backgroundColor = palette
        view.scrollView.backgroundColor = palette
        view.scrollView.indicatorStyle = theme.isDark ? .white : .black
        coordinator.render(
            ReaderTemplate.render(article, theme: theme, fontSize: typography.size, font: typography.font,
                                  lineSpacing: typography.lineSpacing, column: typography.column), in: view
        )
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "readerHighlights",
                                                                            contentWorld: Coordinator.world)
    }

    private final class SelectionWebView: WKWebView {
        var highlightSelection: (() -> Void)?
        var hasPassageSelection = false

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

    struct Typography: Equatable {
        let size: CGFloat
        let font: ReaderFont
        let lineSpacing: Int
        let column: ReaderColumn
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKURLSchemeHandler,
                             WKScriptMessageHandler, @MainActor UIEditMenuInteractionDelegate {
        static let world = WKContentWorld.world(name: "Paper reader highlights")

        var highlights: [ReaderHighlight] = []
        var addHighlight: ((PassageAnchor) -> Void)?
        var removeHighlight: ((String) -> Void)?
        var highlightError: ((String) -> Void)?
        var onTestState: ((String) -> Void)?
        weak var removeMenu: UIEditMenuInteraction?
        var openLink: ((URL) -> Void)?
        var onError: (() -> Void)?
        var palette: UIColor?
        var typography: Typography?

        private var finished = false
        private var tappedHighlight: String?
        private var paintID = UUID()
        private var documentURL: URL?
        private var document = Data()
        private var allowDocumentLoad = false
        private var navigation: WKNavigation?
        private var scrollOffset: CGPoint?

        func render(_ html: String, in view: WKWebView) {
            finished = false
            tappedHighlight = nil
            (view as? SelectionWebView)?.hasPassageSelection = false
            removeMenu?.dismissMenu()
            if documentURL != nil, scrollOffset == nil { scrollOffset = view.scrollView.contentOffset }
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
            guard self.navigation === navigation else { return }
            finished = true
            paintHighlights(in: webView)
            guard let scrollOffset else { return }
            self.scrollOffset = nil
            let scroll = webView.scrollView
            let bottom = max(-scroll.adjustedContentInset.top,
                             scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            scroll.setContentOffset(CGPoint(x: 0, y: min(scrollOffset.y, bottom)), animated: false)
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
                if let view, PaperAPI.simulatorFixtures != nil, case let .success(count as Int) = result {
                    self.readTestState(in: view, url: url, count: count, request: request)
                }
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
            case "selection":
                view.hasPassageSelection = body["available"] as? Bool == true
            case "tap":
                guard let id = body["id"] as? String, highlights.contains(where: { $0.id == id }),
                      let x = body["x"] as? Double, x.isFinite,
                      let y = body["y"] as? Double, y.isFinite else { return }
                let point = CGPoint(x: x, y: y)
                guard view.bounds.contains(point) else { return }
                tappedHighlight = id
                removeMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
            default:
                break
            }
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                                 suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let tappedHighlight else { return nil }
            let remove = UIAction(title: "Remove", image: UIImage(systemName: "trash"), attributes: .destructive) {
                [weak self] _ in self?.removeHighlight?(tappedHighlight)
            }
            return UIMenu(children: [remove])
        }

        #if DEBUG && targetEnvironment(simulator)
        private func readTestState(in view: WKWebView, url: URL, count: Int, request: UUID) {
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
                return [font.fontSize, font.fontFamily, count, rect.x + rect.width / 2,
                        rect.y + rect.height / 2, loaded].join(" | ");
                """,
                arguments: ["count": count], in: nil, in: Self.world
            ) { [weak self] result in
                if self?.documentURL == url, self?.paintID == request, case let .success(value as String) = result {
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
