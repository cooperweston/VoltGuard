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
                decoder.dateDecodingStrategy = .iso8601
                let decoded = try decoder.decode(VoltGuardConfig.self, from: data).clamped()
                DaemonLogger.info("Loaded config from \(configPath) (enabled=\(decoded.enabled), limit=\(decoded.chargeLimitUI)%, offset=\(decoded.hardwareOffset))")
                return decoded
            } catch {
                DaemonLogger.error("Failed to decode config at \(configPath): \(error.localizedDescription). Recreating default config.")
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
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(config.clamped())

        let configURL = URL(fileURLWithPath: configPath)
        try data.write(to: configURL, options: .atomic)
        _ = chmod(configPath, 0o644)
    }
}
