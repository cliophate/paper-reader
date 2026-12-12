import UIKit
import WebKit

enum ReaderPull {
    case idle, pulling, ready

    init(overscroll: CGFloat) {
        self = overscroll >= 64 ? .ready : overscroll > 12 ? .pulling : .idle
    }
}

// Observe a single finger alongside WebKit's pan. Leave its scroll delegate,
// Pencil gestures and selection handles alone.
@MainActor
final class ReaderPullObserver: NSObject, UIGestureRecognizerDelegate {
    var enabled = false
    private let controls: ReaderControls
    var onPull: ((ReaderPull) -> Void)?
    var advance: (() -> Void)?
    private var state = ReaderPull.idle

    init(controls: ReaderControls) {
        self.controls = controls
    }

    func attach(to view: WKWebView) {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag))
        pan.maximumNumberOfTouches = 1
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pan.cancelsTouchesInView = false
        pan.delegate = self
        view.scrollView.alwaysBounceVertical = true
        view.addGestureRecognizer(pan)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        guard let view = pan.view as? WKWebView else { return }
        let scroll = view.scrollView
        let bottom = max(-scroll.adjustedContentInset.top,
                         scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let previous = state
        let active = enabled && controls.allowsNavigation && scroll.zoomScale == scroll.minimumZoomScale
        if active, pan.state == .changed, scroll.isDragging, pan.translation(in: view).y < 0 {
            state = ReaderPull(overscroll: scroll.contentOffset.y - bottom)
        } else {
            state = .idle
        }
        if state != previous { onPull?(state) }
        if active, pan.state == .ended, previous == .ready { advance?() }
    }
}
