import AppKit
import CoreGraphics

final class AutoLockPreventionController {
    var isEnabled = false

    var isRunning: Bool { timer != nil }

    private let idleThreshold: TimeInterval = 210
    private let anyInputEventType = CGEventType(rawValue: UInt32.max)!
    private var timer: Timer?
    private var lastMovementTime: TimeInterval?

    func start() {
        guard isEnabled, !isRunning, AccessibilityPermission.isTrusted else { return }

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkIdleTime()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NSLog("MouseTool 自动防锁屏已启动")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lastMovementTime = nil
    }

    private func checkIdleTime() {
        guard isEnabled, AccessibilityPermission.isTrusted else { return }

        // kCGAnyInputEventType includes keyboard, mouse and tablet activity.
        let idleTime = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInputEventType)
        guard idleTime.isFinite, idleTime >= idleThreshold else { return }

        let now = ProcessInfo.processInfo.systemUptime
        // Keep a cooldown even if macOS does not count our synthetic events as input.
        if let lastMovementTime, now - lastMovementTime < idleThreshold { return }

        if moveMouseAndRestore() {
            lastMovementTime = now
        }
    }

    private func moveMouseAndRestore() -> Bool {
        guard let currentEvent = CGEvent(source: nil),
              let source = CGEventSource(stateID: .hidSystemState) else { return false }
        source.localEventsSuppressionInterval = 0

        let originalPoint = currentEvent.location
        guard let screen = NSScreen.screens.first(where: { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayBounds(number.uint32Value).contains(originalPoint)
        }), let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }

        let bounds = CGDisplayBounds(number.uint32Value)
        // Quartz uses points; account for Retina scaling to move one physical pixel.
        let distance = 1 / screen.backingScaleFactor
        let offset = originalPoint.x + distance < bounds.maxX ? distance : -distance
        let movedPoint = CGPoint(x: originalPoint.x + offset, y: originalPoint.y)

        guard let moveEvent = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: movedPoint, mouseButton: .left),
              let restoreEvent = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: originalPoint, mouseButton: .left) else { return false }

        moveEvent.flags.insert(.maskNonCoalesced)
        restoreEvent.flags.insert(.maskNonCoalesced)
        moveEvent.post(tap: .cghidEventTap)
        restoreEvent.post(tap: .cghidEventTap)
        return true
    }

    deinit {
        timer?.invalidate()
    }
}
