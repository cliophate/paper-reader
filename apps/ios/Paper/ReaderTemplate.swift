import SwiftUI
import UIKit

@MainActor
enum ReaderTemplate {
    static let scheme = "paper-reader"
    static let origin = "\(scheme)://local"
    static let literataURL = URL(string: "\(origin)/Literata.ttf")!
    static let interURL = URL(string: "\(origin)/Inter-Regular.otf")!

    static func render(_ article: Article, theme: PaperTheme) -> String {
        let entry = article.summary
        let nonce = UUID().uuidString
        let base = article.originalURL.map { "<base href=\"\(escape($0.absoluteString))\">" } ?? ""
        let basePolicy = base.isEmpty ? "'none'" : "https: http:"
        let date = entry.date.formatted(.dateTime.month(.abbreviated).day().year())
        let metadata = [article.author, date, "\(entry.readingMinutes) min read"]
            .filter { !$0.isEmpty }
            .map { "<span>\(escape($0))</span>" }
            .joined()
        let chips = article.labels.map { "<li>\(escape($0.title))</li>" }.joined()
        let labels = chips.isEmpty ? "" : "<ul class=\"labels\" aria-label=\"Article labels\">\(chips)</ul>"
        let body = article.contentHtml.isEmpty ? "<p>\(escape(entry.excerpt))</p>" : article.contentHtml

        return """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; style-src 'nonce-\(nonce)'; img-src https:; media-src https:; font-src \(scheme):; base-uri \(basePolicy); form-action 'none'">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <meta name="referrer" content="no-referrer">
          <title>\(escape(entry.headline))</title>
          \(base)
          <style nonce="\(nonce)">
            @font-face { font-family: Literata; src: url('\(literataURL.absoluteString)'); font-weight: 100 900; }
            @font-face { font-family: Inter; src: url('\(interURL.absoluteString)'); }
            :root {
              color-scheme: \(theme.isDark ? "dark" : "light");
              --paper: \(hex(theme.panelStrong));
              --ink: \(hex(theme.ink));
              --muted: \(hex(theme.muted));
              --soft: \(hex(theme.soft));
              --rule: \(hex(theme.line));
              --signal: \(hex(theme.signal));
            }
            html { background: var(--paper); color: var(--ink); }
            body { margin: 0; }
            main {
              box-sizing: content-box;
              margin-inline: auto;
              max-width: 68ch;
              padding: clamp(24px, 5vw, 56px) clamp(20px, 5vw, 56px) 64px;
              overflow-wrap: anywhere;
              font: 19px/1.72 Literata, Georgia, serif;
            }
            header { padding-bottom: 20px; margin-bottom: 24px; border-bottom: 1px solid var(--rule); }
            h1 { font-size: clamp(28px, 5.2vw, 42px); line-height: 1.17; letter-spacing: -.025em; margin: 8px 0 12px; }
            .feed, .metadata, .labels { font: 13px/1.5 Inter, system-ui, sans-serif; color: var(--muted); }
            .feed { margin: 0; }
            .metadata, .labels { display: flex; flex-wrap: wrap; gap: 4px 12px; margin: 0; }
            .labels { list-style: none; padding: 0; margin-top: 12px; gap: 6px; }
            .labels li { background: var(--soft); border-radius: 1em; padding: 2px 9px; }
            article p { margin: 0 0 1em; }
            article :is(h1, h2, h3, h4) { line-height: 1.25; }
            a { color: var(--signal); text-underline-offset: .15em; }
            figure, blockquote { margin-inline: 0; }
            blockquote { border-inline-start: 2px solid var(--rule); padding-inline-start: 1em; color: var(--muted); }
            figcaption { font-size: .82em; color: var(--muted); }
            img, video, audio, svg { max-width: 100%; }
            img, video { height: auto; }
            pre, table { display: block; max-width: 100%; overflow-x: auto; }
            code { font-size: .85em; }
            hr { border: 0; border-top: 1px solid var(--rule); }
          </style>
        </head>
        <body>
          <main>
            <header>
              <p class="feed">\(escape(entry.feedTitle))</p>
              <h1>\(escape(entry.headline))</h1>
              <p class="metadata">\(metadata)</p>
              \(labels)
            </header>
            <article>\(body)</article>
          </main>
        </body>
        </html>
        """
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func hex(_ color: Color) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "#%02x%02x%02x", Int((red * 255).rounded()),
                      Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }
}
