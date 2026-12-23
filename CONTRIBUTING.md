# Contributing

For a focused first change, add a synthetic edge case to the RLE, text or conflict tests. Keep the binary codec independent of SwiftUI and the filesystem.

## Local checks

```sh
swift test -c release
./scripts/build-app.sh
./scripts/test-deploy.sh
xcrun swift-format format --in-place --recursive Package.swift Sources Tests scripts
xcrun swift-format lint --strict --recursive Package.swift Sources Tests scripts
shellcheck scripts/*.sh scripts/*.command
git diff --check
```

CI runs the same format and shell checks. It also repeats the tests with the address and thread sanitizers, on a macOS 15 image and on an Intel runner. To run a sanitizer locally, use an optimized build. An unoptimized one ran for 18 minutes here without finishing.

```sh
swift test -c release --sanitize=address
INKRELAY_MUTATIONS=100 swift test -c release --sanitize=thread
```

Tests take their preferences from `ScratchDefaults()`. A suite made with `UserDefaults(suiteName:)` leaves a file in `~/Library/Preferences` for every test that writes a value, even after the domain is removed.

`VolumeFailureTests` runs saves against real volumes that are full, read-only or formatted as ExFAT or FAT32. Each test creates a small disk image with `hdiutil` and mounts it under the temporary folder, where Finder does not show it. Together they add about 40 seconds. On a Mac that cannot create or mount an image they are skipped, and the test log says why. When the `CI` environment variable is set, that is a failure instead, so the tests cannot quietly stop running. A test that is stopped early leaves its image mounted until the Mac restarts. `hdiutil info` lists it and `hdiutil detach` removes it. macOS 27 warns that `hdiutil create -size … -volname`, `hdiutil attach -nobrowse -mountpoint` and `hdiutil detach -force` are deprecated. They still work there.

On the Intel CI runner, disk images have failed in ways not seen on the other runners or on a Mac at a desk, so the helper in that file allows for it. Creating or mounting an image is tried up to four times when `hdiutil` answers that a device is busy. An `hdiutil` call that gives no answer in 60 seconds is stopped and counts as a failure of that step. Only `hdiutil` calls have that limit. A file operation on a volume that has stopped answering can still hold a test until the job's own time limit. A volume that is already gone when its test ends counts as unmounted, and an image that is still attached without its volume is detached by its device. When a test fails and its volume is gone by then, the failure says so, and whether the image was still attached. The step that fills a volume first checks that its file is on another device than the temporary folder, and gives up once it has written as much as the image holds, because without the volume the same path is a folder on the startup disk. XCTest reports the error that was thrown last, even one that was caught, so a helper that cleans up after a failed test must throw the test's own error after the cleanup.

The deployment test runs against a temporary install directory, with simulated Launch Services and Spotlight commands. It checks repeated updates, rollback, and protection of unrelated and newer installations.

CI builds with Swift 6.2.4 (Xcode 26.3) and newer. Swift 6.1.2 (Xcode 16.4) fails to compile `WritingSession.swift`. The package and the app bundle declare macOS 15 as their minimum, which is the oldest version CI runs the tests on. No test has run on macOS 14. The default suite skips the private-device integration check and the optional Vision check. To exercise optical character recognition on generated printed text, run the following on a Mac with Apple Vision available.

```sh
INKRELAY_VISION=1 swift test -c release --filter testLocalVisionRecognition
```

A passing Vision smoke test does not establish handwriting accuracy. Check a handwritten sample separately. For UI changes, create the synthetic window preview with `INKRELAY_PREVIEW="$PWD/docs/editor.png" swift test -c release --filter testPreview`. Review the image before committing it.

## Damaged files and limits

`ParserMutationTests` damages a synthetic notebook in 400 seeded ways on every run: flipped bits, lengths at their limits, references pointed at other blocks, cuts and missing slices. Each file must be refused or read without a trap. Where an edit is still accepted, it may only append, the result must open again, and a second edit on the same page must leave the damaged bytes in place. The test also fails if too few files open, too few are refused, or too few edits are accepted, so it cannot quietly stop reaching the page reader. Raise the count to search further.

```sh
INKRELAY_MUTATIONS=20000 swift test -c release --filter testDamagedNotebooks
```

The seed is fixed, so each round damages the same structure in the same way on every run. The sample’s page identifier and text timestamps differ between runs. To keep the bytes of the round being read, name a folder. A trap in the reader then leaves `mutation.note` and `mutation.txt` behind.

```sh
INKRELAY_MUTATION_KEEP=/path/to/folder swift test -c release --filter testDamagedNotebooks
```

`ParserLimitTests` checks these limits at the last accepted value and the next: 5,000 pages, 256 MiB in memory and on disk, 150,000 paths on a page, 50,000 tags, 2 MiB in a metadata block, 64 MiB in any block, 65,536 bytes of text in a record and 96 bytes in a template name. The raster block, typography index and meeting text limits have no boundary test yet. When a reader gains a limit or a new block type, add a case to both.

## Large notebook benchmark

Run the benchmark alone in a release build so the process memory high-water mark excludes other tests.

```sh
INKRELAY_BENCHMARK=1 swift test -c release --filter testLargeNotebook
```

The test creates a synthetic 100-page notebook with dense ink, types on page 50 and checks 12 recovery checkpoints and autosaves. It measures text insertion, recovery and saving separately on the main actor. It also checks file growth, backup count and restoration into an unnamed notebook. Peak resident memory includes the test runner and fixture creation. Compare repeated runs on the same Mac. These local timings exclude window rendering. CI does not enforce a time threshold.

