import Foundation

/// Foundation `Codable` JSON codec for VoltGuard IPC frames and persisted configuration files.
/// Wire frames are compact single-line JSON (no `.prettyPrinted`) because socket messages are newline-delimited.
public enum VoltGuardCodec {
    public static func makeDateEncodingStrategy() -> JSONEncoder.DateEncodingStrategy {
        .iso8601
    }

    public static func makeDateDecodingStrategy() -> JSONDecoder.DateDecodingStrategy {
        .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = parseISO8601String(string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(string)"
            )
        }
    }

    public static func makeEncoder(prettyPrinted: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = makeDateEncodingStrategy()
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = makeDateDecodingStrategy()
        return decoder
    }

    public static func encodeCommandLine(_ command: IPCCommand) throws -> Data {
        var data = try makeEncoder().encode(command)
        data.append(0x0A)
        return data
    }

    public static func encodeResponse(_ response: IPCResponse, appendNewline: Bool = false) -> Data {
        var data: Data
        do {
            data = try makeEncoder().encode(response)
        } catch {
            data = Data(#"{"ok":false,"error":"Failed to encode IPC response"}"#.utf8)
        }
        if appendNewline {
            data.append(0x0A)
        }
        return data
    }

    public static func encodeStatus(_ status: DaemonStatus) throws -> Data {
        try makeEncoder().encode(status)
    }

    public static func decodeCommand(from data: Data) throws -> IPCCommand {
        try makeDecoder().decode(IPCCommand.self, from: data)
    }

    public static func decodeResponse(from data: Data) throws -> IPCResponse {
        try makeDecoder().decode(IPCResponse.self, from: data)
    }

    public static func decodeStatus(from data: Data) throws -> DaemonStatus {
        try makeDecoder().decode(DaemonStatus.self, from: data)
    }

    public static func parseISO8601String(_ string: String) -> Date? {
        let standard = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        if let date = try? standard.parse(string) {
            return date
        }
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return try? fractional.parse(string)
    }
}
