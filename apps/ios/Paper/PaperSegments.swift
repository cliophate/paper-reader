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
        context.coordinator.picker = self
        for (index, value) in values.enumerated() {
            let text = title(value)
            if control.titleForSegment(at: index) != text { control.setTitle(text, forSegmentAt: index) }
        }
        control.apportionsSegmentWidthsByContent = sizeToContent
        control.selectedSegmentIndex = values.firstIndex(of: selection) ?? UISegmentedControl.noSegment
        control.selectedSegmentTintColor = UIColor(theme.selected)
        let font = UIFont(name: "Inter-SemiBold", size: 13) ?? .systemFont(ofSize: 13, weight: .semibold)
        let metrics = UIFontMetrics(forTextStyle: .footnote)
        if sizeToContent {
            let normal = UIFont(name: "Inter-Regular", size: 13) ?? .systemFont(ofSize: 13)
            control.setTitleTextAttributes([
                .foregroundColor: UIColor(theme.muted),
                .font: metrics.scaledFont(for: normal, maximumPointSize: 16, compatibleWith: control.traitCollection),
            ], for: .normal)
        }
        control.setTitleTextAttributes([
            .foregroundColor: UIColor(theme.signal),
            .font: sizeToContent
                ? metrics.scaledFont(for: font, maximumPointSize: 16, compatibleWith: control.traitCollection)
                : UIFont.systemFont(ofSize: 13, weight: .semibold),
        ], for: .selected)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject {
        var picker: PaperSegments

        init(_ picker: PaperSegments) { self.picker = picker }

        @objc func selectSegment(_ control: UISegmentedControl) {
            let index = control.selectedSegmentIndex
            if picker.values.indices.contains(index) { picker.selection = picker.values[index] }
        }
    }
}
