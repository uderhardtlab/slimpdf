# Findings from the feasibility tests

Mac: Apple M4, 10 cores, 24 GB, macOS 27. Keynote is installed as "Keynote Creator Studio".
Engines: ffmpeg (Homebrew, with libx264, libx265, VideoToolbox), MuPDF `mutool` 1.28.7.
All tests ran on copies in `testdata/`. Spike scripts are in `spikes/`.

## S1: Keynote media can be replaced inside the file

Result for the single-file form: **pass**.

- Layout Keynote writes: every zip entry is stored (no compression), no extra fields,
  order `Data/…`, `Index/…`, `Metadata/…`, `preview*.jpg`. No zip64 at 924 MB.
  The rebuilt file mirrors names, order and the stored method (`zip -0 -X -D` with a name list).
- `Index/Metadata.iwa` holds one record per media file with a 20-byte SHA-1 of the file,
  its preferred name and its file name. IWA is a sequence of chunks: `00` + 3-byte
  little-endian length + raw Snappy data, each chunk at most 65536 bytes when decoded.
- Rung (a), stale checksums: Keynote opens the file, exports all slides, no alert.
- Rung (b), checksums replaced with the new SHA-1 (same length) and chunks re-framed as
  Snappy literals: Keynote opens, exports, and **Save** writes a file that still holds the
  replaced media and the patched checksums.
- Slide export, original against both rungs: 23 of 24 slides identical (SSIM 1.000000),
  the one slide with a replaced picture at 0.9997.
- Replaced in the test: a JPEG (15.4 → 4.8 MB), a 16-bit PNG with alpha (18.9 → 1.2 MB),
  an uncompressed TIFF (4.3 → 0.9 MB), an H.264 movie (24.3 → 3.2 MB).

**Decision (ruling):** use rung (b), keep the stored checksum truthful. The spec said to
leave `Index/` alone unless a patch is needed. Both rungs open, but Keynote identifies
media by this checksum, so a stale one is a risk when slides are copied between decks.
If a file's old checksum is not found exactly once in `Metadata.iwa`, that media file is
left untouched.

Folder form (`Index.zip` inside a package folder): the same patch was applied (three
checksums found and replaced, `Index.zip` rebuilt stored). Verification in Keynote is
recorded below under "Folder form".

Practical notes:
- Keynote is sandboxed. A deck must be opened with `open -a Keynote <file>`; an
  AppleScript `open` of a path does nothing.
- Keynote does not open new documents while a slideshow is playing.
- Media names can contain spaces. Types must be sniffed from content.
- Real decks hold 16-bit PNGs with alpha and uncompressed TIFFs. These are large wins
  without changing the file type.

## S2: Movie encoder

Four real clips (H.264 at 20 to 40 Mbit/s, and one uncompressed 2048x2048 AVI).
Percent of source size / mean SSIM (all channels) at the balanced level:

| clip | x264 crf 21 | x265 crf 23 | VideoToolbox HEVC q60 |
|---|---|---|---|
| A 1280x720, 70 s | 48 % / 0.987 | 42 % / 0.983 | 42 % / 0.981 |
| B 1950x1008, 37 s | 36 % / 0.988 | 33 % / 0.983 | 45 % / 0.982 |
| C raw AVI | 1.6 % / 0.996 | 0.5 % / 0.993 | 0.1 % / 0.991 |
| D 1280x1280, 28 s | 19 % / 0.989 | 16 % / 0.988 | 16 % / 0.985 |

At equal SSIM, HEVC is not smaller than H.264 on these noisy microscopy clips
(clip A: x264 crf 21 is 81 MB at 0.9868, x265 crf 20 is 102 MB at 0.9878).
Worst frames of the x264 balanced encodes were inspected at 2x zoom next to the source:
no visible difference.

**Decision (ruling):** use `libx264 -preset slow` for PowerPoint **and** Keynote. The spec
planned HEVC for Keynote. HEVC brought no size gain at equal quality here, and H.264
plays everywhere. Cost if wrong: slightly larger Keynote movies on clean (not noisy) content.

- CRF: gentle 18, balanced 21, strong 24. Pixel format yuv420p. `+faststart`.
- Movie guard, all-channel SSIM on every 5th frame against the source scaled to the
  output size: mean / 5th-percentile frame at least 0.985 / 0.975 (gentle),
  0.975 / 0.96 (balanced), 0.96 / 0.94 (strong).
