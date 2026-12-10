# Third-Party Licenses

ParcelZip bundles the following third-party components. 7-Zip ships as external standalone files, used across a process boundary: the 7-Zip command-line executable (`macos/Resources/Bin/7zz` on macOS, `Bin\7z.exe` + `Bin\7z.dll` on Windows) and the unmodified official Windows GUI self-extractor module `7z.sfx` (both platforms), which ParcelZip prepends byte-for-byte to `.7z` payloads when the user creates a self-extracting `.exe` archive.

## 7-Zip 26.02 (`7zz`, `7z.exe` / `7z.dll`, `7z.sfx`)

- **Author**: Igor Pavlov
- **Website**: https://www.7-zip.org/
- **Source Code**: https://www.7-zip.org/download.html / https://github.com/ip7z/7zip
- **License**: GNU LGPL v2.1+ (with unRAR license restriction for the RAR decompression code)

Summary of 7-Zip licensing terms (see the official [7-Zip License](https://www.7-zip.org/license.txt) for full details):
- Most of the 7-Zip source code is licensed under the **GNU LGPL v2.1 or later**.
- Some files are in the public domain or under BSD 3-Clause / BSD 2-Clause licenses.
- The unRAR decompression code carries the **unRAR restriction**: you may not use the unRAR source code to re-create a RAR compression algorithm.
- Redistribution of `7zz`, `7z.exe`, `7z.dll` and `7z.sfx` is permitted under the terms of the GNU LGPL v2.1+ and the unRAR license notice. Self-extracting archives produced by ParcelZip therefore contain the LGPL-licensed `7z.sfx` stub unmodified.

## highlight.js 11.11.1 (`shared/vendor/highlight/highlight.min.js`)

- **Authors**: Ivan Sagalaev, Josh Goebel and contributors
- **Website**: https://highlightjs.org/
- **Source Code**: https://github.com/highlightjs/highlight.js
- **License**: BSD 3-Clause (full text in [`shared/vendor/highlight/LICENSE`](shared/vendor/highlight/LICENSE))

The unmodified "common" build (36 languages) colours code and text previews and filmstrip thumbnails. It runs in WebView2 on Windows (copied into the app's `WebUI\vendor` folder) and in JavaScriptCore on macOS (bundled as an app resource), through ParcelZip's own entry point `parcel-highlight.js`.
