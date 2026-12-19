<img src="docs/inkrelay.png" width="82" alt="InkRelay notebook icon" align="right">

# InkRelay

[![macOS](https://github.com/idejon/InkRelay/actions/workflows/ci.yml/badge.svg)](https://github.com/idejon/InkRelay/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache%202.0-13786d)](LICENSE)

Edit a Supernote Manta notebook on a Mac, then pick up the pen again on the tablet.

InkRelay reads native `.note` files. When you change a line of typed text, it updates both the editable text record and the pixels the tablet displays. The SwiftUI app runs locally. Supernote Partner handles file transport if you use a synced folder.

**Developer preview.** Start with a duplicate of a standard Manta notebook. This build targets N5 portrait pages in file format `20260016`. Unknown formats are rejected. Always keep a backup outside the sync folder.

![InkRelay editing a synthetic release planning notebook on macOS](docs/editor.png)

## Build and run

Use macOS 14 or later and a Swift 6 toolchain with the macOS SDK. The app has no third-party runtime dependencies.

```sh
git clone https://github.com/idejon/InkRelay.git
cd InkRelay
swift test -c release
./scripts/build-app.sh
open .build/InkRelay.app
```

The script generates the icon and signs the local build ad hoc. There is no Developer ID or notarization requirement to compile the project locally.

## Try a round trip

On the first **Open Notebook** or **Export Copy**, InkRelay explains why it needs access before looking inside Supernote Partner’s protected container.

- **Use Note Folder** lets InkRelay locate the current user’s folder under `~/Library/Containers/com.ratta.supernote/Data/Library/Application Support/com.ratta.supernote/<account>/Supernote/Note`. macOS may show its own permission dialog. If automatic discovery fails or multiple accounts match, choose the **Note** folder inside **Supernote**. You can drag it from Finder into the picker.
- **Individual Files Only** skips automatic discovery. **Cancel** dismisses the request without saving a new preference.
- **File → Choose Supernote Folder…** remembers a specific folder on this Mac. **File → Forget Supernote Folder** clears the remembered location and switches to individual files. macOS controls access separately and may ask again, especially after an app update.

**Save** still updates only the open file. Selecting a folder does not change any notebooks.

1. Duplicate a disposable notebook on the Manta. Put a short text box on the main layer away from handwriting. Close it and let sync finish.
2. Open the downloaded duplicate in InkRelay. Click the outlined box, change the line in the inspector and choose **Apply Text**. Check the page before saving.
3. **Save** backs up the original and replaces the local file. **Export Copy** creates a separate notebook with a fresh active file ID. Export keeps the original open.
4. Wait for Partner to finish transferring the file. On the Manta, check the visible line and tap into the box. Type a few more words. Close the notebook and sync again.
5. When the local file changes, InkRelay reloads a clean document. If you have a draft or applied edits, you can export them or reload the external version.

Use one writer at a time. InkRelay cannot see pending remote edits, merge conflicting notebooks, or confirm cloud delivery. [Recovery and sync details](docs/format-and-safety.md#recovery).

## What works today

| Tool | Behavior | Limits |
| --- | --- | --- |
| Text | Edit an existing main-layer text box and keep other path records intact | One line within its existing bounds. The rectangle is repainted. Ink underneath can be lost. |
| New line | Click blank space or drag a shallow rectangle, then type | Experimental, export only. Use a box 44–180 device pixels high. |
| Ink | Drag a rectangle, then erase or click a destination to move or duplicate | Main-layer pixels only. Export flattens stroke history on edited pages. Pages with native text boxes are protected. |
| Recognize | Select handwriting, review Apple Vision's transcription, then copy or place it on blank paper | Experimental. Recognition depends on local Vision support and handwriting quality. Placing a new line requires export. |
| Review | Browse thumbnails, zoom, undo and redo applied changes | Standard portrait pages with built-in RLE backgrounds. No PDF, custom PNG template, or real-time recognition support. |

The file limit is 256 MiB. There is no Notability conversion, cloud login, network client, or telemetry in the app.

## Engineering notes

The first device experiment changed the encoded text, yet the tablet still showed the old sentence. A second experiment also replaced the rendered rectangle. The tablet displayed the edit, accepted a longer sentence and returned it in a new record. The original record was still present.

That result shaped the [Swift codec](Sources/MantaKit) and its [regression tests](Tests/MantaKitTests). The reader follows the final footer and matches active text rectangles. The writer appends only changed blocks, reopens the result and compares the decoded pixels and path records. Test notebooks are generated in memory. The screenshot above also uses synthetic data.

- [File layout, safety decisions and limitations](docs/format-and-safety.md)
- [Build, test and contribute](CONTRIBUTING.md)
- [Report a problem without sharing a notebook](SECURITY.md)

## Credits and license

Written by [Jon Ide](https://github.com/idejon). Licensed under [Apache 2.0](LICENSE).

- [troussos / Supernote Editor](https://github.com/troussos/supernote-editor) provides the **snformat** backend used for independent interoperability checks. Its [format research](https://github.com/troussos/supernote-editor/blob/56fbfaf0b04f0fb84dbb117f311fc1eeea034762/docs/FORMAT.md) informed the Swift reader and raster codec.
- [jya-dev / supernote-tool](https://github.com/jya-dev/supernote-tool) provides the foundational Supernote format research acknowledged by that project.

InkRelay implements its own native text writer in Swift. The optional Python verifier runs separately. See [NOTICE](NOTICE) for attribution. InkRelay is independent of Ratta and Supernote.
