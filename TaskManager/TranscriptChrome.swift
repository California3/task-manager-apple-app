import Foundation

/// The desktop chat uses a 100px show / 40px hide band. Keep that
/// affordance separate from the tighter follow-latest / read boundary.
enum TranscriptJumpZone: Equatable {
    case near, unchanged, away

    init(distance: CGFloat) {
        if distance < 40 { self = .near }
        else if distance >= 100 { self = .away }
        else { self = .unchanged }
    }

    var visibility: Bool? {
        switch self {
        case .near: false
        case .unchanged: nil
        case .away: true
        }
    }
}

final class TranscriptTitleMotion {
    private var extremum: CGFloat?
    private var holdingAtLatest = false
    private static let deliberateTravel: CGFloat = 30

    func beginGesture(at offset: CGFloat) {
        holdingAtLatest = false
        rebase(at: offset)
    }

    func rebase(at offset: CGFloat) { extremum = offset }

    func visibility(after offset: CGFloat, distanceFromBottom: CGFloat,
                    isDirect: Bool, currentlyVisible: Bool, keepsVisible: Bool = false) -> Bool? {
        // A desktop toolbar owns a fixed native slot; hiding only its
        // contents leaves a blank glass capsule and loses the Details entry.
        if keepsVisible { return currentlyVisible ? nil : true }
        // Once a fling reaches the tail or the finger stretches past it,
        // the rest of that gesture is settling, not a new trip into history.
        // A fresh gesture can still take the reader away from the tail.
        if distanceFromBottom < -2 || (!isDirect && distanceFromBottom < 40) {
            holdingAtLatest = true
        }
        if holdingAtLatest || distanceFromBottom < 40 {
            rebase(at: offset)
            return currentlyVisible ? nil : true
        }
        return directionalVisibility(after: offset, currentlyVisible: currentlyVisible)
    }

    /// Smaller offsets mean older messages. Track the furthest point
    /// since the last turn so small jitter does not toggle the title.
    private func directionalVisibility(after offset: CGFloat, currentlyVisible: Bool) -> Bool? {
        let reference = extremum ?? offset
        if currentlyVisible {
            if reference - offset >= Self.deliberateTravel {
                extremum = offset
                return false
            }
            extremum = max(reference, offset)
        } else {
            if offset - reference >= Self.deliberateTravel {
                extremum = offset
                return true
            }
            extremum = min(reference, offset)
        }
        return nil
    }
}
