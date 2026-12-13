import UIKit
import WebKit

enum ReaderPull {
    case idle, pulling, ready

    init(overscroll: CGFloat) {
        self = overscroll >= 64 ? .ready : overscroll > 12 ? .pulling : .idle
    }
}

// WebKit can start springing back before delivering the end of the pan.
// Keep the last drag sample, but let the reader withdraw before releasing.
struct ReaderPullGesture {
    private(set) var phase = ReaderPull.idle
    private var tracking = false

    mutating func update(_ state: UIGestureRecognizer.State, allowed: Bool, overscroll: CGFloat) -> Bool {
        if state == .began { tracking = allowed }
        guard tracking, allowed else {
            self = Self()
            return false
        }
        switch state {
        case .began, .changed:
            phase = ReaderPull(overscroll: overscroll)
        case .ended:
            let advance = phase == .ready || ReaderPull(overscroll: overscroll) == .ready
            self = Self()
            return advance
        default:
            self = Self()
        }
        return false
    }
}

@MainActor
final class ReaderPullObserver: NSObject {
    var enabled = false
    var hasSelection = false
    var showingEditMenu = false
    var onPull: ((ReaderPull) -> Void)?
    var advance: (() -> Void)?
    private var gesture = ReaderPullGesture()
    private let input = PullInput(target: nil, action: nil)
    private var attached = false
    #if DEBUG && targetEnvironment(simulator)
    private weak var fixtureView: WKWebView?
    private var peak: CGFloat = 0
    #endif

    // Read the input type without competing with WebKit for a gesture or
    // changing which touches WebKit accepts for scrolling and selection.
    private final class PullInput: UIGestureRecognizer {
        var finger = false

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            finger = touches.count == 1 && touches.first?.type == .direct
            state = .failed
        }
    }

    func attach(to view: WKWebView) {
        #if DEBUG && targetEnvironment(simulator)
        if PaperAPI.simulatorFixtures != nil { fixtureView = view }
        #endif
        let scroll = view.scrollView
        scroll.alwaysBounceVertical = true
        scroll.addGestureRecognizer(input)
        scroll.panGestureRecognizer.addTarget(self, action: #selector(drag))
        attached = true
    }

    func detach(from view: WKWebView) {
        guard attached else { return }
        attached = false
        view.scrollView.panGestureRecognizer.removeTarget(self, action: #selector(drag))
        view.scrollView.removeGestureRecognizer(input)
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        guard let scroll = pan.view as? UIScrollView else { return }
        let bottom = max(-scroll.adjustedContentInset.top,
                         scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let overscroll = scroll.contentOffset.y - bottom
        // At release the pan has already lost its last touch. UIKit can also
        // report a minimum zoom below the page's initial viewport scale of 1.
        let single = input.finger && (pan.state == .ended || pan.numberOfTouches == 1)
        let allowed = enabled && single && !hasSelection && !showingEditMenu && !scroll.isZooming &&
            scroll.zoomScale <= max(1, scroll.minimumZoomScale) + 0.001
        let previous = gesture.phase
        let shouldAdvance = gesture.update(pan.state, allowed: allowed, overscroll: overscroll)
        #if DEBUG && targetEnvironment(simulator)
        if let fixtureView {
            peak = pan.state == .began ? overscroll : max(peak, overscroll)
            if pan.state == .ended || pan.state == .cancelled {
                fixtureView.accessibilityValue = "Pan \(pan.state.rawValue) peak=\(peak) last=\(previous) " +
                    "enabled=\(enabled) finger=\(input.finger) selection=\(hasSelection) editMenu=\(showingEditMenu) " +
                    "zoom=\(scroll.zoomScale) minimum=\(scroll.minimumZoomScale) advance=\(shouldAdvance)"
            }
        }
        #endif
        if shouldAdvance && previous != .ready { onPull?(.ready) }
        if gesture.phase != previous || shouldAdvance { onPull?(gesture.phase) }
        if shouldAdvance { advance?() }
    }
}
