#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import UIKit

// The fixture app runs in a separate process from XCTest. Keep the trace
// outside SwiftUI state so recording a binding write can't cause another one.
@MainActor
struct ReaderEscapeTrace: UIViewRepresentable {
    private static var events: [String] = []
    private static weak var label: UILabel?

    static func record(_ message: @autoclosure () -> String) {
        guard PaperAPI.simulatorFixtures != nil else { return }
        let time = String(format: "%.3f", ProcessInfo.processInfo.systemUptime)
        if events.count == 64 { events.removeFirst() }
        events.append("\(time) \(message())")
        label?.accessibilityLabel = events.joined(separator: "\n")
    }

    static func visibility(_ value: NavigationSplitViewVisibility) -> String {
        if value == .detailOnly { return "detailOnly" }
        if value == .doubleColumn { return "doubleColumn" }
        if value == .all { return "all" }
        return "automatic"
    }

    static func responder(in view: UIView?) -> String? {
        guard let view else { return nil }
        if view.isFirstResponder { return String(describing: type(of: view)) }
        for child in view.subviews {
            if let name = responder(in: child) { return name }
        }
        return nil
    }

    func makeUIView(context: Context) -> UILabel {
        let view = UILabel()
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "reader-escape-trace"
        view.accessibilityLabel = Self.events.joined(separator: "\n")
        Self.label = view
        return view
    }

    func updateUIView(_ uiView: UILabel, context: Context) {}
}
#endif
