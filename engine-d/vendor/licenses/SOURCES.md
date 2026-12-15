# Native libraries and data

`tools/deps.sh` downloads the source archives of these release tags,
checks the pinned SHA-512 and builds them as static libraries. They are
linked into the reader and the media worker.

| Component | Version | License file |
|---|---|---|
| zlib | 1.4 | `zlib.txt` |
| FreeType | 2.13.3 | `FreeType-FTL.txt`, `FreeType-license-info.txt`, `FreeType-bdf.txt`, `FreeType-pcf.txt` |
| HarfBuzz | 10.2.0 | `HarfBuzz.txt` |
| libjpeg-turbo | 3.2.1 | `libjpeg-turbo-3.2.1.txt`, `libjpeg-IJG.txt` |

On the device FreeType is built with zlib and without PNG, BZip2, Brotli
or HarfBuzz; HarfBuzz is built without ICU or GLib and links no C++
runtime library.

`Unicode-3.0.txt` covers the grapheme-break tables generated from the
Unicode 16 data by `engine-d/tools/generate-grapheme.py`.
