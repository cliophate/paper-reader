import SwiftUI
import UIKit
import WebKit

// Shared by the library and its presenters in this window. One dismissal
// must not re-enable commands while another presentation or input is active.
@Observable @MainActor
final class ReaderCommandState {
    private var presentations: Set<UUID> = []
    private var editors: Set<ObjectIdentifier> = []

    var blocked: Bool { !presentations.isEmpty || !editors.isEmpty }

    func setPresented(_ presented: Bool, id: UUID) {
        if presented { presentations.insert(id) }
        else { presentations.remove(id) }
    }

    func editing(_ notification: Notification, began: Bool) {
        guard let input = notification.object as? UIView else { return }
        let id = ObjectIdentifier(input)
        if began { editors.insert(id) }
        else { editors.remove(id) }
    }
}

private struct ReaderPresentationObserver: ViewModifier {
    @Environment(ReaderCommandState.self) private var commands
    @State private var id = UUID()
    let presented: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: presented, initial: true) { commands.setPresented(presented, id: id) }
            .onDisappear { commands.setPresented(false, id: id) }
    }
}

extension View {
    func readerPresentation(_ presented: Bool) -> some View {
        modifier(ReaderPresentationObserver(presented: presented))
    }
}

enum ReaderLevel: String {
    case sidebar, list, article

    var visibility: NavigationSplitViewVisibility {
        switch self {
        case .sidebar: .all
        case .list: .doubleColumn
        case .article: .detailOnly
        }
    }

    init?(visibility: NavigationSplitViewVisibility) {
        switch visibility {
        case .all: self = .sidebar
        case .doubleColumn: self = .list
        case .detailOnly: self = .article
        default: return nil
        }
    }

    func visible(hasSelection: Bool) -> NavigationSplitViewVisibility {
        !hasSelection && self == .article ? .doubleColumn : visibility
    }
}

@MainActor
final class ReaderControls {
    weak var webView: WKWebView?
    var articleID: String?
    var originalURL: URL?

    func page(forward: Bool, next: () -> Void) {
        guard let scroll = webView?.scrollView else { return }
        let top = -scroll.adjustedContentInset.top
        let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let y = scroll.contentOffset.y
        if forward && y >= bottom - 1 {
            next()
            return
        }
        let distance = (scroll.bounds.height + top - scroll.adjustedContentInset.bottom) * 0.9
        let target = min(bottom, max(top, y + (forward ? distance : -distance)))
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

enum ReaderCommand: Equatable {
    case next, previous, pageDown, pageUp, star, read, safari, focus, sidebar, back, refresh, markAll, search
    case filter(ReadFilter)
}

struct ReaderActions: FocusedValueKey {
    typealias Value = ReaderActions
    let perform: @MainActor (ReaderCommand) -> Void
}

extension FocusedValues {
    var readerActions: ReaderActions? {
        get { self[ReaderActions.self] }
        set { self[ReaderActions.self] = newValue }
    }
}

struct ReaderCommands: Commands {
    @FocusedValue(\.readerActions) private var actions

    var body: some Commands {
        CommandMenu("Articles") {
            command("Next article", .next, "j")
            command("Move down", .next, .downArrow)
            command("Previous article", .previous, "k")
            command("Move up", .previous, .upArrow)
            command("Page down or next article", .pageDown, .space)
            command("Page up", .pageUp, .space, .shift)
            Divider()
            command("Toggle star", .star, "s")
            command("Toggle read", .read, "m")
            command("Open in Safari", .safari, "o")
            command("Toggle Focus", .focus, "f")
            command("Toggle sidebar", .sidebar, "[")
            command("Show or hide sidebar", .sidebar, "s", [.command, .control])
            command("Back", .back, .escape)
        }
        CommandMenu("Library") {
            command("Refresh articles", .refresh, "r")
            command("Unread articles", .filter(.unread), "1")
            command("All articles", .filter(.all), "2")
            command("Read articles", .filter(.read), "3")
            command("Mark all as read", .markAll, "a", .shift)
            command("Search articles", .search, "/")
            command("Find", .search, "f", .command)
        }
    }

    private func command(_ title: String, _ action: ReaderCommand, _ key: KeyEquivalent,
                         _ modifiers: EventModifiers = []) -> some View {
        Button(title) { actions?.perform(action) }
            .keyboardShortcut(key, modifiers: modifiers)
            .disabled(actions == nil)
    }
}
