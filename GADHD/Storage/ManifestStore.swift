import Foundation

@MainActor
protocol AppManifestStoring: AnyObject {
    func load() throws -> AppManifest?
    func save(_ manifest: AppManifest) throws
    func reset(_ manifest: AppManifest) throws
}

@MainActor
final class JSONManifestStore: AppManifestStoring {
    private let fileURL: URL

    init(fileURL: URL = JSONManifestStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    func load() throws -> AppManifest? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: fileURL)
            return try makeDecoder().decode(AppManifest.self, from: data)
        } catch {
            throw AppStateError.stateReadFailed(error.localizedDescription)
        }
    }

    func save(_ manifest: AppManifest) throws {
        try write(manifest)
    }

    func reset(_ manifest: AppManifest) throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [
                .withFullDate,
                .withTime,
                .withDashSeparatorInDate,
                .withColonSeparatorInTime
            ]
            let timestamp = formatter.string(from: Date())
                .replacingOccurrences(of: ":", with: "-")
            let backupName = "state-corrupt-\(timestamp)-\(UUID().uuidString).json"
            let backupURL = fileURL
                .deletingLastPathComponent()
                .appendingPathComponent(backupName)
            do {
                try FileManager.default.moveItem(at: fileURL, to: backupURL)
            } catch {
                throw AppStateError.stateWriteFailed(
                    "Cannot preserve the unreadable state file. \(error.localizedDescription)"
                )
            }
        }
        try write(manifest)
    }

    private func write(_ manifest: AppManifest) throws {
        let directoryURL = fileURL.deletingLastPathComponent()

        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
            let data = try makeEncoder().encode(manifest)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw AppStateError.stateWriteFailed(error.localizedDescription)
        }
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func defaultFileURL() -> URL {
        let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())

        return applicationSupport
            .appendingPathComponent("com.abossard.GADHD", isDirectory: true)
            .appendingPathComponent("state.json")
    }
}

