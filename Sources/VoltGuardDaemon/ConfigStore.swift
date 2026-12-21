import Foundation
import VoltGuardCore

enum ConfigStore {
    static func loadOrCreateDefault(
        configPath: String = VoltGuardPaths.configPath,
        supportDir: String = VoltGuardPaths.supportDir
    ) -> VoltGuardConfig {
        let fileManager = FileManager.default
        let configURL = URL(fileURLWithPath: configPath)

        if fileManager.fileExists(atPath: configPath) {
            do {
                let data = try Data(contentsOf: configURL)
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = VoltGuardCodec.makeFastDateDecodingStrategy()
                let decoded = try decoder.decode(VoltGuardConfig.self, from: data).clamped()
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

    static func save(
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

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = VoltGuardCodec.makeFastDateEncodingStrategy()
        let data = try encoder.encode(config.clamped())

        let configURL = URL(fileURLWithPath: configPath)
        try data.write(to: configURL, options: .atomic)
        _ = chmod(configPath, 0o644)
    }

    static func loadRuntimeState(
        path: String = VoltGuardPaths.runtimeStatePath
    ) -> ControllerRuntimeState {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: path) else {
            return ControllerRuntimeState()
        }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = VoltGuardCodec.makeFastDateDecodingStrategy()
            return try decoder.decode(ControllerRuntimeState.self, from: data)
        } catch {
            DaemonLogger.warn("Could not load runtime state at \(path): \(error.localizedDescription)")
            return ControllerRuntimeState()
        }
    }

    static func saveRuntimeState(
        _ state: ControllerRuntimeState,
        path: String = VoltGuardPaths.runtimeStatePath,
        supportDir: String = VoltGuardPaths.supportDir
    ) throws {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: supportDir) {
            try fileManager.createDirectory(at: URL(fileURLWithPath: supportDir, isDirectory: true), withIntermediateDirectories: true)
            _ = chmod(supportDir, 0o755)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = VoltGuardCodec.makeFastDateEncodingStrategy()
        let data = try encoder.encode(state)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        _ = chmod(path, 0o644)
    }
}
