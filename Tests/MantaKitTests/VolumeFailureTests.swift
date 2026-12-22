import Darwin
import Foundation
import XCTest

@testable import InkRelay
@testable import MantaKit

/// DIAGNOSTICS FOR THE INTEL RUNNER. This branch is not for `main`.
///
/// With `INKRELAY_DIAG` set, each step on a scratch volume says how long it
/// took. A step that fails, or one that runs for a long time, also says what
/// the system had to say about the volume at that moment.
enum Diag {
    static let on = ProcessInfo.processInfo.environment["INKRELAY_DIAG"] != nil
    /// `sudo` and `sample` are used on a runner only. On a Mac with a person
    /// at it they could ask for a password or put up a dialog.
    static let runner = on && ProcessInfo.processInfo.environment["CI"] != nil
    private static let lock = NSLock()

    /// The daemons that deal with a volume. Two of them write tens of
    /// thousands of lines a minute while volumes come and go.
    static let daemons =
        "(process == \"kernel\") OR (process == \"diskarbitrationd\") OR (process == \"deleted\")"
        + " OR (process BEGINSWITH \"mds\") OR (process == \"fseventsd\") OR (process == \"hdiutil\")"
        + " OR (process BEGINSWITH \"diskimages\") OR (process == \"diskmanagementd\")"
        + " OR (process == \"revisiond\") OR (process == \"apfsd\") OR (process == \"fsck_apfs\")"
    static let trouble = [
        "dissent", "busy", "blocked", "refus", "fail", "error", "denied", "no space", "enospc", "timed out",
        "timeout", "low disk", "out of space", "apfs",
    ]

    private static func stamp() -> String {
        var now = timeval()
        gettimeofday(&now, nil)
        var seconds = now.tv_sec
        var parts = tm()
        gmtime_r(&seconds, &parts)
        return String(
            format: "%02d:%02d:%02d.%03d", Int(parts.tm_hour), Int(parts.tm_min), Int(parts.tm_sec),
            Int(now.tv_usec) / 1000)
    }

    static func since(_ began: Date) -> String { String(format: "%.3f s", Date().timeIntervalSince(began)) }

    /// To standard error, where XCTest writes, so the lines are in order.
    static func say(_ text: String) {
        guard on else { return }
        let time = stamp()
        let block = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "DIAG \(time) \($0)\n" }.joined()
        lock.lock()
        FileHandle.standardError.write(Data(block.utf8))
        lock.unlock()
    }

    static func timed<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
        guard on else { return try work() }
        let began = Date()
        do {
            let value = try work()
            say("\(name): done in \(since(began))")
            return value
        } catch {
            say("\(name): FAILED in \(since(began)): \(error)")
            throw error
        }
    }

    /// Run a tool with a time limit. Its lines, and how the run went.
    static func capture(
        _ title: String, _ tool: String, _ arguments: [String], sudo: Bool = false, limit: TimeInterval = 40
    ) -> (lines: [String], note: String) {
        let id = UUID().uuidString
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(id).out")
        let err = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(id).err")
        defer {
            try? FileManager.default.removeItem(at: out)
            try? FileManager.default.removeItem(at: err)
        }
        let began = Date()
        var result = "ok"
        do {
            if sudo && runner {
                try ScratchVolume.run(
                    "/usr/bin/sudo", ["-n", tool] + arguments, step: title, log: err, output: out,
                    limit: limit)
            } else {
                try ScratchVolume.run(tool, arguments, step: title, log: err, output: out, limit: limit)
            }
        } catch {
            result = String("\(error)".prefix(300))
        }
        let text = String(decoding: (try? Data(contentsOf: out)) ?? Data(), as: UTF8.self)
        let lines = text.split(separator: "\n").map(String.init)
        return (lines, "\(since(began)), \(result), \(lines.count) lines")
    }

    /// Say what a tool printed: its last lines when there are many, and
    /// only those with one of `holding` in them when given.
    static func show(
        _ title: String, _ tool: String, _ arguments: [String], sudo: Bool = false, last: Int = 80,
        holding: [String] = [], limit: TimeInterval = 40
    ) {
        guard on else { return }
        let (lines, note) = capture(title, tool, arguments, sudo: sudo, limit: limit)
        say("---- \(title): \(note)\n" + keep(lines, holding: holding, last: last))
    }

    private static func keep(_ lines: [String], holding: [String], last: Int) -> String {
        var kept = lines
        if !holding.isEmpty {
            kept = lines.filter { line in
                let lower = line.lowercased()
                return holding.contains { lower.contains($0.lowercased()) }
            }
        }
        return "(\(kept.count) lines, the last \(min(kept.count, last)) shown)\n"
            + kept.suffix(last).map { String($0.prefix(400)) }.joined(separator: "\n")
    }

    /// What the system says about the volume now.
    static func snapshot(_ why: String, mount: String?) {
        guard on else { return }
        say("==== snapshot: \(why)")
        show("mount", "/sbin/mount", [], last: 40)
        var folder: String?
        if let mount {
            show("df", "/bin/df", ["-k", mount])
            // Every open file, kept where its path is on the scratch volume.
            folder = URL(fileURLWithPath: mount).deletingLastPathComponent().lastPathComponent
            show(
                "open files on the volume", "/usr/sbin/lsof", ["-w", "-n", "-P"], sudo: true,
                holding: [folder ?? mount])
        }
        show("hdiutil info", "/usr/bin/hdiutil", ["info"], last: 60)
        let (log, note) = capture(
            "system log", "/usr/bin/log",
            ["show", "--last", "75s", "--info", "--style", "compact", "--predicate", daemons], sudo: true,
            limit: 90)
        // 2026-12-22 17:01:23.799 Df deleted[1234:5678] ...
        var writers: [String: Int] = [:]
        for line in log {
            let words = line.split(separator: " ", maxSplits: 4)
            guard words.count > 3 else { continue }
            writers[String(words[3].prefix { $0 != "[" }), default: 0] += 1
        }
        let most = writers.sorted { $0.value > $1.value }.prefix(12).map { "\($0.value) \($0.key)" }
        say("---- system log, last 75 s: \(note)\nlines by process: " + most.joined(separator: ", "))
        say(
            "---- system log, the kernel\n"
                + keep(log.filter { $0.contains(" kernel[") }, holding: trouble, last: 80))
        say(
            "---- system log, lines about trouble or about this volume\n"
                + keep(
                    log.filter { !$0.contains(" kernel[") }, holding: trouble + [folder ?? "InkRelay"],
                    last: 160))
        say("==== end of snapshot: \(why)")
    }

    /// Where each thread of this process is.
    static func stacks() {
        guard runner else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(
            "diag-\(UUID().uuidString).sample")
        defer { try? FileManager.default.removeItem(at: file) }
        show(
            "sample", "/usr/bin/sample", ["\(getpid())", "1", "-file", file.path], sudo: true, last: 5,
            limit: 45)
        let text = String(decoding: (try? Data(contentsOf: file)) ?? Data(), as: UTF8.self)
        let lines = text.split(separator: "\n").map { String($0.prefix(300)) }
        let from = lines.firstIndex { $0.hasPrefix("Call graph:") } ?? 0
        say(
            "---- call graph, first 170 lines of \(lines.count - from)\n"
                + lines[from...].prefix(170).joined(separator: "\n"))
    }

    /// Says so when a step is still running after `after` seconds, with the
    /// stacks and a snapshot, and again every ten seconds, three times at most.
    final class Watch: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private let finished = DispatchSemaphore(value: 0)
        private let watching: Bool

        init(_ name: String, mount: String?, after: Int = 6) {
            watching = Diag.on
            guard watching else { return }
            let done = self.done
            let finished = self.finished
            DispatchQueue.global().async {
                defer { finished.signal() }
                var waited = after
                for round in 1...3 {
                    if done.wait(timeout: .now() + .seconds(round == 1 ? after : 10)) == .success { return }
                    Diag.say("**** STALL: \(name) is still running after \(waited) s")
                    Diag.stacks()
                    if round != 2 { Diag.snapshot("\(name), \(waited) s", mount: mount) }
                    waited += 10
                }
                done.wait()
            }
        }

        /// Waits for a report that is being written, so the lines stay in order.
        func end() {
            guard watching else { return }
            done.signal()
            finished.wait()
        }
    }
}

