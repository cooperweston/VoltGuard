import Foundation
import VoltGuardCore

public enum ConfigStore {
    public static func loadOrCreateDefault(
        configPath: String = VoltGuardPaths.configPath,
        supportDir: String = VoltGuardPaths.supportDir
    ) -> VoltGuardConfig {
        let fileManager = FileManager.default
        let configURL = URL(fileURLWithPath: configPath)

        if fileManager.fileExists(atPath: configPath) {
            do {
                let data = try Data(contentsOf: configURL)
                let decoded = try VoltGuardCodec.makeDecoder().decode(VoltGuardConfig.self, from: data).clamped()
                DaemonLogger.info("Loaded config from \(configPath) (enabled=\(decoded.enabled), limit=\(decoded.chargeLimitUI)%, offset=\(decoded.hardwareOffset))")
                return decoded
            } catch {
                let ts = Int(Date().timeIntervalSince1970)
                let backupPath = "\(configPath).corrupt-\(ts)"
                do {
                    try fileManager.moveItem(atPath: configPath, toPath: backupPath)
                    DaemonLogger.error("Failed to decode config at \(configPath): \(error.localizedDescription). Backed up unreadable file to \(backupPath) and recreating default config.")
                } catch {
                    DaemonLogger.error("Failed to decode config at \(configPath): \(error.localizedDescription) (backup also failed). Recreating default config.")
                }
            }
        }

        let defaultConfig = VoltGuardConfig().clamped()
        do {
            try save(defaultConfig, configPath: configPath, supportDir: supportDir)
            DaemonLogger.info("Created default config at \(configPath) (limit=\(defaultConfig.chargeLimitUI)%, offset=\(defaultConfig.hardwareOffset), BCLM=\(defaultConfig.effectiveHardwareLimitForTarget))")
        } catch {
            DaemonLogger.error("Failed to write default config at \(configPath): \(error.localizedDescription)")
        }
        return defaultConfig
    }

    public static func save(
        _ config: VoltGuardConfig,
        configPath: String = VoltGuardPaths.configPath,
        supportDir: String = VoltGuardPaths.supportDir
    ) throws {
        let fileManager = FileManager.default
        let dirURL = URL(fileURLWithPath: supportDir, isDirectory: true)
        if !fileManager.fileExists(atPath: supportDir) {
            try fileManager.createDirectory(at: dirURL, withIntermediateDirectories: true)
            _ = chmod(supportDir, 0o755)
        }

        let data = try VoltGuardCodec.makeEncoder(prettyPrinted: true).encode(config.clamped())
        try data.write(to: URL(fileURLWithPath: configPath), options: .atomic)
        _ = chmod(configPath, 0o644)
    }

    public static func loadRuntimeState(
        path: String = VoltGuardPaths.runtimeStatePath
    ) -> ControllerRuntimeState {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: path) else {
            return ControllerRuntimeState()
        }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            return try VoltGuardCodec.makeDecoder().decode(ControllerRuntimeState.self, from: data)
        } catch {
            DaemonLogger.warn("Could not load runtime state at \(path): \(error.localizedDescription)")
            return ControllerRuntimeState()
        }
    }

    public static func saveRuntimeState(
        _ state: ControllerRuntimeState,
        path: String = VoltGuardPaths.runtimeStatePath,
        supportDir: String = VoltGuardPaths.supportDir
    ) throws {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: supportDir) {
            try fileManager.createDirectory(at: URL(fileURLWithPath: supportDir, isDirectory: true), withIntermediateDirectories: true)
            _ = chmod(supportDir, 0o755)
        }
        let encoder = VoltGuardCodec.makeEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        _ = chmod(path, 0o644)
    }
}

/// Coalesces asynchronous config and runtime-state writes on a background serial queue
/// with bounded exponential backoff on transient failures and synchronous flush before sleep/exit.
public final class PersistenceCoordinator: @unchecked Sendable {
    public let configPath: String
    public let runtimeStatePath: String
    public let supportDir: String

    private let queue = DispatchQueue(label: "com.voltguard.daemon.persist", qos: .utility)
    private let onErrorChanged: @Sendable (String?) -> Void

    private var pendingConfig: VoltGuardConfig?
    private var pendingRuntimeState: ControllerRuntimeState?
    private var drainScheduled = false
    private var retryAttempt = 0

    public init(
        configPath: String = VoltGuardPaths.configPath,
        runtimeStatePath: String = VoltGuardPaths.runtimeStatePath,
        supportDir: String = VoltGuardPaths.supportDir,
        onErrorChanged: @escaping @Sendable (String?) -> Void = { _ in }
    ) {
        self.configPath = configPath
        self.runtimeStatePath = runtimeStatePath
        self.supportDir = supportDir
        self.onErrorChanged = onErrorChanged
    }

    public func scheduleSave(config: VoltGuardConfig) {
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingConfig = config
            self.retryAttempt = 0
            self.scheduleDrainLocked(delayMs: 50)
        }
    }

    public func scheduleSave(runtimeState: ControllerRuntimeState) {
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingRuntimeState = runtimeState
            self.retryAttempt = 0
            self.scheduleDrainLocked(delayMs: 50)
        }
    }

    public func flushSync() {
        queue.sync {
            self.drainLocked(isFinalFlush: true)
        }
    }

    private func scheduleDrainLocked(delayMs: Int) {
        guard !drainScheduled else { return }
        drainScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
            self?.drainLocked(isFinalFlush: false)
        }
    }

    private func drainLocked(isFinalFlush: Bool) {
        drainScheduled = false
        var errors: [String] = []
        var hadFailure = false

        if let toSave = pendingConfig {
            pendingConfig = nil
            do {
                try ConfigStore.save(toSave, configPath: configPath, supportDir: supportDir)
            } catch {
                hadFailure = true
                if pendingConfig == nil {
                    pendingConfig = toSave
                }
                errors.append("Config save failed: \(error.localizedDescription)")
                DaemonLogger.error("Failed to persist config to \(configPath): \(error.localizedDescription)")
            }
        }
        if let stateToSave = pendingRuntimeState {
            pendingRuntimeState = nil
            do {
                try ConfigStore.saveRuntimeState(stateToSave, path: runtimeStatePath, supportDir: supportDir)
            } catch {
                hadFailure = true
                if pendingRuntimeState == nil {
                    pendingRuntimeState = stateToSave
                }
                errors.append("Runtime state save failed: \(error.localizedDescription)")
                DaemonLogger.error("Failed to persist runtime state to \(runtimeStatePath): \(error.localizedDescription)")
            }
        }

        let combinedError: String? = errors.isEmpty ? nil : errors.joined(separator: "; ")
        if hadFailure {
            if !isFinalFlush && retryAttempt < 5 {
                retryAttempt += 1
                let backoffMs = min(16_000, 1_000 * (1 << (retryAttempt - 1)))
                scheduleDrainLocked(delayMs: backoffMs)
            }
        } else {
            retryAttempt = 0
        }

        if !isFinalFlush {
            onErrorChanged(combinedError)
        }
    }
}
