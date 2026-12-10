import Foundation

/// External exports only. This code never opens or changes the live database.
enum AutomaticBackupFiles {
    static let folderName = "Nudge Backups"
    static let keepCount = 7

    struct Receipt {
        let filename: String
        let cleanupFailed: Bool
    }

    enum Problem: Error { case unsafeFolder, verificationFailed }

    static func isDue(lastSuccess: Date?, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        guard let lastSuccess else { return true }
        return !calendar.isDate(lastSuccess, inSameDayAs: now)
    }

    private static func formatter() -> DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        format.isLenient = false
        return format
    }

    static func filename(owner: UUID, now: Date, nonce: UUID = UUID()) -> String {
        "Nudge-auto-\(owner.uuidString)-\(formatter().string(from: now))-\(nonce.uuidString).json"
    }

    static func ownedDate(_ name: String, owner: UUID) -> Date? {
        let prefix = "Nudge-auto-\(owner.uuidString)-"
        guard name.hasPrefix(prefix), name.hasSuffix(".json") else { return nil }
        let body = String(name.dropFirst(prefix.count).dropLast(5))
        guard body.count == 60 else { return nil }
        let stamp = String(body.prefix(23))
        guard body.dropFirst(23).first == "-", UUID(uuidString: String(body.suffix(36))) != nil,
              let date = formatter().date(from: stamp), formatter().string(from: date) == stamp else { return nil }
        return date
    }

    /// Caller coordinates the selected directory and holds its security-scoped access.
    /// Injected IO lets regression checks prove that failures never prune older copies.
    static func writeVerified(_ data: Data, directory: URL, owner: UUID, now: Date,
                              checkCancellation: () throws -> Void = {},
                              write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) },
                              read: (URL) throws -> Data = { try Data(contentsOf: $0) }) throws -> Receipt {
        _ = try ReminderBackup.decode(data)
        try checkCancellation()
        let fm = FileManager.default
        let folder = directory.appendingPathComponent(folderName, isDirectory: true)
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw Problem.unsafeFolder }
        let name = filename(owner: owner, now: now)
        let destination = folder.appendingPathComponent(name)
        try checkCancellation()
        try write(data, destination)
        let verified = try read(destination)
        guard verified == data else { throw Problem.verificationFailed }
        _ = try ReminderBackup.decode(verified)

        // Never prune before the new export has passed an exact readback and validation.
        // Only this installation's valid automatic exports are eligible, never manual files,
        // directories, symlinks, or another installation's exports.
        var cleanupFailed = false
        do {
            try checkCancellation()
            let entries = try fm.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            var candidates: [(url: URL, date: Date)] = []
            for url in entries where url.lastPathComponent != name {
                guard let date = ownedDate(url.lastPathComponent, owner: owner) else { continue }
                let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { continue }
                // Keep damaged/unrecognized files for inspection rather than deleting them.
                guard (try? ReminderBackup.decode(read(url))) != nil else { continue }
                candidates.append((url, date))
            }
            candidates.sort { $0.date == $1.date ? $0.url.lastPathComponent > $1.url.lastPathComponent : $0.date > $1.date }
            for old in candidates.dropFirst(keepCount - 1) {
                try checkCancellation()
                try fm.removeItem(at: old.url)
            }
        } catch {
            // The new backup is valid even if cleanup is interrupted. Retry on the next export.
            cleanupFailed = true
        }
        return Receipt(filename: name, cleanupFailed: cleanupFailed)
    }
}
