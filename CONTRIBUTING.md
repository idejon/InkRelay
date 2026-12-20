# Contributing

For a focused first change, add a synthetic edge case to the RLE, text or conflict tests. Keep the binary codec independent of SwiftUI and the filesystem.

## Local checks

```sh
swift test -c release
./scripts/build-app.sh
./scripts/test-deploy.sh
xcrun swift-format format --in-place --recursive Package.swift Sources Tests scripts
git diff --check
```

The deployment test runs against a temporary install directory, with simulated Launch Services and Spotlight commands. It checks repeated updates, rollback, and protection of unrelated and newer installations.

The app and package require Swift 6 and macOS 14 or newer. The default suite skips the private-device integration check and the optional Vision check. To exercise optical character recognition on generated printed text, run the following on a Mac with Apple Vision available.

```sh
INKRELAY_VISION=1 swift test -c release --filter testLocalVisionRecognition
```

A passing Vision smoke test does not establish handwriting accuracy. Check a handwritten sample separately. For UI changes, create the synthetic window preview with `INKRELAY_PREVIEW="$PWD/docs/editor.png" swift test -c release --filter testPreview`. Review the image before committing it.

## Large notebook benchmark

Run the benchmark alone in a release build so the process memory high-water mark excludes other tests.

```sh
INKRELAY_BENCHMARK=1 swift test -c release --filter testLargeNotebook
```

The test creates a synthetic 100-page notebook with dense ink, types on page 50 and checks 12 recovery checkpoints and autosaves. It measures text insertion, recovery and saving separately on the main actor. It also checks file growth, backup count and restoration into an unnamed notebook. Peak resident memory includes the test runner and fixture creation. Compare repeated runs on the same Mac. These local timings exclude window rendering. CI does not enforce a time threshold.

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

For a format change, include the expected visible result, which metadata changed, a regression test and any device checks performed. Verify both the page image and the text in edit mode. Check an untouched page and stroke erasing. Verify that both manual and automatic saves preserve the file ID, detect conflicts and leave a readable backup. Use a disposable duplicate for all device tests.

Do not commit personal notebooks, OCR transcripts, local paths or screenshots of private data. Describe file issues with synthetic inputs and the format version. Contributions are licensed under Apache 2.0.
