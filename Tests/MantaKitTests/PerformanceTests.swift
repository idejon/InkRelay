import AppKit
import CryptoKit
import Darwin
import XCTest

@testable import InkRelay
@testable import MantaKit

/// Opt in for release profiling. Never collect data from the user's notebooks.
final class PerformanceTests: XCTestCase {
    /// Each page carries the same dense bitmap, about 0.42 MB.
    private func createNotebook(at url: URL, pages: Int = 100) throws -> Int {
        let seed = try Fixture.make(ink: false)
        let page = try seed.page(0)
        var bytes = seed.bytes
        var directory = seed.footer
        // A dense field of short marks on the top part of every page.
        var pixels = page.main
        for y in 100..<1100 {
            for x in stride(from: 120 + y % 7, to: 1800, by: 16) {
                let start = y * Canvas.width + x
                for i in 0..<4 { pixels[start + i] = Canvas.ink }
            }
        }
        let bitmap = Canvas.encode(pixels)
        for number in 1...pages {
            var layer = page.layer
            layer["LAYERBITMAP"] = String(bytes.add(bitmap))
            var meta = page.metadata
            meta["MAINLAYER"] = String(bytes.add(layer.bytes))
            meta["PAGEID"] = "P\(number)"
            directory["PAGE\(number)"] = String(bytes.add(meta.bytes))
        }
        bytes.finish(directory)
        try bytes.write(to: url, options: .withoutOverwriting)
        return bytes.count
    }

    @MainActor
    func testLargeNotebook() async throws {
        guard ProcessInfo.processInfo.environment["INKRELAY_BENCHMARK"] == "1" else {
            throw XCTSkip("Set INKRELAY_BENCHMARK=1 to run the large notebook benchmark.")
        }
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Synthetic.note")
        let bytes = try createNotebook(at: file)
        let w = Workspace(
            defaults: ScratchDefaults(),
            backups: root.appendingPathComponent("Backups"),
            startupFile: root.appendingPathComponent("Startup.json"))
        func measure(_ action: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            action()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        let open = measure { w.open(file, addToRecents: false) }
        let turn = measure { w.navigate(49) }
        let editor = try XCTUnwrap(w.writing)
        var keys = [Double]()
        var saves = [Double]()
        var checkpoints = [Double]()
        var typed = ""
        for i in 1...12 {
            try autoreleasepool {
                for c in "Review item \(i). " {
                    let next = String(c)
                    keys.append(
                        measure {
                            editor.view.insertText(next, replacementRange: editor.view.selectedRange())
                        })
                    typed += next
                }
                checkpoints.append(measure { w.checkpointDraft() })
                XCTAssertNil(w.recoveryError)
                saves.append(measure { w.autosaveNow() })
                guard w.safeToClose else { throw NoteError.invalid(w.saveStatus) }
            }
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let backups = try ArchiveEntry.backups(in: w.backups)
        let backupBytes = try backups.map {
            try $0.file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        }.reduce(0, +)
        let saved = try Storage.read(file)
        XCTAssertEqual(saved.pageCount, 100)
        XCTAssertEqual(try saved.page(49).boxes.first?.text, typed)
        XCTAssertEqual(try saved.page(49).main[100 * Canvas.width + 122], Canvas.ink)
        XCTAssertEqual(backups.count, 2)
        func report(_ label: String, _ samples: [Double]) {
            let sorted = samples.sorted()
            let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
            print(
                "BENCH \(label) ms",
                String(
                    format: "median %.3f p95 %.3f max %.3f", median,
                    sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1], sorted.last!))
        }
        print(
            "BENCH bytes", bytes, "growth", saved.bytes.count - bytes, "backups", backupBytes, "peak RSS",
            usage.ru_maxrss)
        print("BENCH open ms", open, "page turn ms", turn)
        report("insert", keys)
        report("recovery", checkpoints)
        report("autosave", saves)

        // The original backup must still open as a separate document.
        let first = try XCTUnwrap(
            try backups.first { entry in
                try entry.file.resourceValues(forKeys: [.fileSizeKey]).fileSize == bytes
            })
        try w.restoreCopy(first, pageIndex: 49)
        XCTAssertNil(w.source)
        XCTAssertEqual(w.number, 49)
        XCTAssertTrue(w.draft.isEmpty)
        XCTAssertEqual(try Storage.read(file).bytes, saved.bytes)
    }

    private func timed<T>(_ action: () throws -> T) rethrows -> (value: T, ms: Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try action()
        return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }

    private func summary(_ samples: [Double]) -> String {
        let sorted = samples.sorted()
        let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        return String(
            format: "median %.2f p95 %.2f max %.2f", median,
            sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1], sorted.last!)
    }

