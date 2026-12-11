import SwiftUI
import WebKit

struct ReaderWebView: UIViewRepresentable {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let article: Article
    let preferences: ReadingPreferences
    let openLink: (URL) -> Void
    let onError: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: ReaderTemplate.scheme)
        configuration.allowsInlineMediaPlayback = true

        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.allowsLinkPreview = false
        view.scrollView.topEdgeEffect.style = .hard
        view.scrollView.bottomEdgeEffect.style = .hard
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.accessibilityIdentifier = "article-web-view"
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.openLink = openLink
        coordinator.onError = onError
        let palette = UIColor(theme.readerBackground)
        let fontSize = ReaderTemplate.fontSize(for: preferences.baseSize, typeSize: typeSize)
        let lineHeight = preferences.lineHeight
        let measure = preferences.measure
        guard coordinator.palette != palette || coordinator.fontSize != fontSize ||
              coordinator.lineHeight != lineHeight || coordinator.measure != measure else { return }
        coordinator.palette = palette
        coordinator.fontSize = fontSize
        coordinator.lineHeight = lineHeight
        coordinator.measure = measure
        view.backgroundColor = palette
        view.scrollView.backgroundColor = palette
        view.scrollView.indicatorStyle = theme.isDark ? .white : .black
        coordinator.render(
            ReaderTemplate.render(article, theme: theme, fontSize: fontSize, lineHeight: lineHeight, measure: measure), in: view
        )
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKURLSchemeHandler {
        var openLink: ((URL) -> Void)?
        var onError: (() -> Void)?
        var palette: UIColor?
        var fontSize: CGFloat?
        var lineHeight: Double?
        var measure: Int?

        private var documentURL: URL?
        private var document = Data()
        private var allowDocumentLoad = false
        private var navigation: WKNavigation?
        private var scrollOffset: CGPoint?

        func render(_ html: String, in view: WKWebView) {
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
            guard self.navigation === navigation, let scrollOffset else { return }
            self.scrollOffset = nil
            let scroll = webView.scrollView
            let bottom = max(-scroll.adjustedContentInset.top,
                             scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            scroll.setContentOffset(CGPoint(x: 0, y: min(scrollOffset.y, bottom)), animated: false)
        }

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

            let font: (name: String, ext: String, mime: String)
            switch url {
            case ReaderTemplate.literataURL: font = ("Literata", "ttf", "font/ttf")
            case ReaderTemplate.literataItalicURL: font = ("Literata-Italic", "ttf", "font/ttf")
            case ReaderTemplate.interURL: font = ("Inter-Regular", "otf", "font/otf")
            default:
                task.didFailWithError(URLError(.resourceUnavailable))
                return
            }
            guard let resource = Bundle.main.url(forResource: font.name, withExtension: font.ext),
                  let data = try? Data(contentsOf: resource) else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            serve(data, mime: font.mime, encoding: nil, url: url, task: task)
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
