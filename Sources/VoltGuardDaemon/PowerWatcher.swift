import Foundation
import IOKit
import IOKit.pwr_mgt

/// Watches macOS system sleep and wake events via IORegisterForSystemPower
/// on a dedicated CFRunLoop thread.
final class PowerWatcher: @unchecked Sendable {
    private enum IOMessage {
        static let canSystemSleep: UInt32 = 0xE000_0270
        static let systemWillSleep: UInt32 = 0xE000_0280
        static let systemWillNotSleep: UInt32 = 0xE000_0290
        static let systemHasPoweredOn: UInt32 = 0xE000_0300
    }

    private let onWillSleep: @Sendable () -> Void
    private let onWake: @Sendable () -> Void

    private let lock = NSLock()
    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifierObject: io_object_t = 0
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var stopped = false

    init(
        onWillSleep: @escaping @Sendable () -> Void,
        onWake: @escaping @Sendable () -> Void
    ) {
        self.onWillSleep = onWillSleep
        self.onWake = onWake
    }

    func start() {
        lock.lock()
        guard thread == nil && !stopped else {
            lock.unlock()
            return
        }
        let worker = Thread { [weak self] in
            self?.runLoopMain()
        }
        worker.name = "com.voltguard.daemon.power-watcher"
        self.thread = worker
        lock.unlock()
        worker.start()
    }

    func stop() {
        lock.lock()
        stopped = true
        let rl = runLoop
        lock.unlock()

        if let rl {
            CFRunLoopStop(rl)
        }
    }

    private func runLoopMain() {
        let refCon = Unmanaged.passUnretained(self).toOpaque()
        var localNotifyPort: IONotificationPortRef?
        var localNotifier: io_object_t = 0

        let port = IORegisterForSystemPower(
            refCon,
            &localNotifyPort,
            powerNotificationCallback,
            &localNotifier
        )

        guard port != 0, let notifyPortRef = localNotifyPort else {
            DaemonLogger.error("IORegisterForSystemPower failed; sleep/wake protection disabled.")
            return
        }

        guard let currentRL = CFRunLoopGetCurrent() else {
            DaemonLogger.error("CFRunLoopGetCurrent() returned nil; sleep/wake protection disabled.")
            IODeregisterForSystemPower(&localNotifier)
            IONotificationPortDestroy(notifyPortRef)
            IOServiceClose(port)
            return
        }
        let runLoopSource = IONotificationPortGetRunLoopSource(notifyPortRef).takeUnretainedValue()
        CFRunLoopAddSource(currentRL, runLoopSource, .defaultMode)

        lock.lock()
        if stopped {
            lock.unlock()
            cleanup(port: port, notifyPortRef: notifyPortRef, notifier: &localNotifier, runLoop: currentRL, source: runLoopSource)
            return
        }
        self.rootPort = port
        self.notifyPort = notifyPortRef
        self.notifierObject = localNotifier
        self.runLoop = currentRL
        lock.unlock()

        DaemonLogger.info("PowerWatcher registered for macOS sleep/wake notifications.")
        CFRunLoopRun()

        lock.lock()
        var notifierToRelease = self.notifierObject
        self.rootPort = 0
        self.notifyPort = nil
        self.notifierObject = 0
        self.runLoop = nil
        lock.unlock()

        cleanup(port: port, notifyPortRef: notifyPortRef, notifier: &notifierToRelease, runLoop: currentRL, source: runLoopSource)
        DaemonLogger.info("PowerWatcher stopped.")
    }

    private func cleanup(
        port: io_connect_t,
        notifyPortRef: IONotificationPortRef,
        notifier: inout io_object_t,
        runLoop: CFRunLoop,
        source: CFRunLoopSource
    ) {
        CFRunLoopRemoveSource(runLoop, source, .defaultMode)
        IODeregisterForSystemPower(&notifier)
        IONotificationPortDestroy(notifyPortRef)
        IOServiceClose(port)
    }

    fileprivate func handlePowerMessage(messageType: UInt32, messageArgument: UnsafeMutableRawPointer?) {
        lock.lock()
        let port = self.rootPort
        lock.unlock()

        switch messageType {
        case IOMessage.canSystemSleep:
            IOAllowPowerChange(port, Int(bitPattern: messageArgument))

        case IOMessage.systemWillSleep:
            DaemonLogger.info("System will sleep: applying safety guards before sleep.")
            onWillSleep()
            IOAllowPowerChange(port, Int(bitPattern: messageArgument))

        case IOMessage.systemWillNotSleep:
            DaemonLogger.info("System cancelled sleep: restoring normal control state.")
            onWake()

        case IOMessage.systemHasPoweredOn:
            DaemonLogger.info("System woke from sleep: immediately re-asserting charge limit.")
            onWake()

        default:
            break
        }
    }
}

private func powerNotificationCallback(
    refCon: UnsafeMutableRawPointer?,
    service: io_service_t,
    messageType: UInt32,
    messageArgument: UnsafeMutableRawPointer?
) {
    guard let refCon else { return }
    let watcher = Unmanaged<PowerWatcher>.fromOpaque(refCon).takeUnretainedValue()
    watcher.handlePowerMessage(messageType: messageType, messageArgument: messageArgument)
}
