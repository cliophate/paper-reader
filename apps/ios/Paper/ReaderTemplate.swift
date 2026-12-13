import SwiftUI
import UIKit

@MainActor
enum ReaderTemplate {
    static let scheme = "paper-reader"
    static let origin = "\(scheme)://local"
    static let fontFaces = Bundle.main.url(forResource: "ReaderFonts", withExtension: "css")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    static let fontFiles = Set(
        fontFaces.components(separatedBy: "url(\(origin)/").dropFirst().compactMap { $0.split(separator: ")").first.map(String.init) }
    )

    static func fontSize(for baseSize: CGFloat, typeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: baseSize, compatibleWith: traits)
    }

    struct Style: Equatable {
        let root: [String: String]
        let main: [String: String]

        @MainActor
        init(theme: PaperTheme, fontSize: CGFloat, font: ReaderFont, lineSpacing: Int, column: ReaderColumn) {
            root = [
                "--scheme": theme.isDark ? "dark" : "light",
                "--paper": hex(theme.readerBackground),
                "--ink": hex(theme.ink),
                "--accent": hex(theme.accent),
                "--accent-ink": hex(theme.accentInk),
                "--signal": hex(theme.signal),
                "--muted": hex(theme.muted),
                "--soft": hex(theme.soft),
                "--rule": hex(theme.line),
                "--body-ink": "color-mix(in srgb, var(--ink) 92%, var(--muted))",
                "--highlight-fill": theme.isDark ? "#4a3717" : "#edd182",
                "--highlight-ink": theme.isDark ? "#f5ebd1" : "#232019",
                "--reader-size": "\(fontSize + CGFloat(font.sizeAdjustment))px",
            ]
            main = [
                "--reader-font": font.cssFamily,
                "--reader-line": ReadingPreferences.lineHeightValue(lineSpacing),
                "--reader-percent": "\(column.percent)",
                "--reader-width": "\(column.pixels)px",
                "--reader-numerals": font == .alegreya ? "lining-nums" : "normal",
                "--reader-heading-scale": "\(fontSize / 19)",
            ]
        }
    }

    static func render(
        _ article: Article, theme: PaperTheme, fontSize: CGFloat = 19, font: ReaderFont = .literata,
        lineSpacing: Int = 17, column: ReaderColumn = .large
    ) -> String {
        render(article, style: Style(theme: theme, fontSize: fontSize, font: font, lineSpacing: lineSpacing, column: column))
    }

    static func metadata(_ article: Article) -> String {
        let date = article.summary.date.formatted(.dateTime.month(.abbreviated).day().year())
        return [article.author, date, "\(article.summary.readingMinutes) min read"]
            .filter { !$0.isEmpty }
            .map { "<span>\(escape($0))</span>" }
            .joined()
    }

    static func body(_ article: Article) -> String {
        article.contentHtml.isEmpty ? "<p>\(escape(article.summary.excerpt))</p>" : article.contentHtml
    }

    static func passageSource(_ article: Article) -> String {
        article.contentHtml.isEmpty ? "" : (article.fullText ? "full" : "feed")
    }

    static func render(_ article: Article, style: Style, offline: Bool = false,
                       position: Double = 0, next: String? = nil) -> String {
        let chips = article.labels.map { "<li>\(escape($0.title))</li>" }.joined()
        let labels = """
        <ul class="labels" aria-label="Article details">\(chips)<li hidden><button type="button" data-highlights></button></li></ul>
        """
        let footer = next.map { "Next: \(escape($0))" } ?? ""
        return render(title: article.summary.headline, edition: article.summary.feedTitle,
                      metadata: metadata(article), labels: labels, body: body(article),
                      lead: offline ? "" : leadImage(article.summary.imageURL),
                      baseURL: article.originalURL, source: passageSource(article), style: style,
                      offline: offline, position: position, footer: footer)
    }

    private static func leadImage(_ url: URL?) -> String {
        guard let url else { return "" }
        let source = escape(url.absoluteString)
        #if DEBUG && targetEnvironment(simulator)
        // The simulator supplies an inline illustration. Keep the fixture off the network
        // without allowing data URLs or a new image origin in the reader policy.
        if let chart = PaperAPI.simulatorFixtures?["lead:\(url.absoluteString)"] {
            return #"<div class="lead" data-src="\#(source)" hidden>\#(chart)</div>"#
        }
        #endif
        // The app script checks the parsed body before requesting the image.
        return #"<img class="lead" data-src="\#(source)" alt="" hidden>"#
    }

    static func render(_ briefing: BriefingDocument, style: Style, offline: Bool) -> String {
        render(title: briefing.title, edition: briefing.edition, metadata: "<span>\(escape(briefing.date))</span>",
               labels: "", body: briefing.body, baseURL: nil, source: "", style: style,
               offline: offline, position: 0, footer: "")
    }

    private static func render(title: String, edition: String, metadata: String, labels: String,
                               body: String, lead: String = "", baseURL: URL?, source: String, style: Style,
                               offline: Bool, position: Double, footer: String) -> String {
        let nonce = UUID().uuidString
        let base = baseURL.map { "<base href=\"\(escape($0.absoluteString))\">" } ?? ""
        let basePolicy = base.isEmpty ? "'none'" : "https: http:"
        let mediaPolicy = offline ? "'none'" : "https:"
        let passageBody = source.isEmpty ? "" : " data-passage-body=\"\(source)\""

        return """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; style-src 'nonce-\(nonce)'; img-src \(mediaPolicy); media-src \(mediaPolicy); font-src \(scheme):; base-uri \(basePolicy); form-action 'none'">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <meta name="referrer" content="no-referrer">
          <title>\(escape(title))</title>
          \(base)
          <style nonce="\(nonce)">
            \(fontFaces)
            :root {
              \(declarations(style.root))
              color-scheme: var(--scheme);
              font-size: var(--reader-size);
              overflow-anchor: none;
              font-synthesis: none;
              -webkit-text-size-adjust: 100%;
            }
            html { background: var(--paper); color: var(--ink); }
            body { margin: 0; }
            ::selection { background: var(--accent); color: var(--accent-ink); }
            main {
              \(declarations(style.main))
              margin-inline: auto;
              width: min(var(--reader-width), calc((100% - var(--reader-gutters)) * var(--reader-percent) / 100));
              padding: clamp(24px, 5vw, 56px) 0 64px;
              overflow-wrap: anywhere;
              font: 1rem/var(--reader-line) var(--reader-font);
              font-variant-numeric: var(--reader-numerals);
              --reader-gutters: 72px;
            }
            @media (max-width: 1180px) { main { --reader-gutters: 48px; } }
            @media (max-width: 1040px) { main { --reader-gutters: 40px; } }
            header { padding-bottom: 20px; margin-bottom: 24px; border-bottom: 1px solid var(--rule); }
            header h1 { font-size: clamp(1.47rem, calc(5.2vw * var(--reader-heading-scale)), 2.21rem); line-height: 1.17; letter-spacing: -.025em; margin: 8px 0 12px; }
            .feed, .metadata, .labels { font: max(13px, .68rem)/1.5 'Inter Variable', system-ui, sans-serif; color: var(--muted); }
            .feed { margin: 0; }
            .metadata, .labels { display: flex; flex-wrap: wrap; gap: 4px 12px; margin: 0; }
            .labels { list-style: none; padding: 0; margin-top: 12px; gap: 6px; }
            .labels:not(:has(> li:not([hidden]))) { display: none; }
            .labels li:not(:has(button)), .labels button {
              border: 1px solid var(--rule); border-radius: 1.5em; padding: 3px 10px;
            }
            .labels button { background: transparent; color: var(--ink); font: inherit; }
            .labels button:active { background: var(--soft); }
            main > .lead:not([hidden]) { display: block; width: 100%; height: auto; margin-bottom: 1em; border-radius: 8px; overflow: hidden; }
            article img { border-radius: 8px; }
            article { color: var(--body-ink); }
            main > footer {
              margin-top: 2rem;
              padding-top: 1rem;
              border-top: 1px solid var(--rule);
              font: .8rem/1.5 'Inter Variable', system-ui, sans-serif;
              color: var(--muted);
            }
            main > footer:empty { display: none; }
            body > button.paper-note {
              position: absolute; width: 20px; height: 24px; padding: 0; border: 0;
              background: transparent; -webkit-user-select: none;
            }
            body > button.paper-note::after {
              content: ""; display: block; width: 9px; height: 9px; margin: auto;
              border-radius: 50% 50% 50% 0; background: var(--accent);
            }
            ::highlight(paper-passages), ::highlight(paper-pencil) {
              background-color: var(--highlight-fill);
              color: var(--highlight-ink);
            }
            article p { margin: 0 0 1em; }
            article :is(h1, h2, h3, h4, h5, h6) {
              color: var(--ink);
              line-height: 1.25;
              margin: 1.3em 0 .45em;
            }
            article :is(h1, h2) { font-size: 1.25em; }
            article h3 { font-size: 1.1em; }
            article :is(h4, h5, h6) { font-size: 1em; }
            a { color: var(--signal); text-underline-offset: .15em; }
            figure, blockquote { margin-inline: 0; }
            blockquote { border-inline-start: 2px solid var(--rule); padding-inline-start: 1em; color: var(--muted); }
            figcaption { font-size: .82em; color: var(--muted); }
            img, video, audio, svg { max-width: 100%; }
            img, video { height: auto; }
            pre, table { display: block; max-width: 100%; overflow-x: auto; }
            pre, code { background: var(--soft); border: 1px solid var(--rule); border-radius: 6px; }
            pre { padding: .8em 1em; }
            code { font-size: .85em; padding: .1em .3em; }
            pre code { background: none; border: 0; padding: 0; }
            table { border-collapse: collapse; }
            th, td { overflow-wrap: normal; padding: .45em .7em; border-bottom: 1px solid var(--rule); text-align: start; }
            hr { border: 0; border-top: 1px solid var(--rule); }
          </style>
        </head>
        <body>
          <main data-position="\(position)">
            <header>
              <p class="feed">\(escape(edition))</p>
              <h1>\(escape(title))</h1>
              <p class="metadata">\(metadata)</p>
              \(labels)
            </header>
            \(lead)
            <article\(passageBody)>\(body)</article>
            <footer>\(footer)</footer>
          </main>
        </body>
        </html>
        """
    }

    private static func declarations(_ properties: [String: String]) -> String {
        properties.sorted(by: { $0.key < $1.key }).map { "\($0.key): \($0.value);" }.joined(separator: "\n              ")
    }

    static func escape(_ text: String) -> String {
        guard text.utf8.contains(where: {
            $0 == 38 || $0 == 60 || $0 == 62 || $0 == 34 || $0 == 39
        }) else { return text }
        var escaped = ""
        escaped.reserveCapacity(text.utf8.count + 8)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": escaped.append("&amp;")
            case "<": escaped.append("&lt;")
            case ">": escaped.append("&gt;")
            case "\"": escaped.append("&quot;")
            case "'": escaped.append("&#39;")
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }

    private static func hex(_ color: Color) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "#%02x%02x%02x", Int((red * 255).rounded()),
                      Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }
}