    /// How long one autosave keeps the main thread, by notebook size, and where
    /// the file work spends it. The app saves on the main thread, so the first
    /// figure is how long typing waits. `INKRELAY_BENCHMARK_PAGES` takes a list
    /// of page counts and `INKRELAY_BENCHMARK_ROUNDS` the saves per size.
    @MainActor
    func testSaveLatencyBySize() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["INKRELAY_BENCHMARK"] == "1" else {
            throw XCTSkip("Set INKRELAY_BENCHMARK=1 to run the save latency benchmark.")
        }
        let counts = (env["INKRELAY_BENCHMARK_PAGES"] ?? "2,10,40,100,300").split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.filter { (2...500).contains($0) }
        XCTAssertFalse(counts.isEmpty, "INKRELAY_BENCHMARK_PAGES takes page counts from 2 to 500.")
        let rounds = max(4, Int(env["INKRELAY_BENCHMARK_ROUNDS"] ?? "") ?? 40)
        let manager = FileManager.default
        for pages in counts {
            let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? manager.removeItem(at: root) }
            let file = root.appendingPathComponent("Synthetic.note")
            let bytes = try createNotebook(at: file, pages: pages)
            let index = pages / 2

            // The whole autosave, as the app runs it.
            let w = Workspace(
                defaults: ScratchDefaults(),
                backups: root.appendingPathComponent("Backups"),
                startupFile: root.appendingPathComponent("Startup.json"))
            w.open(file, addToRecents: false)
            w.navigate(index)
            let editor = try XCTUnwrap(w.writing)
            var whole = [Double]()
            for i in 1...rounds {
                try autoreleasepool {
                    let all = NSRange(location: 0, length: (editor.view.string as NSString).length)
                    editor.view.insertText("Review item \(i).", replacementRange: all)
                    whole.append(timed { w.autosaveNow() }.ms)
                    guard w.safeToClose else { throw NoteError.invalid(w.saveStatus) }
                }
            }

            // Not the URL's resource values: they still hold the size from before the saves.
            let autosaved = try XCTUnwrap(manager.attributesOfItem(atPath: file.path)[.size] as? Int)

            // The file work alone, one step at a time, on a second notebook
            // that has had the same first edit and so has about the same size.
            let folder = root.appendingPathComponent("Steps")
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent("Synthetic.note")
            _ = try createNotebook(at: copy, pages: pages)
            let seed = try Storage.read(copy)
            var base = try seed.applying(.insert(try Region(112, 1300, 1200, 100), "Step 0."), to: index)
            let first = try Storage.save(
                base, base: seed, to: copy, backupFolder: folder.appendingPathComponent("Backups"))
            unlink(first.path)
            let box = try XCTUnwrap(try base.page(index).boxes.first?.id)
            var edits = [Double]()
            var saves = [Double]()
            var devices = [Double]()
            var handOffs = [Double]()
            var writes = [Double]()
            var compares = [Double]()
            var copies = [Double]()
            var digests = [Double]()
            for i in 1...rounds {
                try autoreleasepool {
                    let previous = base
                    let edit = try timed {
                        try previous.applying(.replace(box: box, text: "Step \(i)."), to: index)
                    }
                    let note = edit.value
                    var device = 0.0
                    var handOff = 0.0
                    var write = 0.0
                    let save = try timed {
                        try Storage.save(
                            note, base: previous, to: copy,
                            backupFolder: folder.appendingPathComponent("Backups"),
                            allowFlattenedInk: false,
                            write: { handle, data in
                                write += try self.timed { try handle.write(contentsOf: data) }.ms
                            },
                            handOff: { fd in handOff += try self.timed { try Storage.handOff(fd) }.ms },
                            flush: { fd in device += try self.timed { try Storage.flush(fd) }.ms })
                    }
                    unlink(save.value.path)
                    let compare = try timed { try Storage.matches(note, at: copy) }
                    XCTAssertTrue(compare.value)
                    let spare = folder.appendingPathComponent("Copy-\(i).note")
                    copies.append(try timed { try Storage.writeNew(note, to: spare) }.ms)
                    unlink(spare.path)
                    digests.append(timed { SHA256.hash(data: note.bytes) }.ms)
                    edits.append(edit.ms)
                    saves.append(save.ms)
                    devices.append(device)
                    handOffs.append(handOff)
                    writes.append(write)
                    compares.append(compare.ms)
                    base = note
                }
            }
            XCTAssertEqual(try Storage.read(copy).page(index).boxes.first?.text, "Step \(rounds).")
            // The first edit of a page appends a copy of it, so neither loop saves the starting size.
            print(
                "BENCH save pages", pages, "starting bytes", bytes, "autosaved bytes", autosaved,
                "steps bytes", base.bytes.count, "rounds", rounds)
            print("BENCH   autosave on the main thread ms", summary(whole))
            print("BENCH   file work ms", summary(saves))
            print("BENCH     wait for the drive ms", summary(devices))
            print("BENCH     hand the backup to the drive ms", summary(handOffs))
            print("BENCH     write the replacement ms", summary(writes))
            print("BENCH     one comparison read ms", summary(compares))
            print("BENCH     one copy written and read back ms", summary(copies))
            print("BENCH   one digest of the notebook ms", summary(digests))
            print("BENCH   apply the edit ms", summary(edits))
        }
    }
}
