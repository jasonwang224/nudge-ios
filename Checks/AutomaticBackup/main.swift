import Foundation

enum Injected: Error { case write, read, cancelled }
func rejects(_ name: String, _ operation: () throws -> Void) {
    do { try operation(); preconditionFailure("Expected failure: \(name)") } catch {}
}
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("daily-export-checks-\(UUID().uuidString)")
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
let owner = UUID()
let start = Date(timeIntervalSince1970: 1_800_000_000)
var reminder = Reminder(title: "Keep my reminders", notes: "Backup safety", due: start,
                        repeatAnchor: start, preferences: ReminderPreferences())
reminder.preferences.repeatRule = .daily
let data = try ReminderBackup.encode(snapshot: ReminderSnapshot(reminders: [reminder]))
let folder = root.appendingPathComponent(AutomaticBackupFiles.folderName)
var saved: [String] = []
for day in 0..<10 {
    let receipt = try AutomaticBackupFiles.writeVerified(data, directory: root, owner: owner,
                                                        now: start.addingTimeInterval(Double(day) * 86400))
    precondition(!receipt.cleanupFailed)
    saved.append(receipt.filename)
}
func ownedNames() throws -> Set<String> {
    Set(try fm.contentsOfDirectory(atPath: folder.path).filter {
        AutomaticBackupFiles.ownedDate($0, owner: owner) != nil
    })
}
let kept = try ownedNames()
precondition(kept == Set(saved.suffix(7)), "Keep exactly the newest seven")
for name in kept {
    let restored = try ReminderBackup.decode(Data(contentsOf: folder.appendingPathComponent(name)))
    precondition(restored.reminders == [reminder])
}

// Unrelated downloads, manual exports, and another installation's files are preserved.
let manual = folder.appendingPathComponent("Reminders-backup.json")
try data.write(to: manual)
let unrelated = root.appendingPathComponent("vacation.txt")
try Data("keep".utf8).write(to: unrelated)
let foreign = folder.appendingPathComponent(AutomaticBackupFiles.filename(owner: UUID(), now: start))
try data.write(to: foreign)
let malformed = folder.appendingPathComponent("Nudge-auto-\(owner.uuidString)-manual.json")
try data.write(to: malformed)
let symbolic = folder.appendingPathComponent(AutomaticBackupFiles.filename(owner: owner, now: start))
try fm.createSymbolicLink(at: symbolic, withDestinationURL: manual)
let directoryImpostor = folder.appendingPathComponent(AutomaticBackupFiles.filename(owner: owner, now: start))
try fm.createDirectory(at: directoryImpostor, withIntermediateDirectories: false)
_ = try AutomaticBackupFiles.writeVerified(data, directory: root, owner: owner, now: start.addingTimeInterval(11 * 86400))
for file in [manual, unrelated, foreign, malformed, symbolic, directoryImpostor] {
    precondition(fm.fileExists(atPath: file.path), "Never delete another file")
}
let beforeFailure = try ownedNames()
rejects("write failure") {
    _ = try AutomaticBackupFiles.writeVerified(data, directory: root, owner: owner, now: start,
                                               write: { _, _ in throw Injected.write })
}
let checked1 = try ownedNames() == beforeFailure
precondition(checked1)
rejects("corrupt input") {
    _ = try AutomaticBackupFiles.writeVerified(Data("{}".utf8), directory: root, owner: owner, now: start)
}
let checked2 = try ownedNames() == beforeFailure
precondition(checked2)
rejects("cancelled before writing") {
    _ = try AutomaticBackupFiles.writeVerified(data, directory: root, owner: owner, now: start,
                                               checkCancellation: { throw Injected.cancelled })
}
let checked3 = try ownedNames() == beforeFailure
precondition(checked3)
rejects("readback differs") {
    _ = try AutomaticBackupFiles.writeVerified(data, directory: root, owner: owner, now: start,
                                               read: { _ in Data("wrong bytes".utf8) })
}
let checked4 = try beforeFailure.isSubset(of: ownedNames())
precondition(checked4, "Readback failure must not prune anything")
rejects("read failure") {
    _ = try AutomaticBackupFiles.writeVerified(data, directory: root, owner: owner, now: start,
                                               read: { _ in throw Injected.read })
}
let checked5 = try beforeFailure.isSubset(of: ownedNames())
precondition(checked5)

// Cancellation during retention reports successful write, preserves older copies.
var checks = 0
let interrupted = try AutomaticBackupFiles.writeVerified(data, directory: root, owner: owner, now: start,
    checkCancellation: { checks += 1; if checks >= 3 { throw Injected.cancelled } })
precondition(interrupted.cleanupFailed)
let checked6 = try beforeFailure.isSubset(of: ownedNames())
precondition(checked6)
precondition(fm.fileExists(atPath: folder.appendingPathComponent(interrupted.filename).path))

// Even when the clock moves backward, the just-verified backup must survive retention.
let backward = try AutomaticBackupFiles.writeVerified(data, directory: root, owner: owner,
                                                       now: start.addingTimeInterval(-86400))
precondition(fm.fileExists(atPath: folder.appendingPathComponent(backward.filename).path))
let validRegular = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]).filter {
    let v = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    return AutomaticBackupFiles.ownedDate($0.lastPathComponent, owner: owner) != nil
        && v.isRegularFile == true && v.isSymbolicLink != true
}
precondition(validRegular.count == 7)

// A symlink in place of our folder must not redirect export or cleanup elsewhere.
let secondRoot = root.appendingPathComponent("second")
try fm.createDirectory(at: secondRoot, withIntermediateDirectories: false)
try fm.createSymbolicLink(at: secondRoot.appendingPathComponent(AutomaticBackupFiles.folderName), withDestinationURL: folder)
let beforeSymlink = try ownedNames()
rejects("symlink directory") {
    _ = try AutomaticBackupFiles.writeVerified(data, directory: secondRoot, owner: owner, now: start)
}
let checked7 = try ownedNames() == beforeSymlink
precondition(checked7)

// Daily means a local calendar day, including 23/25-hour daylight-saving days.
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
}
precondition(AutomaticBackupFiles.isDue(lastSuccess: nil, now: start, calendar: calendar))
precondition(!AutomaticBackupFiles.isDue(lastSuccess: date(3, 8, 0, 5), now: date(3, 8, 23), calendar: calendar))
precondition(AutomaticBackupFiles.isDue(lastSuccess: date(3, 8, 23), now: date(3, 9), calendar: calendar))
precondition(!AutomaticBackupFiles.isDue(lastSuccess: date(11, 1, 0, 5), now: date(11, 1, 23), calendar: calendar))
precondition(AutomaticBackupFiles.isDue(lastSuccess: date(11, 1, 23), now: date(11, 2), calendar: calendar))
precondition(AutomaticBackupFiles.isDue(lastSuccess: date(12, 10), now: date(12, 9), calendar: calendar))
precondition(AutomaticBackupFiles.ownedDate("../../Reminders.json", owner: owner) == nil)
print("Automatic daily export checks passed: seven-copy rotation, import roundtrip, manual/foreign/symlink preservation, write/read/validation/cancellation failures, backward clock, and DST daily boundaries.")