- Do not attempt a movie when no downscale is needed and the source is under
  0.05 bits per pixel per frame. Everything else is tried and must pass the 10 percent rule.
- Encode time for a 70 s 720p clip: about 25 s.

## S3: PDF engine

`mutool clean` syntax, from its own usage text:
`--{color,gray,bitonal}-{,lossy-,lossless-}image-subsample-dpi=<threshold>,<target>`,
`…-image-recompress-method=<method>[:quality]`, `--recompress-images-when=smaller`.

`mutool clean` with built-in subsampling **fails** on real slide-export PDFs:
a picture used twice on a page (once small, once zoomed) is sized for the small use, so
the zoomed use drops to 37 ppi and looks broken. It sizes by one use, not the largest.

**Decision (ruling):** do not use `mutool clean`'s subsampling. Slim sizes and checks each
picture itself, driving MuPDF through `mutool run` scripts:

1. `extract.js`: list image objects, fingerprint each (32x32 decode), run every page
   through a device that records the largest shown size per fingerprint, then write each
   candidate as PNG, already scaled to its target size, plus a JSON manifest.
2. Swift applies the same picture rules as for decks (`jpegIfPhotoLike`, quality guard,
   10 percent rule against the original stream size).
3. `apply.js`: for each replacement, `new Image(file)`, `doc.addImage`, copy its
   dictionary and raw stream over the old object, keep the old `/ColorSpace` and `/SMask`,
   then save with `garbage=deduplicate,compress=yes,compress-fonts=yes,compress-images=yes,objstms=yes`.

This also gives PDFs the per-picture quality guard, which the spec had given up on.
The whole-file page comparison stays as a safety net.

Candidates: 8 bits per component, 1 or 3 colour components, filter Flate, DCT or none.
Left alone: image masks, indexed colour, CMYK, `/Mask` or `/Decode` present, other filters.
A DCT picture is only touched when it is downscaled.

Prototype results (PIL stood in for the Swift step, JPEG quality 82):

| file | original | result | text | page SSIM (min) |
|---|---|---|---|---|
| PANDORA_B5, 6 pages | 99.8 MB | 6.6 MB | identical | 0.966 |
| DGVS, 43 pages | 82.5 MB | 14.8 MB | identical | 0.981 |
| text-only | 0.43 MB | under 5 % saved | identical | n/a |

Quality lessons from looking at crops:
- A low-resolution false-colour picture shown magnified (75 ppi on the page) shows
  blocky colour after JPEG with 4:2:0 chroma. The guard must score colour, not only
  brightness, and pictures shown below 110 ppi use the gentle thresholds at every level.
- Prefer JPEG without chroma subsampling (4:4:4) for pictures.

Marker: decided in Task 13 (Info dictionary key `SlimLevel` written by `apply.js` before
saving; read back with `CGPDFDocument`).

## S4: Packing the engines

Result: **pass**. `scripts/bundle-engines.sh` copies ffmpeg, ffprobe and mutool plus 45
libraries into `Vendor/` (103 MB) and rewrites every library path to `@loader_path`.

- `otool -L` on every packed file: no `/opt/homebrew` reference, no `@rpath` left.
- `DYLD_PRINT_LIBRARIES=1` for `ffmpeg -version`, `ffprobe -version`, `mutool -v`:
  no library loaded from Homebrew.
- The packed ffmpeg encodes with libx264 and libx265. A copy of `Vendor/` moved to
  another folder still runs.

## Folder form (older Keynote decks)

Result: **pass**. `2023-01_MolMed-Seminar.key` (a package folder with `Index.zip`) with one JPEG,
one PNG and one movie replaced and their three checksums patched opens in Keynote and exports
37 slides. 36 are identical to the unchanged copy, the one with a replaced picture scores 0.9999.
`scripts/export-slides.sh` needed a fix: Keynote reports a folder-style deck with a trailing slash.

## Apple's JPEG writer and colour detail

