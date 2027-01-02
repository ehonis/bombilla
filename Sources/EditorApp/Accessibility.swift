import AppKit

/// System accessibility settings in one place so every view honors Reduce
/// Motion, Increase Contrast and VoiceOver announcements the same way.
@MainActor
enum Accessibility {
    /// True when the person turned on Reduce Motion in System Settings.
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// True when the person turned on Increase Contrast in System Settings.
    static var increaseContrast: Bool {
        #if DEBUG
        if staged { return true }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    #if DEBUG
    /// Shown as with Increase Contrast, for a picture of it (`ui.stage`).
    static var staged = false
    #endif

    /// Animation duration, or zero when Reduce Motion is on.
    static func duration(_ seconds: TimeInterval) -> TimeInterval {
        reduceMotion ? 0 : seconds
    }

    /// Runs `changes` over `seconds`, or instantaneously under Reduce Motion.
    static func animate(_ seconds: TimeInterval, _ changes: (NSAnimationContext) -> Void, completion: (@MainActor @Sendable () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration(seconds)
            changes(ctx)
        } completionHandler: {
            guard let completion else { return }
            MainActor.assumeIsolated { completion() }
        }
    }

    /// Control hairline color: subtle normally, clearly raised when Increase Contrast is on.
    static var hairline: NSColor {
        NSColor.white.withAlphaComponent(increaseContrast ? 0.30 : 0.0)
    }

    /// Hairline width under Increase Contrast.
    static var hairlineWidth: CGFloat { increaseContrast ? 1 : 0 }

    /// Strokes a control outline when Increase Contrast is on.
    static func strokeControl(_ path: NSBezierPath) {
        guard increaseContrast else { return }
        path.lineWidth = hairlineWidth
        hairline.setStroke()
        path.stroke()
    }

    /// Announces a short message to VoiceOver.
    static func announce(_ message: String, in window: NSWindow? = nil, priority: NSAccessibilityPriorityLevel = .medium) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NSAccessibility.post(
            element: window ?? NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: trimmed,
                .priority: priority.rawValue,
            ]
        )
    }

    /// Watches System Settings display-option changes (Reduce Motion, Increase Contrast).
    @discardableResult
    static func observeDisplayOptions(_ handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }
}