To see how long one autosave keeps the main thread at several notebook sizes, run:

```sh
INKRELAY_BENCHMARK=1 swift test -c release --filter testSaveLatencyBySize
```

The test builds notebooks of 2, 10, 40, 100 and 300 dense pages and autosaves each 40 times through the app's workspace. The first edit of a page appends a copy of it, so the notebooks are 1.3 MB to 127 MB as saved. The test then times the steps of the file work on a second notebook of the same size: the wait for the drive, handing the backup to the drive, writing the replacement, one comparison read and one copy.

`INKRELAY_BENCHMARK_PAGES` takes a comma-separated list of page counts from 2 to 500. `INKRELAY_BENCHMARK_ROUNDS` sets the saves per size, with a minimum of 4. The largest default size needs about 1 GB of free space in the temporary folder. A run that is stopped early leaves its files there.

## Independent format check

Use a separate checkout of [Supernote Editor](https://github.com/troussos/supernote-editor) and Python 3.12. This is the same backend and revision used in CI.

```sh
mkdir -p .build
git clone https://github.com/troussos/supernote-editor.git .build/supernote-editor
git -C .build/supernote-editor checkout --detach 56fbfaf0b04f0fb84dbb117f311fc1eeea034762
python3.12 -m venv .build/verifier
source .build/verifier/bin/activate
python3 -m pip install numpy==2.2.6
SNFORMAT_ROOT="$PWD/.build/supernote-editor" ./scripts/verify-interop.sh
```

The script writes synthetic text, meeting, page-order, template and multi-page continuation notebooks in a temporary directory, checks them with `python3 -m snformat verify` and cleans up. It does not send files to a server.

## Device checks

To exercise background changes locally, set `INKRELAY_PAGE_SAMPLE` to a disposable standard Manta notebook with at least two different built-in portrait backgrounds. Run `swift test -c release --filter testLocalBackgroundRoundTrip`. It changes the first page in memory, adds a page, restores the first template and checks the original file stayed byte-identical. For a physical round trip, use a synced duplicate and compare both templates, text placement and pen editing on the tablet.

Use a new, disposable notebook with two or more portrait pages. Put an existing, reasonably wide single-line box on page two. The optional local test needs its zero-based path record index. Run it only on a copy outside the repository.

```sh
INKRELAY_SAMPLE="/path/to/duplicate.note" INKRELAY_BOX=0 swift test -c release --filter testLocalNotebook
```

The optional `testLocalImportedPageSave` checks manual and automatic saves on a disposable duplicate. Set `INKRELAY_SAMPLE` to a test notebook with blank space on its final page and `INKRELAY_SAVED_SAMPLE` to a new path outside the repository. The test refuses to overwrite the output path.

### Prepare a template check

Set `INKRELAY_PAGE_SAMPLE` to a disposable Manta sampler containing 9 mm ruled paper and a weekly calendar. Set `INKRELAY_TEMPLATE_CHECK` to a new `.note` path outside the repository. Run `swift test -c release --filter testSharedPaperAfterInsertionDeletionAndSave`. This builds a separate three-page meeting using only the two backgrounds from the sampler. The output includes the device checks. Leave both pen lines intact for a subsequent Mac text edit before testing the eraser.

### Check erasing after a Mac edit

Use a disposable meeting with two separate pen strokes and a typed block on its last page. Change the text in InkRelay and keep an exact copy of the saved file outside sync. On the Manta, confirm the new text, use the whole-stroke eraser once and verify that the second stroke remains. Add a dot on blank paper, sync and copy the returned notebook to a different path.

```sh
INKRELAY_SENT="/path/to/before.note" INKRELAY_RETURNED="/path/to/after.note" \
  swift test -c release --filter testLocalStrokeRoundTrip
```

This read-only comparison checks notebook and page IDs, templates, text and earlier pages. The last page must have changed non-text path records and both added and erased pixels outside the text. The file alone cannot identify the eraser tool or confirm which stroke disappeared. Record that observation separately.

### Check handwriting on a text block

Use a notebook that came back from the Manta with pen marks on a typed block.

```sh
INKRELAY_MARKED="/path/to/returned.note" INKRELAY_MARKED_OUT="/path/to/new-folder" \
  swift test -c release --filter testLocalMarkedNotebook
```

The test opens a temporary copy with the editor's own code and types a line at the end of the block on every page that has one block, twice. On each page it checks that the stroke records are unchanged, that no pen pixel in the block is lost or lighter, that none of the tablet's text is left in the block and that nothing changed outside it. Pen pixels are only checked where the old text was not drawn in pen codes. With `INKRELAY_MARKED_OUT` it writes a picture of each page before, while the block is open and after, and the edited notebook. The file you name is not changed. On the Manta, check that the marks are where they were drawn and that one of them can still be erased as a whole.

For a format change, include the expected visible result, which metadata changed, a regression test and any device checks performed. Verify both the page image and the text in edit mode. Check an untouched page and stroke erasing. Verify that both manual and automatic saves preserve the file ID, detect conflicts and leave a readable backup. Use a disposable duplicate for all device tests.

Do not commit personal notebooks, OCR transcripts, local paths or screenshots of private data. Describe file issues with synthetic inputs and the format version. Contributions are licensed under Apache 2.0.
