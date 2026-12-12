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
    let bg, panel, panelStrong, soft, hover, selected, ink, muted, faint, line, signal, accentInk: Color
    let isDark: Bool
    // Black keeps the article on true black so OLED pixels stay off.
    let readerBackground: Color
    var starAction: Color { isDark ? Color(hex: 0xa8443b) : signal }

    static let readAction = Color(hex: 0x3f6f55)

    static let light = PaperTheme(
        bg: 0xf4f3ef, panel: 0xfbfaf7, panelStrong: 0xffffff,
        soft: 0xefeee9, hover: 0xe9e8e3, selected: 0xe3e2dd,
        ink: 0x191918, muted: 0x74736d, faint: 0x9a9992, line: 0xdeddd7,
        signal: 0x9c4037, accentInk: 0xffffff, isDark: false
    )

    static let dark = PaperTheme(
        bg: 0x151514, panel: 0x1c1c1a, panelStrong: 0x232321,
        soft: 0x252522, hover: 0x2b2b28, selected: 0x32322e,
        ink: 0xf1f0eb, muted: 0xaaa9a1, faint: 0x7d7c75, line: 0x353530,
        signal: 0xe69a90, accentInk: 0x171716, isDark: true
    )

    static let black = PaperTheme(
        bg: 0x000000, panel: 0x0a0a0a, panelStrong: 0x111110,
        soft: 0x151514, hover: 0x1c1c1a, selected: 0x232321,
        ink: 0xf1f0eb, muted: 0xaaa9a1, faint: 0x8f8e86, line: 0x262624,
        signal: 0xe69a90, accentInk: 0x171716, isDark: true, readerBackground: 0x000000
    )

    private init(
        bg: UInt32, panel: UInt32, panelStrong: UInt32, soft: UInt32, hover: UInt32, selected: UInt32,
        ink: UInt32, muted: UInt32, faint: UInt32, line: UInt32, signal: UInt32, accentInk: UInt32, isDark: Bool,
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
        self.accentInk = Color(hex: accentInk)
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
        let size = min(scaledSize, 21)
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
