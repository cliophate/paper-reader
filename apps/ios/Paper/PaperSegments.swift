import SwiftUI
import UIKit

// The system appearance proxy can't distinguish Paper's Dark and Black themes.
struct PaperSegments<Value: Equatable>: UIViewRepresentable {
    @Environment(\.paperTheme) private var theme
    @Binding var selection: Value
    let values: [Value]
    let title: (Value) -> String
    let label: String
    var identifier: String?
    var sizeToContent = false

    func makeUIView(context: Context) -> UISegmentedControl {
        let control = UISegmentedControl(items: values.map(title))
        control.accessibilityLabel = label
        control.accessibilityIdentifier = identifier
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.addTarget(context.coordinator, action: #selector(Coordinator.selectSegment(_:)), for: .valueChanged)
        return control
    }

    func updateUIView(_ control: UISegmentedControl, context: Context) {
        PerformanceTrace.measure("PaperSegments.update") {
            context.coordinator.picker = self
            for (index, value) in values.enumerated() {
                let text = title(value)
                if control.titleForSegment(at: index) != text { control.setTitle(text, forSegmentAt: index) }
            }
            if control.apportionsSegmentWidthsByContent != sizeToContent {
                control.apportionsSegmentWidthsByContent = sizeToContent
            }
            let targetIndex = values.firstIndex(of: selection) ?? UISegmentedControl.noSegment
            if control.selectedSegmentIndex != targetIndex {
                control.selectedSegmentIndex = targetIndex
            }
            let style = Coordinator.Style(
                track: theme.segmentTrack,
                selectedTint: theme.segmentThumb,
                muted: theme.muted,
                signal: theme.signal,
                contentSizeCategory: control.traitCollection.preferredContentSizeCategory
            )
            guard context.coordinator.appliedStyle != style else { return }
            context.coordinator.appliedStyle = style
            control.backgroundColor = UIColor(style.track)
            control.selectedSegmentTintColor = UIColor(style.selectedTint)
            let font = UIFont(name: Font.InterWeight.semibold.rawValue, size: 13).map {
                UIFontMetrics(forTextStyle: .footnote).scaledFont(
                    for: $0, maximumPointSize: 16, compatibleWith: control.traitCollection
                )
            } ?? UIFont.preferredFont(forTextStyle: .footnote)
            control.setTitleTextAttributes([.foregroundColor: UIColor(theme.muted), .font: font], for: .normal)
            control.setTitleTextAttributes([.foregroundColor: UIColor(theme.signal), .font: font], for: .selected)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject {
        struct Style: Equatable {
            let track: Color
            let selectedTint: Color
            let muted: Color
            let signal: Color
            let contentSizeCategory: UIContentSizeCategory
        }

        var picker: PaperSegments
        var appliedStyle: Style?

        init(_ picker: PaperSegments) { self.picker = picker }

        @objc func selectSegment(_ control: UISegmentedControl) {
            let index = control.selectedSegmentIndex
            if picker.values.indices.contains(index) { picker.selection = picker.values[index] }
        }
    }
}
