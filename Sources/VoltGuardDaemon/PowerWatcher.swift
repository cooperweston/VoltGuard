import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

/// Watches macOS system sleep/wake events via `IORegisterForSystemPower`
/// AND battery/AC power-source transitions via `IOPSNotificationCreateRunLoopSource`
/// on a single dedicated CFRunLoop thread (zero polling overhead).
final class PowerWatcher: @unchecked Sendable {
    private enum IOMessage {
        static let canSystemSleep: UInt32 = 0xE000_0270
        static let systemWillSleep: UInt32 = 0xE000_0280
        static let systemWillNotSleep: UInt32 = 0xE000_0290
        static let systemHasPoweredOn: UInt32 = 0xE000_0300
    }

    private let onWillSleep: @Sendable () -> Void
    private let onWake: @Sendable () -> Void
    private let onPowerSourceChanged: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifierObject: io_object_t = 0
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var stopped = false
    private var operational = false
    private var startSemaphore: DispatchSemaphore?
    private var stopSemaphore: DispatchSemaphore?

    var isOperational: Bool {
        lock.lock()
        defer { lock.unlock() }
        return operational
    }

    init(
        onWillSleep: @escaping @Sendable () -> Void,
        onWake: @escaping @Sendable () -> Void,
        onPowerSourceChanged: (@Sendable () -> Void)? = nil
    ) {
        self.onWillSleep = onWillSleep
        self.onWake = onWake
        self.onPowerSourceChanged = onPowerSourceChanged
    }

    /// Starts the power watcher thread and waits (up to 2s) for sleep/wake registration readiness.
    /// Returns `true` only if `IORegisterForSystemPower` succeeded and the run loop is active.
    @discardableResult
    func start() -> Bool {
        lock.lock()
        guard thread == nil && !stopped else {
            let ready = operational
            lock.unlock()
            return ready
        }
        let sem = DispatchSemaphore(value: 0)
        self.startSemaphore = sem
        self.stopSemaphore = DispatchSemaphore(value: 0)
        let worker = Thread { [weak self] in
            self?.runLoopMain()
        }
        worker.name = "com.voltguard.daemon.power-watcher"
        self.thread = worker
        lock.unlock()
        worker.start()

        _ = sem.wait(timeout: .now() + .seconds(2))
        lock.lock()
        let ready = operational
        lock.unlock()
        return ready
    }

    private func signalStartComplete(ready: Bool) {
        lock.lock()
        self.operational = ready
        let sem = self.startSemaphore
        self.startSemaphore = nil
        lock.unlock()
        sem?.signal()
    }

    func stop() {
        lock.lock()
        stopped = true
        let rl = runLoop
        let sem = stopSemaphore
        let hasWorker = (thread != nil)
        lock.unlock()

        if let rl {
            CFRunLoopStop(rl)
        }
        if hasWorker, let sem {
            _ = sem.wait(timeout: .now() + .seconds(1))
        }
    }

    private func signalStopComplete() {
        lock.lock()
        let sem = self.stopSemaphore
        self.stopSemaphore = nil
        self.thread = nil
        lock.unlock()
        sem?.signal()
    }

    private func runLoopMain() {
        defer { signalStopComplete() }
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
            signalStartComplete(ready: false)
            return
        }

        guard let currentRL = CFRunLoopGetCurrent() else {
            DaemonLogger.error("CFRunLoopGetCurrent() returned nil; sleep/wake protection disabled.")
            IODeregisterForSystemPower(&localNotifier)
            IONotificationPortDestroy(notifyPortRef)
            IOServiceClose(port)
            signalStartComplete(ready: false)
            return
        }
        let runLoopSource = IONotificationPortGetRunLoopSource(notifyPortRef).takeUnretainedValue()
        CFRunLoopAddSource(currentRL, runLoopSource, .defaultMode)

        // Also attach IOKit power-source change notification on this exact same CFRunLoop
        let psSource: CFRunLoopSource? = IOPSNotificationCreateRunLoopSource(
            powerSourceChangedCallback,
            refCon
        )?.takeRetainedValue()
        if let psSource {
            CFRunLoopAddSource(currentRL, psSource, .defaultMode)
        }

        lock.lock()
        if stopped {
            lock.unlock()
            signalStartComplete(ready: false)
            cleanup(
                port: port,
                notifyPortRef: notifyPortRef,
                notifier: &localNotifier,
                runLoop: currentRL,
                source: runLoopSource,
                powerSourceRunLoopSource: psSource
            )
            return
        }
        self.rootPort = port
        self.notifyPort = notifyPortRef
        self.notifierObject = localNotifier
        self.runLoop = currentRL
        lock.unlock()

        signalStartComplete(ready: true)
        DaemonLogger.info("PowerWatcher registered for macOS sleep/wake and power-source notifications.")
        CFRunLoopRun()

        lock.lock()
        var notifierToRelease = self.notifierObject
        self.rootPort = 0
        self.notifyPort = nil
        self.notifierObject = 0
        self.runLoop = nil
        self.operational = false
        lock.unlock()

        cleanup(
            port: port,
            notifyPortRef: notifyPortRef,
            notifier: &notifierToRelease,
            runLoop: currentRL,
            source: runLoopSource,
            powerSourceRunLoopSource: psSource
        )
        DaemonLogger.info("PowerWatcher stopped.")
    }

    private func cleanup(
        port: io_connect_t,
        notifyPortRef: IONotificationPortRef,
        notifier: inout io_object_t,
        runLoop: CFRunLoop,
        source: CFRunLoopSource,
        powerSourceRunLoopSource: CFRunLoopSource?
    ) {
        if let psSource = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(runLoop, psSource, .defaultMode)
        }
        CFRunLoopRemoveSource(runLoop, source, .defaultMode)
        IODeregisterForSystemPower(&notifier)
        IONotificationPortDestroy(notifyPortRef)
        IOServiceClose(port)
    }

    fileprivate func handlePowerMessage(messageType: UInt32, messageArgument: UnsafeMutableRawPointer?) {
        lock.lock()
        let port = self.rootPort
        let isStopped = self.stopped
        lock.unlock()

        switch messageType {
        case IOMessage.canSystemSleep:
            IOAllowPowerChange(port, Int(bitPattern: messageArgument))

        case IOMessage.systemWillSleep:
            if !isStopped {
                DaemonLogger.info("System will sleep: applying safety guards before sleep.")
                onWillSleep()
            }
            IOAllowPowerChange(port, Int(bitPattern: messageArgument))

        case IOMessage.systemWillNotSleep:
            guard !isStopped else { return }
            DaemonLogger.info("System cancelled sleep: restoring normal control state.")
            onWake()

        case IOMessage.systemHasPoweredOn:
            guard !isStopped else { return }
            DaemonLogger.info("System woke from sleep: immediately re-asserting charge limit.")
            onWake()

        default:
            break
        }
    }

    fileprivate func handlePowerSourceChanged() {
        lock.lock()
        let isStopped = self.stopped
        lock.unlock()
        guard !isStopped else { return }
        onPowerSourceChanged?()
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

private func powerSourceChangedCallback(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let watcher = Unmanaged<PowerWatcher>.fromOpaque(context).takeUnretainedValue()
    watcher.handlePowerSourceChanged()
}
