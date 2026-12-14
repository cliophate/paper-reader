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
                "--highlight-fill": hex(theme.highlightFill),
                "--highlight-ink": theme.isBlack ? "#fff3d6" : theme.isDark ? "#f5ebd1" : "#232019",
                "--highlight-rule": hex(theme.highlightRule),
                "--highlight-decoration": theme.isBlack ? "underline 1.5px solid var(--highlight-rule)" : "none",
                "--note-marker": theme.isBlack ? "var(--highlight-rule)" : "var(--accent)",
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
        let author = article.author.isEmpty ? "" : #"<span class="author">\#(escape(article.author))</span>"#
        return author + "<span>\(escape(date))</span><span>\(article.summary.readingMinutes) min read</span>"
    }

    static func body(_ article: Article) -> String {
        let html = article.contentHtml
        if html.isEmpty { return "<p>\(escape(article.summary.excerpt))</p>" }
        guard html.range(of: "<iframe", options: .caseInsensitive) != nil else { return html }
        // Paper supplies sanitized markup. Convert both the initial body and feed/full swaps.
        return html.replacing(#/(?is)<iframe\b([^>]*)>.*?</iframe\s*>/#) { frame in
            guard let source = frame.1.firstMatch(of: #/(?i)\ssrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/#),
                  let value = source.1 ?? source.2 ?? source.3 else { return "" }
            let raw = String(value).replacingOccurrences(of: "&amp;", with: "&")
            guard !raw.isEmpty, let url = URL(string: raw, relativeTo: article.originalURL)?.absoluteURL.readerLink,
                  let host = url.host()?.lowercased() else { return "" }
            return embedCard(url, host: host)
        }
    }

    private static func embedCard(_ url: URL, host: String) -> String {
        var target = url
        let name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let youtube = name == "youtube.com" || name == "youtube-nocookie.com"
        if youtube, let match = url.path().firstMatch(of: #/^\/embed\/([A-Za-z0-9_-]+)\/?$/#) {
            target = URL(string: "https://www.youtube.com/watch?v=\(match.1)") ?? url
        }
        let video = youtube || name == "player.vimeo.com"
        let action = video ? "Open video" : "Open embed"
        let label = escape(youtube ? "youtube.com" : name)
        // Generated text keeps the card out of the passage offsets shared with the web reader.
        return """
        <a class="paper-embed" href="\(escape(target.absoluteString))" aria-label="\(action), \(label)" \
        data-action="\(video ? "▶" : "↗") \(action)" data-host="\(label)"></a>
        """
    }

    static func passageSource(_ article: Article) -> String {
        article.contentHtml.isEmpty ? "" : (article.fullText ? "full" : "feed")
    }

    static func render(_ article: Article, style: Style, offline: Bool = false,
                       position: Double = 0, next: String? = nil, nextLabel: String = "Up next") -> String {
        let chips = article.labels.map { "<li>\(escape($0.title))</li>" }.joined()
        let labels = """
        <ul class="labels" aria-label="Article details">\(chips)<li hidden><button type="button" data-highlights></button></li></ul>
        """
        let footer = """
        <footer\(next == nil ? " hidden" : "")><button type="button"><span>\(escape(nextLabel))</span>
        <strong>\(escape(next ?? ""))</strong></button></footer>
        """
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
        render(title: briefing.title, edition: nil, metadata: "<span>\(escape(briefing.date))</span>",
               labels: "", body: briefing.body, baseURL: nil, source: "", style: style,
               offline: offline, position: 0, footer: "")
    }

    private static func render(title: String, edition: String?, metadata: String, labels: String,
                               body: String, lead: String = "", baseURL: URL?, source: String, style: Style,
                               offline: Bool, position: Double, footer: String) -> String {
        let feed = edition.map { #"<p class="feed">\#(escape($0))</p>"# } ?? ""
        let nonce = UUID().uuidString
        let base = baseURL.map { "<base href=\"\(escape($0.absoluteString))\">" } ?? ""
        let original = baseURL.map {
            #"<a role="button" aria-label="Open original article" href="\#(escape($0.absoluteString))"></a>"#
        } ?? ""
        let basePolicy = base.isEmpty ? "'none'" : "https: http:"
        let mediaPolicy = offline ? "'none'" : "https:"
        let passageBody = source.isEmpty ? "" : " data-passage-body=\"\(source)\""
        let articleClass = edition == nil ? #" class="briefing""# : ""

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
            main > header { padding-bottom: 28px; margin-bottom: 24px; border-bottom: 1px solid var(--rule); }
            header h1 { font-size: clamp(1.47rem, calc(5.2vw * var(--reader-heading-scale)), 2.21rem);
              font-family: 'Literata Variable', Georgia, serif; font-weight: 625;
              line-height: 1.16; letter-spacing: -.015em; margin: 8px 0;
            }
            .article-title { position: relative; }
            .article-title > a { position: absolute; inset: 0; touch-action: manipulation; }
            .article-title > a:active { background: var(--soft); opacity: .4; }
            main > header:not(:has(.feed)) h1 { font-family: 'Inter Variable', system-ui, sans-serif; margin-top: 0; }
            .feed, .metadata, .labels { font: max(13px, .68rem)/1.5 'Inter Variable', system-ui, sans-serif; color: var(--muted); }
            .feed { margin: 0; font-weight: 600; color: color-mix(in srgb, var(--ink) 78%, transparent); }
            .metadata, .labels { display: flex; flex-wrap: wrap; gap: 4px 12px; margin: 0; }
            .metadata { font-variant-numeric: tabular-nums; }
            .metadata .author { color: color-mix(in srgb, var(--ink) 82%, transparent); }
            .labels { list-style: none; padding: 0; margin-top: 12px; gap: 6px; align-items: center; }
            .labels:not(:has(> li:not([hidden]))) { display: none; }
            .labels li:not(:has(button)) { background: var(--soft); border-radius: 6px; padding: 3px 10px; }
            .labels button, main > footer button {
              appearance: none; border: 0; background: transparent; min-height: 44px;
              font: inherit; text-align: start; color: var(--signal); touch-action: manipulation;
            }
            .labels button { padding: 0 8px; font-weight: 600; }
            .labels button:active, main > footer button:active { background: var(--soft); }
            main > .lead:not([hidden]) { display: block; width: 100%; height: auto; margin-bottom: 1em; border-radius: 8px; overflow: hidden; }
            article img { border-radius: 8px; }
            article { color: var(--body-ink); }
            main > footer { margin-top: 2rem; border-top: 1px solid var(--rule); }
            main > footer button {
              width: 100%; padding: 16px 0; color: var(--muted);
              font: max(12px, .63rem)/1.4 'Inter Variable', system-ui, sans-serif;
            }
            main > footer strong {
              display: block; margin-top: 4px; font-size: max(16px, .87rem); font-weight: 600; color: var(--ink);
            }
            .briefing > section + section { margin-top: 24px; padding-top: 24px; border-top: .5px solid var(--rule); }
            .briefing > section > :first-child { margin-top: 0; }
            .briefing > section > :last-child { margin-bottom: 0; }
            .briefing .sources { list-style: none; margin: 0 0 16px; padding: 0; }
            .briefing .sources li { position: relative; padding: 10px 0; font: 500 max(15px, .79rem)/1.4 'Inter Variable', system-ui, sans-serif; }
            .briefing .sources li + li { border-top: .5px solid var(--rule); }
            .briefing .sources a { display: block; color: var(--ink); text-decoration: none; }
            .briefing .sources a::after { content: ""; position: absolute; inset: 0; }
            .briefing .sources a:active { color: var(--signal); }
            .briefing .sources .metadata { margin-top: 2px; font-size: max(12px, .63rem); }
            body > button.paper-note {
              position: absolute; width: 20px; height: 24px; padding: 0; border: 0;
              background: transparent; -webkit-user-select: none;
            }
            body > button.paper-note::after {
              content: ""; display: block; width: 9px; height: 9px; margin: auto;
              border-radius: 50% 50% 50% 0; background: var(--note-marker);
            }
            ::highlight(paper-passages), ::highlight(paper-pencil) {
              background-color: var(--highlight-fill);
              color: var(--highlight-ink);
              text-decoration: var(--highlight-decoration);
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
            img, video, audio, svg, embed, object { max-width: 100%; box-sizing: border-box; }
            iframe { display: none; }
            .paper-embed {
              display: flex; flex-wrap: wrap; align-items: center; gap: 4px 12px;
              box-sizing: border-box; max-width: 100%; min-height: 44px; margin-block: 1em;
              padding: 10px 14px; border-radius: 8px; background: var(--soft);
              color: var(--ink); text-decoration: none; -webkit-user-select: none;
              font: 500 max(14px, .75rem)/1.4 'Inter Variable', system-ui, sans-serif;
            }
            .paper-embed::before { content: attr(data-action); }
            .paper-embed::after { content: attr(data-host); color: var(--muted); font-weight: 400; }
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
              \(feed)
              <div class="article-title"><h1>\(escape(title))</h1>\(original)</div>
              <p class="metadata">\(metadata)</p>
              \(labels)
            </header>
            \(lead)
            <article\(articleClass)\(passageBody)>\(body)</article>
            \(footer)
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
