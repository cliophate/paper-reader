import SwiftUI

enum Appearance: String, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"
    case black = "Black"

    var id: Self { self }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark, .black: .dark
        }
    }

    func palette(for scheme: ColorScheme) -> PaperTheme {
        if self == .black { return .black }
        return (preferredColorScheme ?? scheme) == .dark ? .dark : .light
    }
}

struct PaperTheme {
    let bg, panel, panelStrong, soft, hover, selected, ink, muted, faint, line, signal: Color
    let accent = Color(hex: 0xfe852e)
    let accentInk = Color(hex: 0x2d2d2d)
    let isDark: Bool
    // Black keeps the article on true black so OLED pixels stay off.
    let readerBackground: Color

    static let readAction = Color(hex: 0x3f6f55)

    static let light = PaperTheme(
        bg: 0xf5f0eb, panel: 0xfaf5f0, panelStrong: 0xfffaf5,
        soft: 0xf0ebe6, hover: 0xeee8e2, selected: 0xebe5df,
        ink: 0x2d2d2d, muted: 0x616161, faint: 0x787878, line: 0xe1dcd7,
        signal: 0x9e4709, isDark: false
    )

    static let dark = PaperTheme(
        bg: 0x1c1c1c, panel: 0x181818, panelStrong: 0x202020,
        soft: 0x262626, hover: 0x282828, selected: 0x2a2a2a,
        ink: 0xf0f0eb, muted: 0xaaaaaa, faint: 0x858585, line: 0x262626,
        signal: 0xfe852e, isDark: true
    )

    static let black = PaperTheme(
        bg: 0x000000, panel: 0x101010, panelStrong: 0x181818,
        soft: 0x151515, hover: 0x191919, selected: 0x1c1c1c,
        ink: 0xf0f0eb, muted: 0xaaaaaa, faint: 0x858585, line: 0x262626,
        signal: 0xfe852e, isDark: true, readerBackground: 0x000000
    )

    private init(
        bg: UInt32, panel: UInt32, panelStrong: UInt32, soft: UInt32, hover: UInt32, selected: UInt32,
        ink: UInt32, muted: UInt32, faint: UInt32, line: UInt32, signal: UInt32, isDark: Bool,
        readerBackground: UInt32? = nil
    ) {
        self.bg = Color(hex: bg)
        self.panel = Color(hex: panel)
        self.panelStrong = Color(hex: panelStrong)
        self.soft = Color(hex: soft)
        self.hover = Color(hex: hover)
        self.selected = Color(hex: selected)
        self.ink = Color(hex: ink)
        self.muted = Color(hex: muted)
        self.faint = Color(hex: faint)
        self.line = Color(hex: line)
        self.signal = Color(hex: signal)
        self.isDark = isDark
        self.readerBackground = Color(hex: readerBackground ?? panelStrong)
    }
}

extension EnvironmentValues {
    @Entry var paperTheme = PaperTheme.light
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 255) / 255,
            green: Double((hex >> 8) & 255) / 255,
            blue: Double(hex & 255) / 255
        )
    }
}

extension Font {
    enum InterWeight: String {
        case regular = "Inter-Regular"
        case semibold = "Inter-SemiBold"
        case bold = "Inter-Bold"
    }

    static func inter(_ size: CGFloat, _ weight: InterWeight = .regular, relativeTo style: TextStyle = .body) -> Font {
        .custom(weight.rawValue, size: size, relativeTo: style)
    }

    static func literata(_ size: CGFloat, relativeTo style: TextStyle = .title) -> Font {
        .custom("Literata-Regular", size: size, relativeTo: style)
    }
}

struct FeedMark: View {
    @Environment(OfflineLibrary.self) private var offline
    @Environment(\.paperTheme) private var theme
    @ScaledMetric(relativeTo: .body) private var scaledSize = 21.0

    let title: String
    let url: String
    let icon: URL?
    var maximumSize: CGFloat = 21
    @State private var loaded: (url: URL, image: UIImage)?

    private var initial: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let letters = name.first == "@" ? name.dropFirst() : name[...]
        return letters.first.map { String(String($0).uppercased().prefix(1)) } ?? "•"
    }

    private var hue: Double {
        let host = URL(string: url)?.host()?.lowercased()
        let degrees = host.map { $0.utf16.reduce(0) { $0 + Int($1) } % 360 } ?? 210
        return Double(degrees) / 360
    }

    var body: some View {
        let size = min(scaledSize, maximumSize)
        Group {
            if let loaded, loaded.url == icon {
                Image(uiImage: loaded.image)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.14)
                    .background(theme.panelStrong)
                    .clipShape(.rect(cornerRadius: size * 0.28))
                    .overlay { RoundedRectangle(cornerRadius: size * 0.28).strokeBorder(theme.line) }
            } else {
                fallback(size: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: IconRequest(url: icon, online: offline.isOnline)) {
            guard let icon,
                  let image = await FeedIconCache.shared.image(at: icon, online: { offline.isOnline }),
                  !Task.isCancelled else { return }
            loaded = (icon, image)
        }
    }

    private struct IconRequest: Equatable {
        let url: URL?
        let online: Bool
    }

    private func fallback(size: CGFloat) -> some View {
        Text(initial)
            .font(.inter(10, .bold, relativeTo: .caption))
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .foregroundStyle(markColor(saturation: theme.isDark ? 0.45 : 0.60, lightness: theme.isDark ? 0.82 : 0.25))
            .frame(width: size, height: size)
            .background(
                markColor(saturation: theme.isDark ? 0.25 : 0.45, lightness: theme.isDark ? 0.28 : 0.88),
                in: .rect(cornerRadius: size * 0.28)
            )
            .dynamicTypeSize(...DynamicTypeSize.large)
            .accessibilityHidden(true)
    }

    private func markColor(saturation: Double, lightness: Double) -> Color {
        let brightness = lightness + saturation * min(lightness, 1 - lightness)
        return Color(hue: hue, saturation: 2 * (1 - lightness / brightness), brightness: brightness)
    }
}
