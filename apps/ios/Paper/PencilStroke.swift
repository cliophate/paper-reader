import UIKit

@MainActor
final class PencilStroke: UIGestureRecognizer {
    private(set) var start = CGPoint.zero
    private(set) var end = CGPoint.zero
    weak var viewport: UIView?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touches.count == 1, let touch = touches.first, touch.type == .pencil, let viewport else {
            state = .failed
            return
        }
        start = touch.location(in: viewport)
        end = start
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        end = touch.location(in: viewport)
        if state == .possible {
            if hypot(end.x - start.x, end.y - start.y) >= 5 { state = .began }
        } else {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first { end = touch.location(in: viewport) }
        state = state == .possible ? .failed : .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .cancelled
    }
}
