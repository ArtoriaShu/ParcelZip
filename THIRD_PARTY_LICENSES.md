# Third-Party Licenses

ParcelZip bundles the following third-party component as an external standalone command-line executable (`Resources/Bin/7zz`), invoked across a process boundary:

## 7-Zip (`7zz` 26.02)

- **Author**: Igor Pavlov
- **Website**: https://www.7-zip.org/
- **Source Code**: https://www.7-zip.org/download.html / https://github.com/ip7z/7zip
- **License**: GNU LGPL v2.1+ (with unRAR license restriction for the RAR decompression code)

Summary of 7-Zip licensing terms (see the official [7-Zip License](https://www.7-zip.org/license.txt) for full details):
- Most of the 7-Zip source code is licensed under the **GNU LGPL v2.1 or later**.
- Some files are in the public domain or under BSD 3-Clause / BSD 2-Clause licenses.
- The unRAR decompression code carries the **unRAR restriction**: you may not use the unRAR source code to re-create a RAR compression algorithm.
- Redistribution of `7zz` is permitted under the terms of the GNU LGPL v2.1+ and the unRAR license notice.
