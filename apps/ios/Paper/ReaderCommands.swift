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
        #if DEBUG && targetEnvironment(simulator)
        if presented || blocked {
            ReaderEscapeTrace.record("presented=\(presented) presentations=\(presentations.count) editors=\(editors.count)")
        }
        #endif
    }

    func editing(_ notification: Notification, began: Bool) {
        guard let input = notification.object as? UIView else { return }
        let id = ObjectIdentifier(input)
        if began { editors.insert(id) }
        else { editors.remove(id) }
        #if DEBUG && targetEnvironment(simulator)
        ReaderEscapeTrace.record("editing=\(began) input=\(type(of: input)) editors=\(editors.count)")
        #endif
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

@Observable @MainActor
final class ReaderControls {
    @ObservationIgnored weak var webView: WKWebView?
    @ObservationIgnored var articleID: String?
    @ObservationIgnored var originalURL: URL?
    var hasSelection = false
    var showingEditMenu = false

    var allowsNavigation: Bool { !hasSelection && !showingEditMenu }

    func forwardEscape(_ key: UIKeyboardHIDUsage, modifiers: UIKeyModifierFlags, back: () -> Bool) -> Bool {
        guard key == .keyboardEscape, modifiers.intersection([.command, .control, .alternate, .shift]).isEmpty,
              allowsNavigation else { return false }
        return back()
    }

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

// The list loses focus when its column disappears. Keep a UIKit responder
// for reader shortcuts until the list returns or another control needs input.
struct ReaderEscapeShortcut: UIViewRepresentable {
    let actions: ReaderActions?
    let articleOnly: Bool

    func makeUIView(context: Context) -> Marker { Marker() }

    func updateUIView(_ view: Marker, context: Context) {
        view.actions = actions
        view.articleOnly = articleOnly
    }

    static func dismantleUIView(_ view: Marker, coordinator: ()) {
        view.actions = nil
    }

    final class Marker: UIView {
        var actions: ReaderActions? {
            didSet {
                updateCommand()
                if (actions == nil) != (oldValue == nil) { updateFocus() }
            }
        }
        var articleOnly = false {
            didSet { if articleOnly != oldValue { updateFocus() } }
        }
        override var canBecomeFirstResponder: Bool { articleOnly && actions != nil }
        private weak var host: UIViewController?
        private let back: UIKeyCommand = {
            let key = UIKeyCommand(title: "Back", action: #selector(UIWindow.paperReaderBack),
                                   input: UIKeyCommand.inputEscape, modifierFlags: [])
            key.wantsPriorityOverSystemBehavior = true
            return key
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateCommand()
            NotificationCenter.default.removeObserver(self, name: UIWindow.didBecomeKeyNotification, object: nil)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey),
                                                       name: UIWindow.didBecomeKeyNotification, object: window)
            }
            updateFocus()
        }

        @objc private func windowBecameKey(_ notification: Notification) {
            updateFocus()
        }

        private func updateFocus() {
            guard canBecomeFirstResponder, window != nil else {
                if isFirstResponder { resignFirstResponder() }
                return
            }
            // Let SwiftUI finish moving the list out of the responder chain.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.canBecomeFirstResponder, self.window?.isKeyWindow == true,
                      !self.isFirstResponder else { return }
                self.becomeFirstResponder()
                #if DEBUG && targetEnvironment(simulator)
                ReaderEscapeTrace.record("reader requested focus readerFocused=\(self.isFirstResponder)")
                #endif
            }
        }

        private func updateCommand() {
            let target = actions == nil ? nil : window?.rootViewController
            guard target !== host else { return }
            #if DEBUG && targetEnvironment(simulator)
            ReaderEscapeTrace.record("Escape registration actions=\(actions != nil) window=\(window != nil) " +
                                     "host=\(target.map { String(describing: type(of: $0)) } ?? "none")")
            #endif
            host?.removeKeyCommand(back)
            NotificationCenter.default.removeObserver(self, name: .paperReaderBack, object: nil)
            host = target
            guard let target, let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(stepBack),
                                                   name: .paperReaderBack, object: window)
            target.addKeyCommand(back)
        }

        @objc private func stepBack(_ notification: Notification) {
            #if DEBUG && targetEnvironment(simulator)
            ReaderEscapeTrace.record("Escape marker received actions=\(actions != nil)")
            #endif
            actions?.perform(.back)
        }
    }
}

private extension Notification.Name {
    static let paperReaderBack = Notification.Name("PaperReaderBack")
}

private extension UIWindow {
    @objc func paperReaderBack(_ sender: UIKeyCommand) {
        #if DEBUG && targetEnvironment(simulator)
        ReaderEscapeTrace.record("UIWindow.paperReaderBack keyWindow=\(isKeyWindow)")
        #endif
        NotificationCenter.default.post(name: .paperReaderBack, object: self)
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
            command("Back", .back, "[", .command)
            command("Toggle sidebar", .sidebar, "[")
            command("Show or hide sidebar", .sidebar, "s", [.command, .control])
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
