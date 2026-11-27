import AppKit
import CoreGraphics

final class AutoLockPreventionController: NSObject {
    private static let screenLockedNotification = Notification.Name("com.apple.screenIsLocked")
    private static let screenUnlockedNotification = Notification.Name("com.apple.screenIsUnlocked")

    var isEnabled = false

    var isRunning: Bool { timer != nil }

    private let idleThreshold: TimeInterval = 210
    private let anyInputEventType = CGEventType(rawValue: UInt32.max)!
    private var timer: Timer?
    private var isScreenLocked = false
    private var nextMovementTime: TimeInterval = 0

    override init() {
        super.init()

        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(screenDidLock(_:)), name: Self.screenLockedNotification, object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(screenDidUnlock(_:)), name: Self.screenUnlockedNotification, object: nil, suspensionBehavior: .deliverImmediately)
        isScreenLocked = Self.currentSessionIsLocked
    }

    func start() {
        guard isEnabled, !isRunning, AccessibilityPermission.isTrusted else { return }

        // Also check the current session when starting, in case it was already locked
        // at launch or a distributed notification was missed.
        if Self.currentSessionIsLocked {
            isScreenLocked = true
            return
        }
        if isScreenLocked {
            isScreenLocked = false
            nextMovementTime = ProcessInfo.processInfo.systemUptime + idleThreshold
        }

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkIdleTime()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NSLog("MouseTool 自动防锁屏已启动")
    }

    func stop() {
        stopTimer()
        nextMovementTime = 0
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func screenDidLock(_ notification: Notification) {
        isScreenLocked = true
        stopTimer()
        NSLog("MouseTool 已锁屏，自动防锁屏已暂停")
    }

    @objc private func screenDidUnlock(_ notification: Notification) {
        isScreenLocked = false
        // Start a fresh inactivity window after unlocking.
        nextMovementTime = ProcessInfo.processInfo.systemUptime + idleThreshold
        start()
    }

    private static var currentSessionIsLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return true
        }
        // macOS exposes this lock flag in the session dictionary without a named SDK constant.
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private func checkIdleTime() {
        guard isEnabled, AccessibilityPermission.isTrusted else { return }

        if Self.currentSessionIsLocked {
            isScreenLocked = true
            stopTimer()
            return
        }
        guard !isScreenLocked else { return }

        // kCGAnyInputEventType includes keyboard, mouse and tablet activity.
        let idleTime = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInputEventType)
        guard idleTime.isFinite, idleTime >= idleThreshold else { return }

        let now = ProcessInfo.processInfo.systemUptime
        // Keep a cooldown even if macOS does not count our synthetic events as input.
        guard now >= nextMovementTime else { return }

        if moveMouseAndRestore() {
            nextMovementTime = now + idleThreshold
        }
    }

    private func moveMouseAndRestore() -> Bool {
        guard !isScreenLocked, !Self.currentSessionIsLocked else { return false }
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
        DistributedNotificationCenter.default().removeObserver(self)
        timer?.invalidate()
    }
}