ImageIO writes 4:2:0 chroma at every quality below 1.0. The undocumented properties
`kCGImageDestinationChromaSubSamplingX` / `Y` set to 1 give 4:4:4 (checked by reading the
file's SOF header). Slim tries 4:2:0 first and 4:4:4 next at each quality step, and a unit
test pins that the key still works.

## Zip fidelity

Slim reads and writes the zip container itself (`ZipArchive.swift`, zlib for deflate), so entry
order, stored or deflated, dates and "made by" are mirrored and no extra fields are added.
Unpacking and repacking the 924 MB test deck takes under 2 seconds and passes `unzip -t`.
The repacked file is 120 bytes shorter than Keynote's: Keynote puts a 20-byte extra field in the
local header of its last six entries (metadata and previews) that the table of contents does not
mention. The S1 rebuilds had none of them and Keynote opened, exported and saved those files.

## Acceptance on the real files (2026-12-11, Balanced, release build)

Run with `slim shrink --level balanced --out testdata/out <file>`, one file at a time.

| file | original | copy | saved | time | pictures made smaller | movies made smaller |
|---|---|---|---|---|---|---|
| Z02_SU2.pptx | 366 MB | 64 MB | 83 % | 39 s | 19 of 26 | 7 of 7 |
| A9 Projektvortrag.pptx | 334 MB | 28 MB | 92 % | 10 s | 22 of 35 | 2 of 3 |
| MagNet_P5-2024_Uderhardt.key (single file) | 969 MB | 602 MB | 38 % | 123 s | 117 of 345 | 8 of 13 |
| 2023-01_MolMed-Seminar.key (folder form) | 946 MB | 586 MB | 38 % | 195 s | 71 of 236 | 17 of 38 |
| 2021-09_PANDORA_B5.pdf | 105 MB | 16 MB | 84 % | 13 s | 22 of 34 | n/a |
| 2024-10_DGVS.pdf | 87 MB | 39 MB | 55 % | 10 s | 64 of 160 | n/a |
| text-only.pdf | 438 KB | no copy | "already small" | 0 s | none | n/a |

Against "Done means" in the design, section 13:

1. **Decks at least 50 percent smaller: met for PowerPoint, missed for Keynote.** Both
   Keynote decks land at 38 percent. Slim does not know how large a picture or movie is
   shown in a Keynote deck, so it can only cap sizes. In the MolMed deck every changed
   picture has identical pixels (lossless repacking of TIFF and PNG); nearly all of the
   saving there is movies. Quality was not lowered to close the gap.
2. **Copies open in their own app.** Keynote opened both copies and exported them with
   no blocking alert. PowerPoint opened both copies with a normal document window and
   all slide thumbnails drawn (window pictures taken); no repair prompt. Every movie in
   every copy was decoded to the end with ffmpeg: no errors that the original does not
   also have (two untouched movies in MolMed carry a timestamp warning in the original
   too), same frame count, same duration, same number of sound tracks. Movies were not
   played by hand inside Keynote or PowerPoint.
3. **Slide by slide.**
   - Keynote, slide pictures (1920x1080): MagNet 21 of 24 slides byte-identical, lowest
     mean 0.9975; MolMed 37 of 37 byte-identical.
   - Keynote, full-quality PDF export rendered at 2880 pixels wide: MagNet 56 pages,
     lowest mean 0.9982, lowest worst-spot 0.955 (first frame of a re-encoded movie;
     the pair was looked at enlarged and shows no visible difference); MolMed 37 pages,
     no changed pixel.
   - PowerPoint decks: PowerPoint's own export needs a macOS permission click that only
     Stefan can give, so the slides were exported by Keynote's PowerPoint import instead
     (959x540). A9: lowest mean 0.9875, Z02: lowest mean 0.9965. The least alike spots
     (a grey electron micrograph, a noisy false-colour picture) were looked at enlarged
     and show no visible difference; at this small export size Keynote's own downscaling
     of a 2048-pixel picture and of the 640-pixel copy differ slightly.
   - The largest single saving, a raw 2048x2048 time-lapse (252 MB) that became a
     640x640 H.264 movie (467 KB) because it plays in a small frame: one frame compared
     at the delivered size, mean difference 1 of 255, no visible difference enlarged 2x.
4. **PDFs at least 30 percent smaller with text intact: met.** 84 and 55 percent. Text
   extraction identical, link count and targets identical, font count identical, page
   safety net: mean 0.997 / worst 0.928 and mean 0.998 / worst 0.970.
5. **Second run says "already small": met** for all six copies (0 to 131 s each; Keynote
   is slow because every movie is tried again before the 10 percent rule rejects it).
6. **Stefan's own look: open.** This is the last gate.

The installed app (`/Applications/Slim.app`, 104 MB): packed engines hold no reference
to Homebrew and load only system libraries and the app's own; three files opened with
the app gave the same numbers as the command-line tool; quitting in the middle of a
deck left no helper process, no work folder and no partial copy.