/// What went wrong with a disk image, in the words of the tool that said so.
struct DiskImageFailure: LocalizedError, CustomStringConvertible {
    let step: String
    let report: String
    /// The tool gave no answer in the time it had, and was stopped.
    var stalled = false

    /// A device that is in use now is often free a moment later.
    var busy: Bool { report.range(of: "busy", options: .caseInsensitive) != nil }
    var description: String { "\(step): \(report)" }
    var errorDescription: String? { description }
}

/// A test failed, and its volume was gone by then. The report says so,
/// because the failure may be the disk image's and not the app's.
struct LostVolume: LocalizedError, CustomStringConvertible {
    let first: any Error
    /// The image was still attached, so only its volume had been unmounted.
    let attached: Bool
    var description: String {
        "The scratch volume was no longer mounted when the test failed, and its image was "
            + (attached ? "still" : "no longer") + " attached. The test failed with: \(first)"
    }
    var errorDescription: String? { description }
}

/// A small disk image mounted at a temporary folder. It does not appear in
/// Finder or on the desktop. A test that is stopped early leaves it mounted
/// until the Mac restarts.
final class ScratchVolume {
    let mount: URL
    private let folder: URL
    private let image: URL
    private let megabytes: Int

    /// On a Mac that cannot create or mount a disk image the test is skipped.
    /// In CI that is a failure, so these tests cannot quietly stop running.
    init(megabytes: Int = 24, format: String = "APFS") throws {
        let manager = FileManager.default
        self.megabytes = megabytes
        folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        mount = folder.appendingPathComponent("Volume")
        image = folder.appendingPathComponent("Volume.dmg")
        try manager.createDirectory(at: mount, withIntermediateDirectories: true)
        do {
            try Self.retrying {
                // An attempt that failed can leave part of an image.
                if manager.fileExists(atPath: image.path) { try manager.removeItem(at: image) }
                try hdiutil([
                    "create", "-size", "\(megabytes)m", "-fs", format, "-volname", "InkRelay", image.path,
                ])
            }
            try attach(readOnly: false)
        } catch {
            // The image can be attached even though the step failed.
            eject()
            guard ProcessInfo.processInfo.environment["CI"] == nil else { throw error }
            throw XCTSkip("This Mac could not mount a scratch disk image. \(error.localizedDescription)")
        }
    }

    /// Run `step` again after a pause while it fails because a device is in
    /// use, `attempts` times at most. Any other failure ends it at once.
    static func retrying(attempts: Int = 4, pause: useconds_t = 1_000_000, _ step: () throws -> Void) throws {
        for attempt in 1...max(attempts, 1) {
            do {
                return try step()
            } catch let failure as DiskImageFailure where failure.busy && attempt < attempts {
                usleep(pause)
            }
        }
    }

