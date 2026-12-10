import SwiftUI
import UIKit
import BackgroundTasks
import UniformTypeIdentifiers

@MainActor
final class AutomaticBackup: ObservableObject {
    static let shared = AutomaticBackup()
    static let taskIdentifier = "com.jasonwang224.nudge.daily-backup"
    private static let preferencesKey = "Nudge.dailyExport.v1"

    private struct Configuration: Codable {
        var owner = UUID()
        var bookmark: Data?
        var folderName = ""
        var lastSuccess: Date?
        var lastFile: String?
        var issue: String?
    }

    @Published private var configuration: Configuration
    @Published private(set) var isExporting = false
    private var lastAttempt: Date?
    var isConfigured: Bool { configuration.bookmark != nil }
    var folderName: String { configuration.folderName }
    var lastSuccess: Date? { configuration.lastSuccess }
    var lastFile: String? { configuration.lastFile }
    var issue: String? { configuration.issue }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.preferencesKey) {
            configuration = (try? JSONDecoder().decode(Configuration.self, from: data))
                ?? Configuration(issue: "Choose Downloads again to restore automatic exports. Existing backup files were kept.")
        } else {
            configuration = Configuration()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(configuration) {
            UserDefaults.standard.set(data, forKey: Self.preferencesKey)
        }
    }

    /// The folder picker grants access; no hardcoded path can grant access to Downloads.
    func selectFolder(_ url: URL) async {
        guard !isExporting else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw AutomaticBackupFiles.Problem.unsafeFolder
            }
            let bookmark = try url.bookmarkData(options: .minimalBookmark,
                includingResourceValuesForKeys: nil, relativeTo: nil)
            configuration.bookmark = bookmark
            configuration.folderName = url.lastPathComponent
            configuration.lastSuccess = nil
            configuration.lastFile = nil
            configuration.issue = nil
            lastAttempt = nil
            persist()
            await exportIfDue()
        } catch {
            configuration.issue = "Could not access that folder. Choose Downloads in Files and try again."
            persist()
        }
    }

    func retry() async {
        lastAttempt = nil
        await exportIfDue(force: true)
    }

    func exportIfDue(now: Date = .now, force: Bool = false) async {
        guard isConfigured, !isExporting, !Task.isCancelled else { return }
        guard force || AutomaticBackupFiles.isDue(lastSuccess: lastSuccess, now: now) else {
            scheduleNextRefresh(now: now)
            return
        }
        // A disconnected provider should not be hammered every foreground timer tick.
        if let lastAttempt, now.timeIntervalSince(lastAttempt) >= 0,
           now.timeIntervalSince(lastAttempt) < 300 { return }
        lastAttempt = now
        isExporting = true
        defer {
            isExporting = false
            scheduleNextRefresh()
        }
        do {
            guard let bookmark = configuration.bookmark else { return }
            // Reuse the same validated, non-truncating export as the manual Export button.
            // Failure to read the database cannot turn into an empty successful export.
            let data = try ReminderStore.shared.exportBackup()
            let owner = configuration.owner
            let worker = Task.detached(priority: .utility) {
                try Self.write(data, bookmark: bookmark, owner: owner, now: now)
            }
            let result = try await withTaskCancellationHandler(operation: {
                try await worker.value
            }, onCancel: { worker.cancel() })
            // A completed verified write remains a success even if background time expires
            // during cleanup. A cancelled/failed write never advances this timestamp.
            if let renewed = result.bookmark { configuration.bookmark = renewed }
            configuration.lastSuccess = now
            configuration.lastFile = result.receipt.filename
            configuration.issue = result.receipt.cleanupFailed
                ? "Backup saved. Some older automatic copies could not be removed yet."
                : nil
            persist()
        } catch is CancellationError {
            // iOS may end background time. Leave the previous success and files untouched.
        } catch {
            configuration.issue = "Daily export could not finish. Check that your backup folder is available, then Retry or choose Downloads again. Your reminders and earlier backups were kept."
            persist()
        }
    }

    private struct WriteResult {
        let receipt: AutomaticBackupFiles.Receipt
        let bookmark: Data?
    }

    nonisolated private static func write(_ data: Data, bookmark: Data, owner: UUID, now: Date) throws -> WriteResult {
        try Task.checkCancellation()
        var stale = false
        let directory = try URL(resolvingBookmarkData: bookmark, options: .withoutUI,
                                relativeTo: nil, bookmarkDataIsStale: &stale)
        let access = directory.startAccessingSecurityScopedResource()
        defer { if access { directory.stopAccessingSecurityScopedResource() } }
        let renewed = stale ? try directory.bookmarkData(options: .minimalBookmark,
            includingResourceValuesForKeys: nil, relativeTo: nil) : nil
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var outcome: Result<AutomaticBackupFiles.Receipt, Error>?
        coordinator.coordinate(writingItemAt: directory, options: .forMerging, error: &coordinationError) { coordinated in
            outcome = Result {
                try AutomaticBackupFiles.writeVerified(data, directory: coordinated, owner: owner, now: now,
                    checkCancellation: { try Task.checkCancellation() })
            }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw AutomaticBackupFiles.Problem.verificationFailed }
        return WriteResult(receipt: try outcome.get(), bookmark: renewed)
    }

    func scheduleNextRefresh(now: Date = .now) {
        guard isConfigured else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        if AutomaticBackupFiles.isDue(lastSuccess: lastSuccess, now: now) {
            request.earliestBeginDate = now.addingTimeInterval(3600)
        } else {
            request.earliestBeginDate = Calendar.autoupdatingCurrent.date(byAdding: .day, value: 1,
                to: Calendar.autoupdatingCurrent.startOfDay(for: now))
        }
        // Replaces only our own request. Does not touch notification scheduling.
        do { try BGTaskScheduler.shared.submit(request) }
        catch { /* Background Refresh may be disabled. Foreground catch-up still runs. */ }
    }
}

struct BackupFolderPicker: UIViewControllerRepresentable {
    let selected: (URL) -> Void
    let cancelled: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(selected: selected, cancelled: cancelled) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let selected: (URL) -> Void
        let cancelled: () -> Void
        init(selected: @escaping (URL) -> Void, cancelled: @escaping () -> Void) {
            self.selected = selected
            self.cancelled = cancelled
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { selected(url) } else { cancelled() }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { cancelled() }
    }
}
