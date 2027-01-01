import AVFoundation

extension PlayerController {
    public enum Shuttle: String, CaseIterable, Sendable {
        case reverse, stop, forward, slowReverse, slowForward
    }

    public func shuttle(_ action: Shuttle) {
        switch action {
        case .stop: pause()
        case .slowForward: play(rate: 0.5)
        case .slowReverse: play(rate: -0.5)
        case .forward, .reverse:
            let sign: Float = action == .reverse ? -1 : 1
            let next = [1, 2, 4, 8].first { Float($0) > sign * player.rate } ?? 8
            play(rate: sign * Float(next))
        }
    }
}