    /// Run a tool and wait for it, but not for ever: one that gives no answer
    /// within `limit` seconds is stopped and reported. The tool's own report
    /// goes to a file, and so does what it prints when `output` is given. A
    /// pipe would wait for every helper that `hdiutil` leaves running to
    /// close it. Those helpers are not stopped with it.
    static func run(
        _ tool: String, _ arguments: [String], step: String, log: URL, output: URL? = nil,
        limit: TimeInterval = 60
    ) throws {
        var printed = FileHandle.nullDevice
        if let output {
            FileManager.default.createFile(atPath: output.path, contents: nil)
            printed = try FileHandle(forWritingTo: output)
        }
        defer { if output != nil { try? printed.close() } }
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let report = try FileHandle(forWritingTo: log)
        defer { try? report.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = printed
        process.standardError = report
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        guard ended.wait(timeout: .now() + limit) == .success else {
            // Only the process started here is stopped, and that wait ends too.
            process.terminate()
            if ended.wait(timeout: .now() + 2) != .success {
                kill(process.processIdentifier, SIGKILL)
                _ = ended.wait(timeout: .now() + 5)
            }
            throw DiskImageFailure(step: step, report: "no answer in \(Int(limit)) seconds", stalled: true)
        }
        guard process.terminationStatus == 0 else {
            let detail = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            throw DiskImageFailure(step: step, report: detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func hdiutil(_ arguments: [String]) throws {
        try Diag.timed("hdiutil " + arguments.prefix(2).joined(separator: " ")) {
            try Self.run(
                "/usr/bin/hdiutil", arguments, step: "hdiutil " + (arguments.first ?? ""),
                log: folder.appendingPathComponent("hdiutil.log"))
        }
    }

    /// Whether the volume is at its mount point, which is then on another
    /// device than the folder around it. Nil when that cannot be told.
    var mounted: Bool? {
        var inside = stat()
        var outside = stat()
        guard stat(mount.path, &inside) == 0, stat(folder.path, &outside) == 0 else { return nil }
        return inside.st_dev != outside.st_dev
    }

    /// The device the image is attached as. Nil when it is not attached, or
    /// when that cannot be told. The image is looked up by its own path each
    /// time, because a device name that was noted earlier may by now belong to
    /// another image.
    func attachedDevice() -> String? {
        let list = folder.appendingPathComponent("hdiutil.plist")
        do {
            try Diag.timed("hdiutil info -plist") {
                try Self.run(
                    "/usr/bin/hdiutil", ["info", "-plist"], step: "hdiutil info",
                    log: folder.appendingPathComponent("hdiutil.log"), output: list)
            }
        } catch {
            return nil
        }
        guard let data = try? Data(contentsOf: list),
            let all = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let images = all["images"] as? [[String: Any]]
        else { return nil }
        let own = Self.resolved(image.path)
        for entry in images {
            guard let listed = entry["image-path"] as? String, Self.resolved(listed) == own else { continue }
            let parts = entry["system-entities"] as? [[String: Any]] ?? []
            // The shortest name is the whole image, and the first of those.
            return parts.compactMap { $0["dev-entry"] as? String }.min { $0.count < $1.count }
        }
        return nil
    }

    /// `hdiutil` lists an image under `/private/var`, and the temporary folder
    /// is given as `/var`.
    private static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { Darwin.free(real) }
        return String(cString: real)
    }

    private func attach(readOnly: Bool) throws {
        try Self.retrying {
            try hdiutil(
                ["attach"] + (readOnly ? ["-readonly"] : [])
                    + ["-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
        }
        guard mounted == true else {
            throw DiskImageFailure(step: "hdiutil attach", report: "the volume is not at its mount point")
        }
    }

    /// A volume can be busy for a moment after its last file is closed. One
    /// that is gone from its mount point can have left its image attached,
    /// which is then detached by its device. One that is gone altogether
    /// needs nothing, and `hdiutil` would call that an error. Every attempt's
    /// report is kept, because the first one names the cause.
    func detach() throws {
        var reports: [String] = []
        for _ in 0..<5 {
            guard let target = mounted == false ? attachedDevice() : mount.path else { return }
            do {
                try hdiutil(["detach", target, "-force"])
                return
            } catch let failure as DiskImageFailure {
                reports.append(failure.report)
                if reports.count == 1 {
                    Diag.snapshot("detach of \(target) refused: \(failure.report)", mount: mount.path)
                }
                if failure.stalled { break }
            }
            usleep(200_000)
        }
        if mounted == false, attachedDevice() == nil { return }
        throw DiskImageFailure(step: "hdiutil detach", report: reports.joined(separator: " | "))
    }

    /// Mount the same image again, read-only or writable.
    func remount(readOnly: Bool) throws {
        try detach()
        try attach(readOnly: readOnly)
    }

    /// The free space the volume reports. It is not what the volume accepts.
    var free: Int {
        var info = statfs()
        guard statfs(mount.path, &info) == 0 else { return -1 }
        return Int(info.f_bavail) * Int(info.f_bsize)
    }

    /// Write one file until the volume refuses another 4 KB, with room left
    /// for about `spare` bytes. The refusal is the measure, because a volume
    /// reports more free space than it accepts.
    ///
    /// Without the volume, its mount point is a folder on the startup disk,
    /// and this would fill that disk. So the file must be on another device
    /// than the folder around the mount point, and the file and the spare
    /// room together never come to the size of the image.
    @discardableResult
    func fill(leaving spare: Int = 0) throws -> URL {
        let filler = mount.appendingPathComponent("Filler")
        let began = Date()
        Diag.say("fill: leaving \(spare), \(space)")
        let descriptor = open(filler.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            let reason = errno
            Diag.say("fill: open REFUSED, errno \(reason) \(String(cString: strerror(reason))), \(space)")
            Diag.snapshot("fill: open refused", mount: mount.path)
            throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
        }
        defer { close(descriptor) }
        var placed = stat()
        var outside = stat()
        guard fstat(descriptor, &placed) == 0, stat(folder.path, &outside) == 0,
            placed.st_dev != outside.st_dev
        else {
            unlink(filler.path)
            throw DiskImageFailure(step: "fill", report: "the volume is not mounted, so nothing was written")
        }
        let reserve = mount.appendingPathComponent("Reserve")
        if spare > 0 {
            try Diag.timed("fill: reserve of \(spare)") {
                try Data(repeating: 0xA5, count: spare).write(to: reserve)
            }
        }
        do {
            try Diag.timed("fill: pour") {
                try Self.pour(into: descriptor, atMost: (megabytes << 20) - spare)
            }
        } catch let failure as DiskImageFailure {
            unlink(filler.path)
            throw failure
        }
        Diag.say("fill: poured, \(space)")
        let syncing = Date()
        let synced = fsync(descriptor) == 0 ? 0 : errno
        Diag.say("fill: fsync errno \(synced) in \(Diag.since(syncing)), \(space)")
        guard synced == 0 else {
            if Diag.on { lookInto(refused: synced, descriptor: descriptor) }
            throw POSIXError(POSIXErrorCode(rawValue: synced) ?? .EIO)
        }
        if spare > 0 {
            try Diag.timed("fill: remove reserve") { try FileManager.default.removeItem(at: reserve) }
        }
        Diag.say("fill: done in \(Diag.since(began)), \(space)")
        return filler
    }

    /// What the volume says it has, in bytes.
    var space: String {
        var info = statfs()
        guard statfs(mount.path, &info) == 0 else { return "statfs errno \(errno)" }
        let block = Int(info.f_bsize)
        return "available \(Int(info.f_bavail) * block), free \(Int(info.f_bfree) * block), "
            + "size \(Int(info.f_blocks) * block)"
    }

    /// The volume refused to write out the filler. Does it do so a moment
    /// later, or once the file is a little smaller?
    private func lookInto(refused reason: Int32, descriptor: Int32) {
        Diag.say("fill: fsync REFUSED, errno \(reason) \(String(cString: strerror(reason)))")
        Diag.snapshot("fill: fsync refused", mount: mount.path)
        for attempt in 1...6 {
            sleep(1)
            let again = fsync(descriptor) == 0 ? 0 : errno
            Diag.say("fill: fsync again after \(attempt) s: errno \(again), \(space)")
            if again == 0 { return }
        }
        let full = fcntl(descriptor, F_FULLFSYNC) == 0 ? 0 : errno
        Diag.say("fill: F_FULLFSYNC errno \(full)")
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return }
        for step in 1...4 {
            let cut = ftruncate(descriptor, info.st_size - off_t(step * 262_144)) == 0 ? 0 : errno
            let again = fsync(descriptor) == 0 ? 0 : errno
            Diag.say("fill: \(step * 256) KB shorter: ftruncate errno \(cut), fsync errno \(again), \(space)")
            if again == 0 { return }
        }
    }

    /// Write to the file until its volume refuses another 4 KB. A volume
    /// holds less than its image, so one that has taken `limit` bytes without
    /// refusing is not that volume, and the writing stops there.
    static func pour(into descriptor: Int32, atMost limit: Int) throws {
        var room = limit
        for size in [1 << 20, 1 << 16, 1 << 12] {
            let chunk = [UInt8](repeating: 0xA5, count: size)
            while true {
                guard room > 0 else {
                    throw DiskImageFailure(
                        step: "fill", report: "\(limit) bytes were written and the volume did not refuse")
                }
                let count = min(size, room)
                let written = write(descriptor, chunk, count)
                let reason = written < 0 ? errno : 0
                if written > 0 { room -= written }
                if written == count { continue }
                if written < 0 && reason == EINTR { continue }
                Diag.say(
                    "pour: \(size)-byte chunks ended at \(limit - room) bytes: wrote \(written), errno \(reason)"
                )
                // A short write is also the volume running out.
                guard written >= 0 || reason == ENOSPC else {
                    throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
                }
                break
            }
        }
    }

    /// Remove the filler and wait until the volume reports the space again.
    func makeRoom(removing filler: URL, for bytes: Int) throws {
        try FileManager.default.removeItem(at: filler)
        for _ in 0..<100 where free < bytes { usleep(20_000) }
    }

    /// Leave the folder in place if the volume would not unmount. Removing it
    /// would reach into the volume and delete the image under it.
    func eject() {
        do {
            try detach()
            try FileManager.default.removeItem(at: folder)
        } catch {
            print("Scratch volume left at \(folder.path): \(error.localizedDescription)")
            guard Diag.on else { return }
            Diag.say("eject: gave up: \(error)")
            Diag.snapshot("eject gave up", mount: mount.path)
            var waited = 0
            for pause in [5, 10, 20, 30] {
                sleep(UInt32(pause))
                waited += pause
                do {
                    try detach()
                    Diag.say("eject: detached \(waited) s after giving up")
                    try? FileManager.default.removeItem(at: folder)
                    return
                } catch {
                    Diag.say("eject: still refused \(waited) s after giving up: \(error)")
                }
            }
        }
    }
}

/// SaveFailureTests injects a failure at a chosen step. Here a real volume
/// refuses the write: one that is full, one that is mounted read-only, and
/// one in a format that cannot give a new file its name. After each refusal
/// the notebook must hold its earlier bytes, with no partial file beside it
/// and no backup left over.
final class VolumeFailureTests: XCTestCase {
    private let manager = FileManager.default

    /// An empty list also stands for a folder that was never created.
    private func names(_ folder: URL) -> [String] {
        ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// ExFAT and FAT volumes keep a file's extended attributes in a companion
    /// named after it, with a dot and an underscore in front. A companion
    /// whose file is gone still counts as a leftover.
    private func visible(_ folder: URL) -> [String] {
        let all = names(folder)
        return all.filter { !($0.hasPrefix("._") && all.contains(String($0.dropFirst(2)))) }
    }

    private func code(_ error: Error) -> POSIXErrorCode? {
        if let error = error as? POSIXError { return error.code }
        let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
        if let underlying, underlying.domain == NSPOSIXErrorDomain {
            return POSIXErrorCode(rawValue: Int32(underlying.code))
        }
        switch (error as? CocoaError)?.code {
        case .fileWriteOutOfSpace: return .ENOSPC
        case .fileWriteVolumeReadOnly: return .EROFS
        default: return nil
        }
    }

    /// A scratch volume, a folder on the startup volume and a notebook of
    /// about 0.85 MB.
    private func withVolume(
        megabytes: Int = 24, format: String = "APFS", function: String = #function,
        _ test: (_ volume: ScratchVolume, _ local: URL, _ base: Notebook) throws -> Void
    ) throws {
        Diag.say("==== \(function): \(megabytes) MB \(format)")
        let creating = Diag.Watch("\(function): create and attach", mount: nil, after: 12)
        let volume: ScratchVolume
        do {
            volume = try Diag.timed("create and attach") {
                try ScratchVolume(megabytes: megabytes, format: format)
            }
            creating.end()
        } catch {
            creating.end()
            throw error
        }
        Diag.say("volume at \(volume.mount.path), \(volume.space)")
        let local = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try manager.createDirectory(at: local, withIntermediateDirectories: true)
            defer { try? manager.removeItem(at: local) }
            let running = Diag.Watch("\(function): test body", mount: volume.mount.path)
            defer { running.end() }
            try Diag.timed("test body") { try test(volume, local, try Notebook(Fixture.dense(pages: 2))) }
        } catch {
            // XCTest reports the error that was thrown last, even one that was
            // caught. So the volume is ejected first and the test's own error
            // is thrown after that.
            Diag.say(
                "test body threw \(error); mounted \(String(describing: volume.mounted)), \(volume.space)")
            let lost = volume.mounted == false && !(error is XCTSkip)
            let attached = lost && volume.attachedDevice() != nil
            let ejecting = Diag.Watch("\(function): eject after a failure", mount: volume.mount.path)
            Diag.timed("eject") { volume.eject() }
            ejecting.end()
            throw lost ? LostVolume(first: error, attached: attached) : error
        }
        Diag.say("before eject: \(volume.space)")
        let ejecting = Diag.Watch("\(function): eject", mount: volume.mount.path)
        Diag.timed("eject") { volume.eject() }
        ejecting.end()
    }

    private func store(_ note: Notebook, in folder: URL) throws -> URL {
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Meeting.note")
        try Storage.writeNew(note, to: file)
        return file
    }

    private func folder(_ name: String, in parent: URL) throws -> URL {
        let url = parent.appendingPathComponent(name)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testAFullVolumeLeavesTheNotebookAndNothingElse() throws {
        try withVolume { volume, _, base in
            // The notebook and its backups share the volume, as on a full startup disk.
            let notes = volume.mount.appendingPathComponent("Notes")
            let backups = try folder("Backups", in: volume.mount)
            let file = try store(base, in: notes)
            let edited = try base.addingPage()
            let filler = try volume.fill()
            // Autosave retries after each edit, so one failure is never the last.
            for _ in 0..<3 {
                XCTAssertThrowsError(try Storage.save(edited, base: base, to: file, backupFolder: backups)) {
                    XCTAssertEqual(code($0), .ENOSPC, "\($0)")
                }
            }
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])

            // With room again, the same save goes through.
            try volume.makeRoom(removing: filler, for: 3 * base.bytes.count)
            let backup = try Storage.save(edited, base: base, to: file, backupFolder: backups)
            XCTAssertEqual(try Data(contentsOf: backup), base.bytes)
            XCTAssertEqual(try Storage.read(file).bytes, edited.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [backup.lastPathComponent])
        }
    }

    func testRoomForTheBackupButNotTheReplacementLeavesNoBackup() throws {
        try withVolume { volume, _, base in
            let notes = volume.mount.appendingPathComponent("Notes")
            let backups = try folder("Backups", in: volume.mount)
            let file = try store(base, in: notes)
            try volume.fill(leaving: base.bytes.count * 3 / 2)
            var copied = false
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                    write: { handle, bytes in
                        // The backup is in place before the replacement is written.
                        copied = self.names(backups).contains { !$0.hasPrefix(".") }
                        try handle.write(contentsOf: bytes)
                    })
            ) { XCTAssertEqual(code($0), .ENOSPC, "\($0)") }
            XCTAssertTrue(copied)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
        }
    }

    func testAFullNotebookVolumeRemovesTheBackupTakenOnAnotherVolume() throws {
        try withVolume { volume, local, base in
            let notes = volume.mount.appendingPathComponent("Notes")
            let backups = local.appendingPathComponent("Backups")
            let file = try store(base, in: notes)
            try volume.fill()
            var copied = false
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                    write: { handle, bytes in
                        copied = self.names(backups).contains { !$0.hasPrefix(".") }
                        try handle.write(contentsOf: bytes)
                    })
            ) { XCTAssertEqual(code($0), .ENOSPC, "\($0)") }
            XCTAssertTrue(copied)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
        }
    }

    func testAFullBackupVolumeStopsTheSaveBeforeTheNotebookIsTouched() throws {
        try withVolume { volume, local, base in
            let notes = local.appendingPathComponent("Notes")
            // The folder is there already, so the copy itself is what fails.
            let backups = try folder("Backups", in: volume.mount)
            let file = try store(base, in: notes)
            var before = stat()
            XCTAssertEqual(lstat(file.path, &before), 0)
            try volume.fill()
            var staged = false
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                    write: { handle, bytes in
                        staged = true
                        try handle.write(contentsOf: bytes)
                    })
            ) { XCTAssertEqual(code($0), .ENOSPC, "\($0)") }
            XCTAssertFalse(staged)
            var after = stat()
            XCTAssertEqual(lstat(file.path, &after), 0)
            XCTAssertEqual(after.st_ino, before.st_ino)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
        }
    }

    func testAReadOnlyVolumeRefusesTheSaveAndKeepsNoCopy() throws {
        try withVolume { volume, local, base in
            let notes = volume.mount.appendingPathComponent("Notes")
            let backups = local.appendingPathComponent("Backups")
            let file = try store(base, in: notes)
            try volume.remount(readOnly: true)
            let edited = try base.addingPage()
            for _ in 0..<3 {
                var copied = false
                XCTAssertThrowsError(
                    try Storage.save(
                        edited, base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                        write: { try $0.write(contentsOf: $1) },
                        handOff: { descriptor in
                            // The backup is written on the startup disk before the volume refuses.
                            copied = true
                            try Storage.handOff(descriptor)
                        })
                ) { XCTAssertEqual(code($0), .EROFS, "\($0)") }
                XCTAssertTrue(copied)
            }
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])

            // A copy on a writable volume is the way out.
            let copy = local.appendingPathComponent("Copy.note")
            try Storage.export(edited, to: copy)
            XCTAssertEqual(try Storage.read(copy).pageCount, edited.pageCount)
        }
    }

    func testAReadOnlyBackupVolumeStopsTheSaveBeforeTheNotebookIsTouched() throws {
        try withVolume { volume, local, base in
            let file = try store(base, in: local.appendingPathComponent("Notes"))
            // The folder is there already, so the copy itself is what fails.
            let backups = try folder("Backups", in: volume.mount)
            try volume.remount(readOnly: true)
            var staged = false
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                    write: { handle, bytes in
                        staged = true
                        try handle.write(contentsOf: bytes)
                    })
            ) { XCTAssertEqual(code($0), .EROFS, "\($0)") }
            XCTAssertFalse(staged)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(file.deletingLastPathComponent()), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
        }
    }

    func testANotebookOnAnExFATVolumeIsSavedWithItsBackupOnTheStartupDisk() throws {
        try withVolume(megabytes: 40, format: "ExFAT") { volume, local, base in
            let notes = try folder("Notes", in: volume.mount)
            let file = notes.appendingPathComponent("Meeting.note")
            // Placed the way a copy in Finder or a sync client would place it.
            try base.bytes.write(to: file)
            let backups = local.appendingPathComponent("Backups")
            var edited = try base.addingPage()
            var backup = try Storage.save(edited, base: base, to: file, backupFolder: backups)
            XCTAssertEqual(try Data(contentsOf: backup), base.bytes)
            XCTAssertEqual(try Storage.read(file).bytes, edited.bytes)
            let previous = edited
            edited = try edited.addingPage()
            backup = try Storage.save(edited, base: previous, to: file, backupFolder: backups)
            XCTAssertEqual(try Data(contentsOf: backup), previous.bytes)
            XCTAssertEqual(try Storage.read(file).bytes, edited.bytes)
            XCTAssertEqual(names(notes).filter { !$0.hasPrefix("._") }, ["Meeting.note"])
            XCTAssertEqual(names(backups).count, 2)
        }
    }

    /// A new notebook takes its name through a rename that refuses a name
    /// already in use. An ExFAT volume cannot do that. There the name is
    /// reserved with an empty file and the finished notebook is moved onto it.
    func testANewNotebookOnAnExFATVolumeTakesAFreeNameAndRefusesOneInUse() throws {
        try newNotebook(onVolumeFormatted: "ExFAT", answers: [ENOTSUP])
    }

    /// A FAT32 volume has no such rename on macOS 27 and has one on macOS 15
    /// and 26. Either way a free name is taken and a name in use is refused.
    func testANewNotebookOnAFAT32VolumeTakesAFreeNameAndRefusesOneInUse() throws {
        try newNotebook(onVolumeFormatted: "MS-DOS FAT32", answers: [0, ENOTSUP])
    }

    /// `answers` lists what the volume itself may say to a rename that must
    /// not replace a file, whatever the names: zero, or the reason it cannot.
    private func newNotebook(onVolumeFormatted format: String, answers: Set<Int32>) throws {
        try withVolume(megabytes: 40, format: format) { volume, local, base in
            let notes = try folder("Notes", in: volume.mount)

            let probe = notes.appendingPathComponent("Probe")
            try Data("probe".utf8).write(to: probe)
            let renamed = notes.appendingPathComponent("Renamed")
            let answer = renamex_np(probe.path, renamed.path, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            XCTAssertTrue(answers.contains(answer), String(cString: strerror(answer)))
            print("VOLUME \(format), a rename that must not replace:", answer == 0 ? "done" : "not supported")
            try manager.removeItem(at: answer == 0 ? renamed : probe)

            let copy = notes.appendingPathComponent("Copy.note")
            try Storage.export(base, to: copy)
            let exported = try Storage.read(copy)
            XCTAssertNotEqual(exported.fileID, base.fileID)
            XCTAssertEqual(exported.pageCount, base.pageCount)
            XCTAssertEqual(visible(notes), ["Copy.note"])

            // A name in use is refused, and the file under it stays as it was.
            XCTAssertThrowsError(try Storage.export(base.addingPage(), to: copy)) {
                XCTAssertEqual(code($0), .EEXIST, "\($0)")
            }
            XCTAssertEqual(try Data(contentsOf: copy), exported.bytes)
            XCTAssertEqual(visible(notes), ["Copy.note"])

            // With its backups on that volume, a save keeps its copy there.
            let file = try store(base, in: local.appendingPathComponent("Notes"))
            let backups = try folder("Backups", in: volume.mount)
            let edited = try base.addingPage()
            let backup = try Storage.save(edited, base: base, to: file, backupFolder: backups)
            XCTAssertEqual(try Data(contentsOf: backup), base.bytes)
            XCTAssertEqual(try Storage.read(file).bytes, edited.bytes)
            XCTAssertEqual(visible(backups), [backup.lastPathComponent])
        }
    }

    /// The app's own save, with its settings kept in memory. `support` holds
    /// the startup file, with the recovery drafts beside it.
    @MainActor
    private func workspace(backups: URL, support: URL) throws -> Workspace {
        try manager.createDirectory(at: support, withIntermediateDirectories: true)
        return Workspace(
            defaults: ScratchDefaults(), backups: backups,
            startupFile: support.appendingPathComponent("Startup.json"))
    }

    @MainActor
    func testTypingSurvivesAFullDiskAndIsSavedOnceThereIsRoom() async throws {
        try withVolume { volume, _, base in
            // Notebook, backups and recovery drafts all on the full volume.
            let notes = volume.mount.appendingPathComponent("Notes")
            let backups = volume.mount.appendingPathComponent("Backups")
            let support = volume.mount.appendingPathComponent("Support")
            let file = try store(base, in: notes)
            let w = try workspace(backups: backups, support: support)
            defer { w.autosave.cancel() }
            w.open(file, addToRecents: false)
            let session = try XCTUnwrap(w.writing)
            let filler = try volume.fill()
            session.view.insertText("Keep this line", replacementRange: session.view.selectedRange())

            // Autosave retries after each edit.
            for _ in 0..<3 {
                w.autosaveNow()
                XCTAssertNotNil(w.autosaveError)
                XCTAssertNil(w.message, "An autosave must not put up a dialog.")
                XCTAssertFalse(w.safeToClose)
            }
            XCTAssertEqual(w.draft, "Keep this line")
            XCTAssertTrue(w.writing === session)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
            print("VOLUME full, status:", w.saveStatus, "| autosave:", w.autosaveError ?? "")
            // Each failed recovery checkpoint cleans up after itself.
            XCTAssertEqual(names(support.appendingPathComponent("Recovery")), [])

            // A manual save says why it failed and changes nothing.
            w.save()
            print("VOLUME full, manual save:", w.message ?? "")
            XCTAssertNotNil(w.message)
            XCTAssertFalse(w.safeToClose)
            XCTAssertEqual(w.draft, "Keep this line")
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
            w.message = nil

            try volume.makeRoom(removing: filler, for: 3 * base.bytes.count)
            w.autosaveNow()
            XCTAssertNil(w.autosaveError)
            XCTAssertNil(w.message)
            XCTAssertTrue(w.safeToClose)
            XCTAssertTrue(w.status.hasPrefix("Autosaved"))
            XCTAssertEqual(try Storage.read(file).page(w.number).boxes.last?.text, "Keep this line")
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups).count, 1)
        }
    }

    @MainActor
    func testAFullNotebookVolumeLeavesARecoveryDraftOnTheStartupDisk() async throws {
        try withVolume { volume, local, base in
            let file = try store(base, in: volume.mount.appendingPathComponent("Notes"))
            let backups = local.appendingPathComponent("Backups")
            let support = local.appendingPathComponent("Support")
            let w = try workspace(backups: backups, support: support)
            defer { w.autosave.cancel() }
            w.open(file, addToRecents: false)
            let session = try XCTUnwrap(w.writing)
            try volume.fill()
            session.view.insertText("Keep this line", replacementRange: session.view.selectedRange())
            w.autosaveNow()
            XCTAssertNotNil(w.autosaveError)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(backups), [])

            // A second workspace on the same folders, as the next launch would be.
            let next = try workspace(backups: backups, support: support)
            let draft = try XCTUnwrap(next.recovery?.pending().first)
            try next.restoreCopy(draft, pageIndex: 0)
            XCTAssertEqual(next.draft, "Keep this line")
        }
    }

    @MainActor
    func testAFullRecoveryVolumeDoesNotStopTheSave() async throws {
        try withVolume { volume, local, base in
            let file = try store(base, in: local.appendingPathComponent("Notes"))
            let support = volume.mount.appendingPathComponent("Support")
            let w = try workspace(backups: local.appendingPathComponent("Backups"), support: support)
            defer { w.autosave.cancel() }
            w.open(file, addToRecents: false)
            let session = try XCTUnwrap(w.writing)
            try volume.fill()
            session.view.insertText("Keep this line", replacementRange: session.view.selectedRange())
            for _ in 0..<3 { w.checkpointDraft() }
            print("VOLUME full recovery, status:", w.saveStatus)
            XCTAssertEqual(names(support.appendingPathComponent("Recovery")), [])
            XCTAssertTrue(w.saveStatus.hasPrefix("Local recovery unavailable"))

            w.autosaveNow()
            XCTAssertNil(w.autosaveError)
            XCTAssertTrue(w.safeToClose)
            XCTAssertTrue(w.saveStatus.hasPrefix("Autosaved"))
            XCTAssertEqual(try Storage.read(file).page(w.number).boxes.last?.text, "Keep this line")
        }
    }

    @MainActor
    func testAReadOnlyNotebookKeepsTheTypingAndCanBeExported() async throws {
        try withVolume { volume, local, base in
            let notes = volume.mount.appendingPathComponent("Notes")
            let file = try store(base, in: notes)
            try volume.remount(readOnly: true)
            let backups = local.appendingPathComponent("Backups")
            let w = try workspace(backups: backups, support: local.appendingPathComponent("Support"))
            defer { w.autosave.cancel() }
            w.open(file, addToRecents: false)
            XCTAssertNil(w.message)
            let session = try XCTUnwrap(w.writing)
            session.view.insertText("Keep this line", replacementRange: session.view.selectedRange())

            w.autosaveNow()
            print("VOLUME read-only, status:", w.saveStatus)
            XCTAssertNotNil(w.autosaveError)
            XCTAssertNil(w.message, "An autosave must not put up a dialog.")
            w.save()
            print("VOLUME read-only, manual save:", w.message ?? "")
            XCTAssertNotNil(w.message)
            XCTAssertFalse(w.safeToClose)
            XCTAssertEqual(w.draft, "Keep this line")
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])

            // Export Copy puts the typing in a separate notebook on a writable volume.
            XCTAssertTrue(w.finishWriting())
            let copy = local.appendingPathComponent("Copy.note")
            try w.writeExport(to: copy, addToRecents: false)
            let exported = try Storage.read(copy)
            XCTAssertEqual(try exported.page(w.number).boxes.last?.text, "Keep this line")
            XCTAssertNotEqual(exported.fileID, base.fileID)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
        }
    }

    @MainActor
    func testANewMeetingIsSavedAndAutosavedOnAnExFATVolume() async throws {
        try newMeeting(onVolumeFormatted: "ExFAT")
    }

    @MainActor
    func testANewMeetingIsSavedAndAutosavedOnAFAT32Volume() async throws {
        try newMeeting(onVolumeFormatted: "MS-DOS FAT32")
    }

    @MainActor
    private func newMeeting(onVolumeFormatted format: String) throws {
        try withVolume(megabytes: 40, format: format) { volume, local, _ in
            let notes = try folder("Notes", in: volume.mount)
            let backups = local.appendingPathComponent("Backups")
            let w = try workspace(backups: backups, support: local.appendingPathComponent("Support"))
            defer { w.autosave.cancel() }
            w.newMeeting()
            let session = try XCTUnwrap(w.writing)
            session.view.insertText("Keep this line", replacementRange: session.view.selectedRange())
            XCTAssertTrue(w.finishWriting())

            // The first save of a meeting names a new file.
            let saved = notes.appendingPathComponent("Meeting.note")
            try w.writeExport(to: saved, addToRecents: false)
            XCTAssertEqual(w.source, saved)
            XCTAssertFalse(w.meeting)
            XCTAssertTrue(w.safeToClose)
            XCTAssertEqual(visible(notes), ["Meeting.note"])
            XCTAssertEqual(try Storage.read(saved).page(0).boxes.last?.text, "Keep this line")

            // From then on autosave replaces that file and keeps a backup.
            w.addPage()
            XCTAssertFalse(w.safeToClose)
            w.autosaveNow()
            XCTAssertNil(w.autosaveError)
            XCTAssertNil(w.message)
            XCTAssertTrue(w.safeToClose)
            XCTAssertEqual(try Storage.read(saved).pageCount, 2)
            XCTAssertEqual(visible(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups).count, 1)
        }
    }

    // The scratch volume itself.

    func testOnlyADeviceInUseIsTriedAgain() throws {
        let busy = DiskImageFailure(step: "hdiutil create", report: "hdiutil: create failed - Resource busy")
        let denied = DiskImageFailure(
            step: "hdiutil create", report: "hdiutil: create failed - Permission denied")
        var calls = 0
        try ScratchVolume.retrying(pause: 0) {
            calls += 1
            if calls < 3 { throw busy }
        }
        XCTAssertEqual(calls, 3)

        calls = 0
        XCTAssertThrowsError(
            try ScratchVolume.retrying(attempts: 4, pause: 0) {
                calls += 1
                throw busy
            }
        ) { XCTAssertEqual(($0 as? DiskImageFailure)?.busy, true) }
        XCTAssertEqual(calls, 4)

        calls = 0
        XCTAssertThrowsError(
            try ScratchVolume.retrying(pause: 0) {
                calls += 1
                throw denied
            }
        ) { XCTAssertEqual(($0 as? DiskImageFailure)?.busy, false) }
        XCTAssertEqual(calls, 1)

        calls = 0
        XCTAssertThrowsError(
            try ScratchVolume.retrying(pause: 0) {
                calls += 1
                throw POSIXError(.EBUSY)
            })
        XCTAssertEqual(calls, 1)

        for attempts in [0, 1] {
            calls = 0
            XCTAssertThrowsError(
                try ScratchVolume.retrying(attempts: attempts, pause: 0) {
                    calls += 1
                    throw busy
                })
            XCTAssertEqual(calls, 1)
        }
    }

    func testAToolThatGivesNoAnswerIsStoppedAndReported() throws {
        let folder = try folder(UUID().uuidString, in: manager.temporaryDirectory)
        defer { try? manager.removeItem(at: folder) }
        let log = folder.appendingPathComponent("log")
        let number = folder.appendingPathComponent("number")

        // This one does not stop when asked to, so it takes the second signal.
        let started = Date()
        XCTAssertThrowsError(
            try ScratchVolume.run(
                "/bin/sh", ["-c", "trap '' TERM; echo $$ > \"$0\"; exec /bin/sleep 60", number.path],
                step: "sleep", log: log, limit: 3)
        ) {
            let failure = $0 as? DiskImageFailure
            XCTAssertEqual(failure?.stalled, true)
            XCTAssertEqual(failure?.description, "sleep: no answer in 3 seconds")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 30)
        let text = try String(contentsOf: number, encoding: .utf8)
        let process = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        var gone = false
        for _ in 0..<40 where !gone {
            gone = kill(process, 0) == -1 && errno == ESRCH
            if !gone { usleep(50_000) }
        }
        XCTAssertTrue(gone)

        // This one stops when asked to.
        XCTAssertThrowsError(
            try ScratchVolume.run("/bin/sleep", ["60"], step: "sleep", log: log, limit: 1)
        ) { XCTAssertEqual(($0 as? DiskImageFailure)?.stalled, true) }

        let printed = folder.appendingPathComponent("printed")
        try ScratchVolume.run("/bin/sh", ["-c", "echo answer"], step: "echo", log: log, output: printed)
        XCTAssertEqual(try String(contentsOf: printed, encoding: .utf8), "answer\n")
        XCTAssertThrowsError(
            try ScratchVolume.run(
                "/bin/sh", ["-c", "echo 'hdiutil: create failed - Resource busy' >&2; exit 1"],
                step: "hdiutil create",
                log: log)
        ) {
            let failure = $0 as? DiskImageFailure
            XCTAssertEqual(failure?.stalled, false)
            XCTAssertEqual(failure?.busy, true)
            XCTAssertEqual(failure?.description, "hdiutil create: hdiutil: create failed - Resource busy")
        }
    }

    func testFillingStopsAtTheSizeOfTheImage() throws {
        let folder = try folder(UUID().uuidString, in: manager.temporaryDirectory)
        defer { try? manager.removeItem(at: folder) }
        // This file is on the startup disk, which does not refuse.
        for limit in [3 << 20, (1 << 20) + 5000, 100] {
            let file = folder.appendingPathComponent("Filler \(limit)")
            let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            XCTAssertGreaterThanOrEqual(descriptor, 0)
            defer { close(descriptor) }
            XCTAssertThrowsError(try ScratchVolume.pour(into: descriptor, atMost: limit)) {
                XCTAssertEqual(
                    ($0 as? DiskImageFailure)?.description,
                    "fill: \(limit) bytes were written and the volume did not refuse")
            }
            XCTAssertEqual(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, limit)
        }
    }

    func testAVolumeThatIsAlreadyGoneIsNotFilledAndCanBeMountedAgain() throws {
        var around: URL?
        try withVolume { volume, _, _ in
            around = volume.mount.deletingLastPathComponent()
            XCTAssertEqual(volume.mounted, true)
            try volume.detach()
            XCTAssertEqual(volume.mounted, false)

            // The mount point is now a folder on the startup disk.
            XCTAssertThrowsError(try volume.fill()) {
                XCTAssertEqual(
                    ($0 as? DiskImageFailure)?.description,
                    "fill: the volume is not mounted, so nothing was written")
            }
            XCTAssertEqual(names(volume.mount), [])

            try volume.detach()
            try volume.remount(readOnly: false)
            XCTAssertEqual(volume.mounted, true)
            let filler = try volume.fill()
            XCTAssertGreaterThan(try filler.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 1 << 20)
            try volume.detach()
        }
        XCTAssertFalse(manager.fileExists(atPath: try XCTUnwrap(around).path))
    }

    func testAFailedTestReportsItsOwnErrorAndWhetherTheVolumeWasGone() throws {
        struct Marker: Error {}
        var around: [URL] = []
        do {
            try withVolume { volume, _, _ in
                around.append(volume.mount.deletingLastPathComponent())
                throw Marker()
            }
            XCTFail("The error did not leave the test.")
        } catch is Marker {}
        do {
            try withVolume { volume, _, _ in
                around.append(volume.mount.deletingLastPathComponent())
                try volume.detach()
                throw Marker()
            }
            XCTFail("The error did not leave the test.")
        } catch let lost as LostVolume {
            XCTAssertTrue(lost.first is Marker)
            XCTAssertFalse(lost.attached)
            XCTAssertTrue(lost.description.hasPrefix("The scratch volume was no longer mounted"))
        }
        var skipped = false
        do {
            try withVolume { volume, _, _ in
                around.append(volume.mount.deletingLastPathComponent())
                try volume.detach()
                skipped = true
                throw XCTSkip("A skip is not a lost volume.")
            }
            XCTFail("The skip did not leave the test.")
        } catch is XCTSkip {
            // A Mac that cannot mount an image skips here too, before the body.
            guard skipped else { throw XCTSkip("This Mac could not mount a scratch disk image.") }
        }
        XCTAssertEqual(around.count, 3)
        for folder in around { XCTAssertFalse(manager.fileExists(atPath: folder.path)) }
    }

    func testAnImageLeftAttachedWithoutItsVolumeIsDetached() throws {
        struct Marker: Error {}
        var around: URL?
        do {
            try withVolume { volume, _, _ in
                around = volume.mount.deletingLastPathComponent()
                XCTAssertNotNil(volume.attachedDevice())

                // Unmount the volume and leave its image attached.
                XCTAssertEqual(unmount(volume.mount.path, MNT_FORCE), 0)
                XCTAssertEqual(volume.mounted, false)
                XCTAssertNotNil(volume.attachedDevice())
                try volume.remount(readOnly: true)
                XCTAssertEqual(volume.mounted, true)
                XCTAssertThrowsError(
                    try Data("x".utf8).write(to: volume.mount.appendingPathComponent("Written")))

                XCTAssertEqual(unmount(volume.mount.path, MNT_FORCE), 0)
                throw Marker()
            }
            XCTFail("The error did not leave the test.")
        } catch let lost as LostVolume {
            XCTAssertTrue(lost.first is Marker)
            XCTAssertTrue(lost.attached)
        }
        let folder = try XCTUnwrap(around)
        XCTAssertFalse(manager.fileExists(atPath: folder.path))

        // The image is named by its folder in the list of attached images.
        let scratch = try self.folder(UUID().uuidString, in: manager.temporaryDirectory)
        defer { try? manager.removeItem(at: scratch) }
        let list = scratch.appendingPathComponent("list")
        try ScratchVolume.run(
            "/usr/bin/hdiutil", ["info"], step: "hdiutil info", log: scratch.appendingPathComponent("log"),
            output: list)
        XCTAssertFalse(try String(contentsOf: list, encoding: .utf8).contains(folder.lastPathComponent))
    }
}
