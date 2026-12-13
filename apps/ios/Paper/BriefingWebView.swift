import SwiftUI
import WebKit

struct BriefingWebView: UIViewRepresentable {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("readerTextSize") private var textSize = 19

    let document: BriefingDocument
    let settings: ReadingSettings
    let offline: Bool
    let openLink: @MainActor (URL) -> Void
    let onError: () -> Void

    @MainActor
    final class Coordinator {
        let reader = ReaderWebView.Coordinator()
        var document: BriefingDocument?
        var offline: Bool?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let reader = context.coordinator.reader
        let config = ReaderWebView.configuration(coordinator: reader, scripts: ["ReaderAppearance"])
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.allowsLinkPreview = false
        view.navigationDelegate = reader
        view.uiDelegate = reader
        view.scrollView.topEdgeEffect.style = .hard
        view.scrollView.bottomEdgeEffect.style = .hard
        view.accessibilityIdentifier = "briefing-web-view"
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        let reader = coordinator.reader
        let open = openLink
        reader.openLink = { [weak coordinator] url in
            // Let WebKit cancel the link navigation before this reader leaves the detail column.
            DispatchQueue.main.async {
                guard coordinator?.document != nil else { return }
                open(url)
            }
        }
        reader.onError = onError
        reader.reduceMotion = reduceMotion
        view.backgroundColor = UIColor(theme.readerBackground)
        view.scrollView.backgroundColor = UIColor(theme.readerBackground)
        view.scrollView.indicatorStyle = theme.isDark ? .white : .black
        let style = ReaderTemplate.Style(
            theme: theme,
            fontSize: ReaderTemplate.fontSize(for: CGFloat(min(32, max(14, textSize))), typeSize: typeSize),
            font: settings.font, lineSpacing: settings.lineSpacing, column: settings.column
        )
        reader.style = style
        if coordinator.document != document || coordinator.offline != offline {
            coordinator.document = document
            coordinator.offline = offline
            reader.render(ReaderTemplate.render(document, style: style, offline: offline), style: style, in: view)
        } else {
            reader.updateStyle(in: view)
        }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.document = nil
        coordinator.reader.readyFallback?.cancel()
        view.configuration.userContentController.removeScriptMessageHandler(
            forName: "readerHighlights", contentWorld: ReaderWebView.Coordinator.world
        )
    }
}
