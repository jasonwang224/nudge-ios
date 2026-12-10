import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct NudgeSettings: View {
    @ObservedObject var store: ReminderStore
    @ObservedObject private var automaticBackup = AutomaticBackup.shared
    @Binding var appearance: NudgeAppearance
    let palette: NudgePalette

    @Environment(\.openURL) private var openURL
    @State private var exporting = false
    @State private var choosingBackupFolder = false
    @State private var showingBackupHelp = false
    @State private var importing = false
    @State private var document = ReminderBackupDocument()
    @State private var pendingBackup: ReminderBackup?
    @State private var confirming = false
    @State private var message: String?

    private var versionLabel: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "Version \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
    }

    private var backupPresentation: (title: String, detail: String, icon: String, color: Color) {
        if let issue = store.storageIssue {
            return ("Backup needs attention", issue, "exclamationmark.shield", palette.accent)
        }
        switch store.backupStatus {
        case "Automatic backup is ready.", "Recovered your reminders from the automatic backup.":
            return ("Automatic recovery copy is on", "Recover your reminders if data is damaged.",
                    "checkmark.shield", palette.green)
        case "Automatic backup starts with your first saved reminder.":
            return ("Automatic recovery copy is on", "Starts with your first saved reminder.",
                    "shield", palette.green)
        case "Checking automatic backupâ€¦":
            return ("Checking automatic backupâ€¦", "Checking your recovery copy.",
                    "clock", palette.secondary)
        default:
            return ("Backup needs attention", store.backupStatus,
                    "exclamationmark.shield", palette.accent)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                NudgeHeading(eyebrow: "", title: "Settings", subtitle: "", icon: "", palette: palette)
                    .padding(.bottom, 2)
                VStack(alignment: .leading, spacing: 10) {
                    Text("New reminder defaults").font(.footnote.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    PreferenceFields(preferences: $store.defaults, palette: palette, isDefaults: true)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Notifications").font(.footnote.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        Button {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                        } label: {
                            NudgeSettingsRow(title: "iPhone settings", icon: "bell", palette: palette) {
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.secondary)
                            }
                        }.buttonStyle(.plain)
                        Divider().overlay(palette.line.opacity(0.5)).padding(.horizontal, 14)
                        NudgeSettingsRow(title: "Snooze", icon: "clock", palette: palette) {
                            Text("15 minutes").font(.caption).foregroundStyle(palette.secondary)
                        }
                    }.nudgePanel(palette)
                    Text("Sound and vibration follow your iPhone settings.")
                        .font(.caption2).foregroundStyle(palette.secondary).padding(.horizontal, 3)
                }
                NudgeSettingsRow(title: "Appearance", icon: "moon", palette: palette) {
                    Menu {
                        Picker("Appearance", selection: $appearance) {
                            ForEach(NudgeAppearance.allCases) { style in Text(style.rawValue).tag(style) }
                        }
                    } label: {
                        NudgeMenuValue(value: appearance.rawValue, palette: palette)
                    }
                    .accessibilityLabel("Appearance, " + appearance.rawValue)
                }.nudgePanel(palette)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Backup").font(.footnote.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 0) {
                        Button { showingBackupHelp = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: backupPresentation.icon)
                                    .font(.system(size: 20, weight: .regular))
                                    .foregroundStyle(backupPresentation.color)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(backupPresentation.title)
                                        .font(.caption)
                                        .foregroundStyle(backupPresentation.color)
                                    Text(backupPresentation.detail)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondary)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Show backup information")
                        Rectangle().fill(palette.green.opacity(0.16)).frame(height: 1)
                        HStack(spacing: 0) {
                            Button {
                                do {
                                    document = ReminderBackupDocument(data: try store.exportBackup())
                                    exporting = true
                                } catch { message = "Could not export your reminders. Check the storage message and try again." }
                            } label: {
                                Label("Export", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            Divider().frame(height: 20)
                            Button { importing = true } label: {
                                Label("Import", systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                        }
                        .font(.caption).buttonStyle(.plain).foregroundStyle(palette.green)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                    .nudgePanel(palette, fill: palette.sage, radius: 18)
                    dailyExportCard
                }
                VStack(spacing: 7) {
                    Text(versionLabel).font(.caption)
                    Text("Developed by Jason Wang").font(.caption)
                }
                .foregroundStyle(palette.secondary)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 8)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
        }
        .sheet(isPresented: $choosingBackupFolder) {
            BackupFolderPicker(selected: { url in
                choosingBackupFolder = false
                Task { await automaticBackup.selectFolder(url) }
            }, cancelled: { choosingBackupFolder = false })
        }
        .alert("About backup", isPresented: $showingBackupHelp) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The app keeps a verified recovery copy on this iPhone and can restore it if the main database is damaged. Daily exports save separate files in your chosen folder. Choose Downloads once to allow access. Exports run when due while the app is open, and in the background when iOS allows. Keep a copy in iCloud Drive or elsewhere to protect against losing your phone.\n\nExport includes completed reminders. Import adds missing reminders; existing and previously deleted reminders are skipped. App defaults and appearance stay unchanged.")
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "Reminders-backup") { result in
            switch result {
            case .success: message = "Backup exported."
            case .failure: message = "The backup was not exported."
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { (result: Result<URL, Error>) in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                // Map larger exports where possible. Decode and validate the complete
                // backup before offering Import; no storage writes happen here.
                pendingBackup = try ReminderBackup.decode(Data(contentsOf: url, options: .mappedIfSafe))
                confirming = true
            } catch { message = "Choose a valid reminder backup exported by this app. Nothing was changed." }
        }
        .confirmationDialog("Import \(pendingBackup?.reminders.count ?? 0) reminders?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Import") {
                if let backup = pendingBackup { message = store.importBackup(backup) }
                pendingBackup = nil
            }
            Button("Cancel", role: .cancel) { pendingBackup = nil }
        } message: {
            Text("Only missing reminders will be added. Existing and previously deleted reminders are skipped. Imported overdue reminders may notify you.")
        }
        .alert("Backup", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
        .foregroundStyle(palette.ink)
        .background(palette.paper.ignoresSafeArea())

    }

    private var dailyExportCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Daily exports", systemImage: "folder.badge.gearshape")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.ink)
            Text(automaticBackup.isConfigured
                 ? "Every day · Keep the latest 7 backups"
                 : "Choose your Downloads folder to start daily backups.")
                .font(.caption).foregroundStyle(palette.secondary)
            if automaticBackup.isConfigured {
                Text("Folder: \(automaticBackup.folderName) / Nudge Backups")
                    .font(.caption).foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Last successful backup").font(.caption.weight(.semibold))
                if let last = automaticBackup.lastSuccess {
                    Text(last.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(palette.secondary)
                } else {
                    Text("Not yet").font(.caption).foregroundStyle(palette.secondary)
                }
            }
            if automaticBackup.isExporting {
                HStack(spacing: 8) {
                    ProgressView().tint(palette.green)
                    Text("Saving backup…").font(.caption).foregroundStyle(palette.secondary)
                }
            }
            if let issue = automaticBackup.issue {
                Text(issue).font(.caption).foregroundStyle(palette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 18) {
                Button { choosingBackupFolder = true } label: {
                    Label(automaticBackup.isConfigured ? "Change folder" : "Choose Downloads",
                          systemImage: "folder")
                        .frame(minHeight: 44)
                }
                if automaticBackup.isConfigured && automaticBackup.issue != nil {
                    Button("Retry") { Task { await automaticBackup.retry() } }
                        .frame(minHeight: 44)
                }
            }
            .font(.caption.weight(.semibold)).buttonStyle(.plain)
            .foregroundStyle(palette.green).disabled(automaticBackup.isExporting)
            Text("If iOS delays a background export, the app catches up when you open it. Only this app’s automatic exports are rotated; other files stay untouched.")
                .font(.caption2).foregroundStyle(palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nudgePanel(palette, fill: palette.sage, radius: 18)
    }

}


struct ReminderBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data = Data()
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw ReminderDatabase.Problem.invalid }
        data = contents
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
