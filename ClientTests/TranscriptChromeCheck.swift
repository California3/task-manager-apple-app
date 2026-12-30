import Foundation

@main
struct TranscriptChromeCheck {
    static func main() {
        var visible = false
        for (distance, expected) in [(0, false), (39, false), (40, false), (99, false),
                                     (100, true), (85, true), (40, true), (39, false)] {
            visible = TranscriptJumpZone(distance: CGFloat(distance)).visibility ?? visible
            precondition(visible == expected, "Unexpected jump affordance at \(distance) points")
        }
        precondition(TranscriptTailBoundary.reached(distance: 39))
        precondition(!TranscriptTailBoundary.reached(distance: 40))
        precondition(TranscriptTailBoundary.reached(distance: 160, terminalNear: true),
                     "Rendered tail wins over stale estimated content size")
        precondition(TranscriptTerminalVisibility(end: 630, viewportHeight: 600).near)
        precondition(!TranscriptTerminalVisibility(end: 660, viewportHeight: 600).near)
        precondition(!TranscriptTerminalVisibility(end: -1, viewportHeight: 600).near)
        let motion = TranscriptTitleMotion()
        motion.beginGesture(at: 800)
        precondition(motion.visibility(after: 792, distanceFromBottom: 200, isDirect: true, currentlyVisible: true) == nil)
        precondition(motion.visibility(after: 767, distanceFromBottom: 200, isDirect: true, currentlyVisible: true) == false)
        precondition(motion.visibility(after: 755, distanceFromBottom: 200, isDirect: true, currentlyVisible: false) == nil)
        precondition(motion.visibility(after: 781, distanceFromBottom: 200, isDirect: true, currentlyVisible: false) == nil)
        precondition(motion.visibility(after: 786, distanceFromBottom: 200, isDirect: true, currentlyVisible: false) == true)
        motion.beginGesture(at: 510)
        precondition(motion.visibility(after: 501, distanceFromBottom: 200, isDirect: true, currentlyVisible: true) == nil)
        // High-velocity bottom stretch, then a temporary offset back into
        // the content (including a late LazyVStack bound correction).
        motion.beginGesture(at: 900)
        precondition(motion.visibility(after: 1000, distanceFromBottom: -36, isDirect: true, currentlyVisible: false) == true)
        precondition(motion.visibility(after: 944, distanceFromBottom: 56, isDirect: false, currentlyVisible: true) == nil)
        // A geometry rebase while the spring settles must not unlock it.
        motion.rebase(at: 982)
        precondition(motion.visibility(after: 926, distanceFromBottom: 74, isDirect: false, currentlyVisible: true) == nil)
        // Same behavior when the callback skips the stretch itself.
        motion.beginGesture(at: 900)
        precondition(motion.visibility(after: 982, distanceFromBottom: 18, isDirect: false, currentlyVisible: false) == true)
        precondition(motion.visibility(after: 916, distanceFromBottom: 84, isDirect: false, currentlyVisible: true) == nil)
        // Dragging away from the tail on a new gesture still hides the title.
        motion.beginGesture(at: 1000)
        precondition(motion.visibility(after: 994, distanceFromBottom: 6, isDirect: true, currentlyVisible: true) == nil)
        precondition(motion.visibility(after: 944, distanceFromBottom: 56, isDirect: true, currentlyVisible: true) == false)
        // Mac toolbar stays readable and interactive throughout a scroll.
        motion.beginGesture(at: 1000)
        precondition(motion.visibility(after: 500, distanceFromBottom: 500, isDirect: true, currentlyVisible: true, keepsVisible: true) == nil)
        precondition(motion.visibility(after: 450, distanceFromBottom: 550, isDirect: false, currentlyVisible: true, keepsVisible: true) == nil)
        precondition(motion.visibility(after: 450, distanceFromBottom: 550, isDirect: true, currentlyVisible: false, keepsVisible: true) == true)
        precondition(motion.visibility(after: 1000, distanceFromBottom: 0, isDirect: true, currentlyVisible: true, keepsVisible: true) == nil)
        print("Jump hysteresis, mobile title direction, bottom rebound, new gesture and fixed Mac title passed")
    }
}
