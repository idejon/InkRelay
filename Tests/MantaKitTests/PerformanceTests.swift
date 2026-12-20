import AppKit
import Darwin
import XCTest

@testable import InkRelay
@testable import MantaKit

/// Opt in for release profiling. Never collect data from the user's notebooks.
final class PerformanceTests: XCTestCase {
    private func createNotebook(at url: URL) throws -> Int {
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
        for number in 1...100 {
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
            defaults: try XCTUnwrap(UserDefaults(suiteName: id)),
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
}
