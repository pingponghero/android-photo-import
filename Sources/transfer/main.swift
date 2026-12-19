import Foundation
import TransferKit

// Small command-line front end for the engine (parity with reference/sync_s23.py).
//
//   transfer devices
//   transfer plan   [options]     dry run: show what would be copied
//   transfer import [options]     copy new files
//
// Options: --dest DIR  --source PHONE_DIR (repeatable)  --template "{YYYY}/[{M}] {MMMM}"
//          --checksum  --include-trashed  --adb PATH

let usage = """
usage: transfer devices | install-adb | months | plan | import
                [--dest DIR] [--source PHONE_DIR]... [--template T] [--month YYYY-MM]...
                [--checksum] [--include-trashed] [--adb PATH] [--limit N]
                [--backup DIR [--allow-same-volume]] [--delete [--include-synced]]
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first, ["devices", "plan", "import", "install-adb", "thumbs", "months"].contains(command) else { fail(usage) }
args.removeFirst()

// `transfer install-adb [DIR]`: the same one-time download the app does (for testing and CI).
if command == "install-adb" {
    let dir = args.first.map { URL(fileURLWithPath: $0) } ?? AdbInstaller.defaultInstallDirectory()
    let installer = AdbInstaller(installDirectory: dir)
    let started = Date()
    do {
        try await installer.install { p in
            print(String(format: "\rdownloading %3.0f%%", p * 100), terminator: ""); fflush(stdout)
        }
        print(String(format: "\ninstalled %@ in %.1fs", installer.adbURL.path, Date().timeIntervalSince(started)))
    } catch { fail("\ninstall failed: \(error)") }
    exit(0)
}

var dest = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Photos")
var sources: [String] = []
var templateText = FolderTemplate.defaultText
var checksum = false, includeTrashed = false
var adbPath: String?
var limit: Int?
var onlyName: String?
var monthCodes: [MonthKey] = []
var backupDir: URL?
var deleteAfter = false
var includeSynced = false
var allowSameVolume = false

var i = 0
func value(_ flag: String) -> String {
    i += 1
    guard i < args.count else { fail("\(flag) needs a value") }
    return args[i]
}
while i < args.count {
    switch args[i] {
    case "--dest": dest = URL(fileURLWithPath: (value("--dest") as NSString).expandingTildeInPath)
    case "--source": sources.append(value("--source"))
    case "--template": templateText = value("--template")
    case "--checksum": checksum = true
    case "--include-trashed": includeTrashed = true
    case "--adb": adbPath = value("--adb")
    case "--month": // YYYY-MM, repeatable: import only these months
        guard let m = MonthKey(code: value("--month")) else { fail("--month needs YYYY-MM, like 2026-01") }
        monthCodes.append(m)
    case "--only": onlyName = value("--only")        // only files with this exact name
    case "--backup": backupDir = URL(fileURLWithPath: (value("--backup") as NSString).expandingTildeInPath)
    case "--include-synced": includeSynced = true     // with --delete: also files copied by an EARLIER run (still checksum-verified)
    case "--delete": deleteAfter = true               // offer to free phone space after verification
    case "--allow-same-volume": allowSameVolume = true   // TESTING ONLY: backup on the Mac's own disk
    case "--limit": limit = Int(value("--limit"))   // import at most N files (handy for testing)
    default: fail("unknown option \(args[i])\n\(usage)")
    }
    i += 1
}

func humanBytes(_ b: Int64) -> String { String(format: "%.2f GB", Double(b) / 1e9) }
func eta(_ s: Double) -> String {
    let t = Int(s); let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%dh%02dm", h, m) : String(format: "%dm%02ds", m, sec)
}

func run() async {
    do {
        let adbURL = try AdbTransport.locateAdb(explicit: adbPath)
        var transport = AdbTransport(adbURL: adbURL)
        // Only stop adb's server afterwards if we were the one who started it.
        let startedServer = !AdbTransport.isServerRunning(port: transport.serverPort)
        func shutdown() async { if startedServer { await transport.killServer() } }
        let state = try await transport.connectionState()
        switch state {
        case .noDevice: await shutdown(); fail("No phone found. Plug it in and enable USB debugging.")
        case .unauthorized(let d): await shutdown(); fail("Phone \(d.serial) is waiting for you to tap \"Allow USB debugging\" on its screen.")
        case .offline(let d): await shutdown(); fail("Phone \(d.serial) is offline. Unplug and replug the cable.")
        case .adbError(let m): await shutdown(); fail("adb problem: \(m)")
        case .multiple(let ds): await shutdown(); fail("Several phones connected (\(ds.map(\.serial).joined(separator: ", "))). Unplug all but one.")
        case .connected(let d):
            if command == "devices" { print("\(d.serial)  \(d.model ?? "")  connected"); await shutdown(); return }
            transport.serial = d.serial
        }

        if command == "thumbs" {
            // Benchmark: thumbnails for the newest N photos (cold cache), then again (warm), then 3 videos.
            let folder = sources.first ?? "/sdcard/DCIM/Camera"
            let files = try await transport.listFiles(in: folder).sorted { $0.mtime > $1.mtime }
            let images = Array(files.filter { $0.kind == .image }.prefix(limit ?? 50))
            let videos = Array(files.filter { $0.kind == .video }.prefix(3))
            let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("api-thumb-bench-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: cacheDir) }
            let service = ThumbnailService(transport: transport, cache: ThumbnailCache(directory: cacheDir))
            func timeIt(_ label: String, _ items: [RemoteFile]) async {
                let t0 = Date(); var ok = 0; var bytes = 0
                await withTaskGroup(of: Int?.self) { g in
                    for f in items { g.addTask { await service.thumbnail(for: f)?.count } }
                    for await r in g { if let r { ok += 1; bytes += r } }
                }
                let dt = Date().timeIntervalSince(t0)
                print(String(format: "%@: %d/%d thumbnails in %.2fs (%.0f ms each), %d KB total", label, ok, items.count, dt,
                             items.isEmpty ? 0 : dt * 1000 / Double(items.count), bytes / 1024))
            }
            await timeIt("photos, cold cache", images)
            await timeIt("photos, warm cache", images)
            await timeIt("videos, cold cache", videos)
            await shutdown(); return
        }

        let template = try FolderTemplate(templateText)
        let options = PlanOptions(sources: sources.isEmpty ? PlanOptions.defaultSources : sources,
                                  destinationRoot: dest, template: template, includeTrashed: includeTrashed)
        print("Listing phone…")
        let started = Date()
        var plan = try await Planner.makePlan(transport: transport, options: options)
        print(String(format: "Listed in %.1fs: ", Date().timeIntervalSince(started)) +
              "\(plan.alreadyPresent.count) already synced, \(plan.toCopy.count) to copy " +
              "(\(humanBytes(plan.totalBytes))) into \(plan.targetFolders.count) folders, " +
              "\(plan.conflicts.count) conflicts, \(plan.excluded.count) excluded")
        if !monthCodes.isEmpty { plan = plan.restricted(to: Set(monthCodes)); print("  limited to months: " + monthCodes.map(\.label).joined(separator: ", ")) }
        if command == "months" {
            print(String(format: "%-18@ %7@ %10@ %8@  %@", "Month" as NSString, "New" as NSString, "Size" as NSString, "On Mac" as NSString, "Goes to"))
            for m in plan.months(template: template) {
                print(String(format: "%-18@ %7d %10@ %8d  %@%@", m.key.label as NSString, m.newCount, humanBytes(m.newBytes) as NSString,
                             m.alreadyOnMac, m.folder as NSString, m.conflicts > 0 ? "  (\(m.conflicts) conflicts)" : ""))
            }
            await shutdown(); return
        }
        if let onlyName {
            plan.toCopy = plan.toCopy.filter { $0.remote.name == onlyName }
            plan.alreadyPresent = plan.alreadyPresent.filter { $0.remote.name == onlyName }
        }
        if let limit { plan.toCopy = Array(plan.toCopy.prefix(limit)); print("  limited to the first \(limit) files") }
        let fallbacks = plan.toCopy.filter { $0.date.source != .filename }
        if !fallbacks.isEmpty { print("  \(fallbacks.count) files dated by EXIF/mtime instead of filename") }

        if command == "plan" {
            for c in plan.conflicts.prefix(10) { print("  conflict: \(c.file.target.path) (\(c.reason))") }
            await shutdown()
            return
        }

        var importOptions = ImportOptions()
        importOptions.verifyChecksum = checksum
        let importer = Importer(transport: transport, options: importOptions)
        let result = await importer.run(plan: plan, destinationRoot: dest) { event in
            if case .copied(_, let p) = event {
                print(String(format: "\r%d/%d (%5.1f%%)  %@/%@  %5.1f MB/s  ETA %@   ", p.filesDone, p.filesTotal,
                             100 * Double(p.filesDone) / Double(max(p.filesTotal, 1)),
                             humanBytes(p.bytesDone), humanBytes(p.bytesTotal),
                             p.bytesPerSecond / 1e6, eta(p.etaSeconds)), terminator: "")
                fflush(stdout)
            }
        }
        print("\nCopied \(result.copied.count) files (\(humanBytes(result.bytesCopied))) in \(eta(result.duration)), " +
              String(format: "%.1f MB/s", result.bytesPerSecond / 1e6))
        if result.cancelled { print("Cancelled. Re-run to resume.") }
        if let r = result.abortReason { print("Stopped early: \(r). Re-run to resume.") }
        for f in result.failed.prefix(10) { print("  failed: \(f.file.remote.name): \(f.reason)") }
        if !result.vanished.isEmpty { print("  \(result.vanished.count) files were deleted on the phone during the run") }
        let importOK = !result.cancelled && result.abortReason == nil && result.failed.isEmpty

        // Optional second copy on a backup drive.
        var backedUp = Set(result.copied)
        if let backupDir {
            var copier = BackupCopier(); copier.allowSameVolume = allowSameVolume
            let b = await copier.run(files: result.copied + (includeSynced ? plan.alreadyPresent : []), libraryRoot: dest, backupRoot: backupDir)
            if let why = b.abortReason { print("Backup NOT done: \(why)") }
            print("Backup: \(b.copied.count) copied, \(b.alreadyPresent.count) already there, \(b.failed.count) failed")
            backedUp = Set(b.verified)
        }

        // Optional: free phone space. Only files whose copies are re-verified by checksum are deleted.
        if deleteAfter && importOK {
            let candidates = (result.copied + (includeSynced ? plan.alreadyPresent : [])).compactMap { f -> DeletionCandidate? in
                var copies = [f.target]
                if let backupDir {
                    guard backedUp.contains(f) else { return nil }     // backup required when configured
                    copies.append(BackupCopier.backupTarget(for: f.target, libraryRoot: dest, backupRoot: backupDir))
                }
                return DeletionCandidate(file: f, copies: copies)
            }
            let bytes = candidates.reduce(Int64(0)) { $0 + $1.file.remote.size }
            print("\nREADY TO DELETE \(candidates.count) files (\(humanBytes(bytes))) FROM THE PHONE.")
            print("Each is verified by checksum against the Mac" + (backupDir != nil ? " and backup drive" : "") + " copy first.")
            print("This is permanent (no Samsung trash). Have you confirmed Google Photos backup is complete?")
            print("Type DELETE to continue: ", terminator: "")
            fflush(stdout)
            if readLine() == "DELETE" {
                let cleaner = PhoneCleaner(transport: transport)
                let d = await cleaner.deleteVerified(candidates, approval: DeletionApproval(fileCount: candidates.count, totalBytes: bytes))
                print("Deleted \(d.deleted.count) files, freed \(humanBytes(d.freedBytes)); skipped \(d.skipped.count)")
                for x in d.skipped.prefix(10) { print("  skipped \(x.file.remote.name): \(x.reason.rawValue)") }
                if let r = d.abortReason { print("Stopped: \(r)") }
            } else { print("Not confirmed. Nothing deleted.") }
        } else if deleteAfter { print("\nNot offering delete: the import did not finish cleanly.") }
        await shutdown()
        if !importOK { exit(1) }
    } catch {
        fail("error: \(error)")   // (a server we started is left running only on unexpected errors)
    }
}

await run()
