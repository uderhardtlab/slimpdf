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

## Movie colours as Apple draws them (2026-12-15)

Found by the independent review after the first acceptance run, then measured on this
Mac (macOS 27, Apple M4). Keynote, PowerPoint for Mac and QuickTime all draw movies
through Apple's reader, so "the same colours" means: the same pixels on screen when
Apple's reader draws the original and the copy.

**What Apple's reader does**

- A movie carries labels that say how its stored numbers turn into colours. Many
  movies carry none. Apple's reader then guesses from the picture size: HD colours
  (BT.709) when the picture is **wider than 704 or higher than 576**, SD colours
  (BT.601) otherwise. Measured on unlabelled H.264 and MPEG-4: 706x404, 720x404,
  718x200, 640x578, 640x600 and 400x578 are drawn as HD; 704x396, 640x576, 400x576,
  16x576, 640x482 and 640x360 as SD.
- So an unlabelled HD movie that Slim scales down to its slide frame crossed that line
  and was drawn in slightly different colours. Fix: such a movie now gets HD labels.
  Unlabelled SD movies stay unlabelled (they can only stay SD).
- Labels on H.264 and HEVC are respected. ProRes made by ffmpeg says BT.709 inside its
  own data, but without a colour note in the file wrapper Apple draws it by the size
  rule. MJPEG is always drawn as BT.601 full range.
- Movies stored as raw RGB (old AVI screen recordings and microscope exports) are drawn
  with the sRGB brightness curve. Slim labelled their copies with the video curve, and
  only one of its three labels reached the file. Mid-tones came out up to 11 of 255
  steps brighter. Fix: all three labels are set, with the sRGB curve.
- ffmpeg's `-colorspace` output options do not reliably reach the file. The `setparams`
  filter does, and it changes no pixel.
- ffmpeg's quick conversion from raw BGR to video colours reads colour from every second
  line and tints fine detail (red 1.8 and blue 1.6 steps darker on average). The flags
  `lanczos+accurate_rnd+full_chroma_int` avoid it.
- ffmpeg's similarity filter converts colours by itself when its two inputs carry
  different labels. The score fell from 0.995 to 0.967 on a perfectly good copy. Both
  sides now get the same labels before they are compared.
- HEVC movies with transparency report an ordinary pixel format in ffprobe. Apple's
  reader names the transparency in the track's format description. Slim asks Apple's
  reader and leaves such movies alone.

**Things that hang or fail in Apple's reader**

- `AVAssetReader.copyNextSampleBuffer` never returns when Swift's shared thread pool is
  busy. Slim uses only callback calls (`loadTracks`, `AVAssetImageGenerator`).
- An image generator must stay alive until its callbacks arrive.
- Asking for the same frame twice in one batch fails for the second one.
- Some real movies (made by old encoders with a key frame every second frame) refuse
  single frames. Slim then tries the neighbours, up to three frames either side.

**The check that guards all of this**

After the similarity score passes, Slim lets Apple's reader draw three frames (at 15,
50 and 85 percent of the length) of the original and of the copy, shrinks each to an
8x8 grid per colour channel and compares. A copy fails when one grid cell differs by
more than 8 of 255 steps, or when a whole brightness range (cells grouped in steps of
32, at least 8 cells) is shifted by more than 3 steps. A failed copy is dropped and
the movie stays as it is. When Apple's reader cannot open the original (raw RGB in an
old AVI), Slim reads the stored pixels with ffmpeg and draws them the same way; that
gives exactly what Apple draws for raw RGB (difference 0.00 on a test clip).

Calibration on the 35 movies that the first acceptance run had changed in the four
real decks, original against the copy Stefan's first check used:

| | worst grid cell | brightness shift |
|---|---|---|
| 33 good copies | at most 4.24 | at most 1.59 |
| 1 good copy with a one-frame timing offset | 6.56 | under 1.6 |
| the raw 2048x2048 time-lapse in the A9 deck (the known brightness error) | 6.69 | 4.09 |
| limits | 8 | 3 |

The limits sit between the good copies and the one bad one. The bad copy is caught by
the brightness shift, not by the single cells.

Correction to the first acceptance run below: its note on the raw time-lapse ("mean
difference 1 of 255") compared stored numbers with ffmpeg, not what Apple draws. Drawn
by Apple, that copy was up to 11 steps brighter in the mid-tones.

To repeat the measurement: take the movies out of a deck and of its copy into
`<folder>/<deck>/orig` and `<folder>/<deck>/small`, then run
`SLIM_CALIBRATE_MOVIES=<folder> swift test --filter printDrawnDifferenceForRealMovies`.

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

## Second acceptance run, after the review fixes (2026-12-15, Balanced, release build)

Run with `slim shrink --level balanced --out testdata/out3 <file>`, one file at a time,
on the code with every review fix in it.

| file | original | copy | saved | time | against the first run |
|---|---|---|---|---|---|
| A9 Projektvortrag.pptx | 334 MB | 28 MB | 92 % | 11 s | 40 KB larger |
| Z02_SU2.pptx | 366 MB | 64 MB | 83 % | 40 s | same size |
| MagNet_P5-2024_Uderhardt.key | 969 MB | 602 MB | 38 % | 127 s | same size |
| 2023-01_MolMed-Seminar.key | 946 MB | 586 MB | 38 % | 239 s | same size |
| 2021-09_PANDORA_B5.pdf | 105 MB | 16 MB | 84 % | 14 s | same size |
| 2024-10_DGVS.pdf | 87 MB | 39 MB | 55 % | 10 s | same size |
| text-only.pdf | 438 KB | no copy | "already small" | 0 s | same |

- **Movie colours.** All 35 changed movies (17 MolMed, 9 MagNet, 7 Z02, 2 A9) were taken
  out of the new copies and compared with their originals as Apple's reader draws them:
  35 the same, none different, none undecided. Worst grid cell 6.56 (the movie with the
  one-frame timing offset; all others at most 4.24), largest brightness shift 1.59.
  The raw time-lapse in the A9 deck went from 6.69 / 4.09 (first run) to 1.39 / 0.55.
- **No movie is newly left alone.** The new colour check refused none of the 35.
- **Cropped movies are larger now.** The A9 time-lapse is 666x666 (first run 640x640) and
  one Z02 movie is 662x372 (first run 640x360), because their slide frames show only part
  of the movie. That is the 40 KB.
- **Length and frames.** Every changed movie decodes to the end without an error, with
  the same length (within 0.02 s), the same number of shown frames and the same number
  of sound tracks. Three originals hold a few frames that are trimmed away and that no
  player shows (66 stored, 65 shown; 260 / 258; 2240 / 2217). The copies hold the shown
  frames only. The first run's note "same frame count" was true for shown frames, not
  for stored ones.
- **Second run says "already small"** for all six new copies (0 to 122 s each).
- **Not repeated:** opening the copies in Keynote and PowerPoint and the slide-by-slide
  comparison. Only movie data changed since the first run; pictures, text and the file
  structure are written by the same code, and the PDFs came out the same size.

Other movie kinds, tested with made-up clips (no such movie is in the four real decks):
a movie filmed upright on a phone stays upright and undistorted; a movie with non-square
pixels keeps its shape; an interlaced movie is left alone; an HEVC movie with
transparency is left alone.


## S5: the Keynote slide layout can be read (2026-12-15)

Question: can Slim learn from a Keynote deck how large each picture and movie is shown, with
enough certainty to size them by it? Result: **pass**, on both real decks
(`MagNet_P5-2024_Uderhardt.key`, single file; `2023-01_MolMed-Seminar.key`, folder form).
Only copies of the index files were read. Scripts are in `spikes/s5/`. Numbers below are
given as MagNet / MolMed.

**How the index is built**

- An `.iwa` file, once its Snappy chunks are decoded and joined (S1), is a row of archives:
  a length, a header, then one payload per message the header lists. Everything is protobuf.
  Header: field 1 the archive's id, field 2 one entry per message, field 3 a "merge" flag.
  Entry: field 1 the record type, field 3 the payload length, field 5 the ids of other records
  it points at, field 6 the ids of the media files it uses.
- All 85 / 73 index files parse to the last byte: 7753 / 7445 records, no id used twice.
- `Index/Metadata.iwa` holds one record of type 11006 with one entry per media file (field 4):
  field 1 the media id, 2 the SHA-1, 3 the preferred name, 4 the file name in `Data/`, 18 the
  size in bytes. 497 / 390 entries; 10 / 8 of them name files that are not in the deck.
- Every media id is used by at least one record, and no record uses an id that is not listed.

**Who uses media**

Only five record types carry media ids:

| type | what it is | records |
|---|---|---|
| 3005 | picture on a slide | 226 / 169 |
| 3007 | movie on a slide | 14 / 49 |
| 4 | slide entry in the navigator (its thumbnail) | 78 / 66 |
| 10 | theme | 1 / 1 |
| 2023 | list style (picture bullets) | 3 / 1 |

For pictures and movies the ids in the record header are exactly the ids found in the
record's own reference fields (0 differences). A picture record points at its picture
(field 11), its small copy (12) and, when adjusted, further versions (14 to 17). A movie
record points at the movie (14) and its poster picture (15).

**Sizes**

- A picture or movie record starts with a "drawable" (field 1): geometry (field 1: position,
  size as two floats in points, flags, angle) and the id of its parent (field 2).
- The slide size is in the show record (type 2, field 4): 1920 x 1080 points in both decks.
- Parents are groups (type 3008) and, at the top, a slide (type 5; template slides are type 5
  too). Seen chains: straight on a slide 146 / 138, one group 47 / 45, two 35 / 28, three
  12 / 3, four 0 / 4. Nothing else was ever a parent.
- **Masked (cropped) pictures.** The mask is a record of its own (type 3006) whose parent is
  the picture; the picture points at it in field 5. The picture's geometry is the size of
  the *whole* picture: for all 54 / 49 masked pictures the geometry has the same proportions
  as the file. One picture is drawn 8705 x 7464 points (4.5 slides wide) behind a small
  mask. It needs every pixel it has, and the reading says so.
- **Stretched pictures.** 8 unmasked pictures in MagNet are drawn with other proportions than
  the file (up to 30 percent). Slim's sizing covers the larger of the two ratios, which is
  enough whichever way Keynote fits the picture into its box.
- **Keynote's own record of the pixel size** (field 9) matches the file for all unmasked
  pictures (172 / 119; one placeholder picture in MolMed records no size). For 8 / 7 masked
  pictures it differs from the file (for example 7680 x 4320 recorded, 2598 x 1462 in the
  file): Keynote's own "Reduce File Size" made the file smaller and left the record alone.
  Slim leaves it alone too.
- **Groups do not stretch their children.** A group record holds only its own drawable and
  the list of children. Its stored size is often not the box around its children (16 / 9
  picture-only groups differ, one by a factor of 5.9), so two readings were tested against
  Keynote's own export: child sizes as stored, or stretched to the group's size. As stored
  matches (correlation 0.85 to 0.90); stretched does not (0.10 to 0.17).

**Checked against what Keynote draws**

`spikes/s5/verify_geometry.py` takes each picture, places it where the reading says (sum of
the positions up the parent chain, cut by its mask), and compares that region with the pages
of Keynote's own PDF export from the first acceptance run (2880 pixels wide, all slides).
It then tries the same picture 8 to 18 percent larger or smaller and shifted by 4 percent.

| | MagNet | MolMed |
|---|---|---|
| pictures compared | 188 | 132 |
| clearly visible in the export | 160 | 96 |
| the size and place as read match best | 151 | 94 |
| inside groups: as read matches best | 64 of 65 | 43 of 45 |
| masked: as read matches best | 30 of 31 | 25 of 26 |

Four of the 11 cases where a variant scored better were looked at side by side: each
picture sits exactly where and as large as read; a white frame line around it makes the
slightly smaller variant score higher. Pictures that are not clearly visible lie under
another picture or a movie poster, or are recoloured. Rotated and flipped pictures (26 / 18)
were left out of this check; turning a picture does not change how many pixels it needs.

**Animations**

Each animation is a record of type 8: field 1 the drawable it acts on, field 4 its settings,
in there field 18 with the kind ("In", "Out", "Action") and the effect's name.

- Kinds and effects seen: In and Out with `apple:wipe`, `dissolve`, `appear`, `bc-appear`,
  `movie-start`, `zoom`, `pop`, `move in`, `wipe-iris`, `3D-cube`, `dissolve character`,
  `com.apple.iWork.Keynote.Blur`; Action with `apple:action-scale` (3 / 0),
  `apple:action-motion-path` (2 / 0), `apple:action-rotation` (0 / 1).
- A Scale action stores its factor as a double in field 11 of the settings: 2.0, 2.057 and
  3.829 in MagNet. No other animation has that field.
- 2 / 25 animation records carry a second message, a patch that renames the effect
  `apple:bc-appear` to `apple:appear`. The archive header then has the merge flag, and the
  patch message has header fields 7, 8, 9 and 11. All of them act on text boxes. Slim does
  not apply patches; a record with one counts as "cannot tell".

**What this means for sizing**

- At Balanced one point is 1.5 pixels (2880 over the slide's 1920).
- Media whose every use is a picture or movie record with a readable size and parents:
  281 files, 958 MB / 213 files, 935 MB. Without (thumbnails of slides, theme pictures,
  bullets): 78 files, 1.8 MB / 61 files, 1.3 MB. Those keep the cap.
- The Swift reader in the app gives the same sizes as the spike scripts on both decks
  (`SLIM_KEYNOTE_ROOT=<unpacked deck> SLIM_KEYNOTE_DATA=<its Data folder> swift test --filter printLayoutOfARealKeynoteDeck`).

**Decision (ruling):** build it, with the rule "a file is sized only if every one of its
uses is found and understood; otherwise it keeps the cap" (docs/design.md, section 17).

Not learned, and so treated as "cannot tell": pictures used as a shape's or a table cell's
fill, pictures inside text, action effects other than scale, move, rotate and opacity, and
any deck whose index does not parse to the last byte.

## Third acceptance run: Keynote layout (2026-12-15, Balanced, release build, branch `keynote-layout`)

Run with `slim shrink --level balanced --out testdata/out5 <file>`, on the code that sizes
Keynote media by how large the deck shows them (docs/design.md, section 17). Only the two
Keynote decks were run. The PowerPoint and PDF test copies were no longer in `testdata`
(Stefan had them moved to the Trash through the main session), so those runs were not
repeated.

| file | original | copy | saved | time | pictures made smaller | movies made smaller | before |
|---|---|---|---|---|---|---|---|
| MagNet_P5-2024_Uderhardt.key (single file) | 969 MB | 463 MB | 52.2 % | 125 s | 164 of 345 | 9 of 14 | 38 % |
| 2023-01_MolMed-Seminar.key (folder form) | 946 MB | 479 MB | 49.4 % | 189 s | 119 of 236 | 27 of 38 | 38 % |

Where the bytes went (MB, original to copy): MagNet pictures 312.7 to 118.6, movies 647.5
to 335.7. MolMed pictures 109.0 to 55.1, movies 827.8 to 414.6.

Against "Done means" of the task:

1. **At least 50 percent: met for MagNet, missed for MolMed by 0.6 points.**
   - With the layout alone MolMed reached 46 percent (512 MB). Two very grainy two-photon
     movies (49 MB and 22 MB), now sized to a frame of about 640 pixels, failed the quality
     check at both regular settings and stayed at full size. The finer third try
     (design, section 17.7) brings them in at 55 and 48 percent of their size, under the
     same check. That gives 49.4 percent.
   - What is left in the MolMed copy is 87 percent movies. Eleven movies (130 MB) are
     untouched because a copy at the same quality is not smaller: the largest, 44 MB,
     comes out at 123 percent of its size even with 29 percent fewer pixels; two (31 MB
     and 2 MB) fail the quality check; the others gain under 10 percent.
   - Tried and not taken: the encoder's slowest mode (`-preset veryslow`). The two largest
     movies came out 5 and 2 percent smaller, at three times the encode time and with a
     slightly lower similarity score. That would lift MolMed by about one point.
     Stefan was asked and chose to keep the result as it is (2026-12-15).
   - No quality limit, floor or cap was lowered.
2. **Copies open in Keynote: met.** Keynote opened both originals and both copies and
   exported each as slide pictures and as PDF, with no blocking alert: 24 slide pictures
   and 56 PDF pages for MagNet, 37 and 37 for MolMed, the same counts for original and
   copy. The single-file copy passes `unzip -t` and holds the same 578 entries as the
   original. All four decks were byte-identical before and after Keynote had them open.
3. **Slide by slide.** The numbers are lower than in the first run, and that is expected:
   then almost no picture was resized, now 283 pictures are changed, most of them resized to
   1.5 pixels per slide point.

   | | pictures | byte-identical | lowest mean | lowest worst spot |
   |---|---|---|---|---|
   | MagNet, Keynote's slide pictures (1920x1080) | 24 | 0 | 0.9954 | 0.76 |
   | MolMed, Keynote's slide pictures | 37 | 14 | 0.9897 | 0.49 |
   | MagNet, PDF pages drawn 2880 wide | 56 | 9 | 0.9650 | 0.28 |
   | MolMed, PDF pages drawn 2880 wide | 37 | 14 | 0.9931 | 0.48 |

   The PDF pages are drawn at exactly the density the copies are sized for, so this is
   the hardest look. The least alike spots were cut out of both and looked at enlarged:
   - MagNet pages 4 and 16 (worst spot 0.28), a cyan fluorescence picture with a scale
     bar: at 6x the finest dots are a touch softer; same structures, same brightness.
   - MagNet page 15: a hard white-to-black edge inside a screenshot has a one-pixel grey
     step at 6x.
   - MagNet page 33 (lowest mean), six electron micrographs of 2048 pixels shown 441
     points wide: the film grain has another pattern; the structures are the same.
   - MolMed slide 22 (worst spot 0.49), a figure with labels 6 pixels high, cut from
     1206 to 904 pixels: at normal size no difference was seen; at 5x the labels are a
     touch softer.
   - No picture is shifted: of the 83 resized pictures of MolMed, 81 sit within a quarter
     pixel of the original resized the same way. The other two have transparency, which
     fools that measure; laid on white and on black they match their originals (mean
     difference under 1 of 255).
   - **Limit to know.** A Full HD projector shows one pixel per slide point; the copies
     carry 1.5. On a 4K or Retina screen a picture that had 2 or more pixels per point
     in the original can look a touch softer next to it. This is the same trade the
     PowerPoint copies make (220 ppi is 1.53 pixels per point). Gentle keeps 2.
4. **Movies.**
   - Colours as Apple's reader draws them
     (`SLIM_CALIBRATE_MOVIES=<folder> swift test --filter printDrawnDifferenceForRealMovies`):
     36 changed movies (9 MagNet, 27 MolMed), 36 the same, none different, none
     undecided. Worst grid cell 7.80 (the movie with uneven frame timing, below), then
     6.27 (the known one with a one-frame offset), all others at most 3.12. Largest
     brightness shift 1.32. Limits 8 and 3.
   - Every changed movie decodes to the end with no error the original does not have,
     with the same number of shown frames and of sound tracks.
   - Length: the same within 0.02 s for 34 of the 36. `media3-9322.mp4` is 0.026 s
     shorter (its last frame is shown for 1/30 s instead of 1/15 s; this movie was
     changed in the earlier runs too). `media13-9345.mp4` is 0.08 s longer (3.56 s to
     3.63 s): its original shows the first frames 1/30 s apart and the rest 1/20 s
     apart, and the copy shows all 73 frames 1/20 s apart. The movie step has always
     treated such movies this way; this one is newly changed because it now plays in a
     small frame. Not visible, noted in the design (section 16.7) with the fix that was
     measured but not applied.
5. **Zoomed and enlarged pictures keep their pixels.** Of the three pictures with a Scale
   animation, one needs 1986x1356 and keeps 2072x1357; the other two need more pixels
   than they have and are untouched. The picture drawn 8705 points wide behind a mask
   is untouched.
6. **Second run says "already small": met** for both copies (38 s and 63 s).
7. **Tests:** 316 pass (274 before this work).
8. **Stefan's own look: open.**

To see what the layout says about a deck, or why a movie was shrunk or left alone:
`SLIM_KEYNOTE_ROOT=<unpacked deck> SLIM_KEYNOTE_DATA=<its Data folder> swift test --filter printLayoutOfARealKeynoteDeck`
and
`SLIM_WHY_ROOT=<unpacked deck> SLIM_WHY_DATA=<its Data folder> swift test --filter printWhyEachMovieOfARealDeckIsShrunkOrLeftAlone`.

**Merged and installed (2026-12-15).** On Stefan's OK the work was moved onto `main` and
the app rebuilt and installed as version 1.2 (`/Applications/Slim.app`). All 316 tests
passed on that state. The installed app, with its own packed engines, was given the
MagNet deck: its copy is byte-identical to the command-line copy above (462,979,147
bytes, 137 s). Stefan gave the OK before looking at the two copies himself, so point 8
stays open.

## PDFs that Slim gave up on: see-through pictures and the page check (2026-12-16)

Stefan kept getting "This file could not be made smaller without visible loss." Adobe
shrinks the same files. Slim 1.2 was run at Balanced over the 66 PDFs in his Desktop and
Downloads folders to find out why (copies went to a scratch folder):

| outcome | files |
|---|---|
| smaller copy | 16 |
| "already small" | 47, of them 13 larger than 1 MB |
| "could not be made smaller without visible loss" | 2 (15 MB and 35 MB) |
| digitally signed, left alone | 1 |

### Cause 1, a real flaw: see-through pictures got dark rims

A PDF stores a see-through picture as opaque colour plus a mask that says what shows.
Where the mask hides a pixel the colour can be anything. Keynote, PowerPoint and LaTeX
exports store black there. Slim resized the colour alone. At the edge of every shape the
hidden black was mixed into the pixels that show, so letters and lines got a dark rim.
The mask itself was left at its old size.

- Slide export, page 10 (a diagram of 2720x1928 with a mask, 453 pixels per inch, down
  to 200): page score 0.459, limit 0.80. Zoomed to 400 percent the copy's letters have a
  dark outline. At normal size it is hard to see, and the check was right to refuse it.
- The thesis (137 pages, 35 MB): 31 of its pictures are see-through and hold 33.3 of
  the 35 MB. 24 pages failed at Balanced, 11 at Gentle.
- The smaller picture itself is placed correctly: measured shift against an ideal
  resize 0.00 pixels.

Fix: `Cutout`. Colour and mask are resized as one picture, each colour weighted by how
much of it shows, and the mask goes down with the picture. Hidden pixels then take the
colour of the nearest showing pixels, so neither a resize nor a JPEG has an edge to
smear. This also holds for a see-through picture that keeps its size and only becomes a
JPEG. A hard mask (a 1-bit picture under `/Mask`) is read the same way and is itself left
as it is. Still left alone: a colour that stands for "see-through" (`/Mask` as numbers),
and colour already mixed with a backdrop (`/Matte`).

### Cause 2, a false alarm: the page check tripped over how pages are drawn

The second try, one level gentler, failed on another page of the slide export (score
0.787). On that page two microscope pictures had only changed from lossless to JPEG, at
the same pixel size.

- The stored pixels of original and copy differ by at most 8 of 255 (mean 0.9).
- Drawn by Apple's renderer at the check's 150 per inch they differ by up to 132.
- Drawn at 600 per inch and averaged down to 150, by up to 46, score 0.984.

Apple's renderer draws a JPEG that it has to shrink differently from a lossless picture
of the same pixels. The check took that for damage. A test now pins it
(`testSamePixelsStoredAsJPEGStillMatch`).

Drawing every page twice as large and averaging down removes this false alarm, but has
one of its own: a picture stored below 300 per inch is enlarged by the renderer, softly,
so a crisp flat drawing brought down to 200 per inch scored 0.737 against its original
(0.95 and more when drawn directly).

| page | drawn directly at 150 | drawn at 300, averaged to 150 |
|---|---|---|
| same pixels, now JPEG (false alarm) | 0.787 | 0.985 |
| dark rims (real flaw) | 0.459 | 0.475 |
| flat drawing, 1200 down to 200 per inch (fine) | above 0.95 | 0.737 |

**Ruling:** a page passes when it matches in the direct drawing, or else in the larger
one. Real damage shows in both. Each quirk shows in one. The limits (mean 0.96, worst
0.80) are unchanged.

### Cause 3: page sizes that differ by a rounding hair

A page of 841.92 points is exactly 1754 pixels high at 150 per inch. The copy's number
came out a hair different, one file rounded up to 1755, and the two drawings could not
be compared. That counted as a failed page. Both files are now drawn at the pixel size
of the original's page.

### What a failed page costs now

Before: the whole file was made again one level gentler, and after a second failure no
copy was written. Now the pictures of the failing pages go back to their originals and
everything else stays small. Only a page that still looks different with its own
pictures is an error, because then something other than a picture went wrong.

The check also looks at more pages. Before: 12 pages spread over the file. Now: every
page that shows a changed picture (up to 120, spread evenly beyond that) plus the 12.

### JPEGs that keep their pixels

Until now a JPEG was only touched when it got fewer pixels. Measured under the quality
guard, saving such JPEGs again at their own size:

| file | JPEGs | bits per pixel | Gentle | Balanced | Strong |
|---|---|---|---|---|---|
| a talk exported from PowerPoint | 103, 10 MB | about 1 | 0 % | 0 % | 0 % |
| a journal paper from 2001 | 10, 2.7 MB | 2 to 9 | -23 % | -51 % | -58 % |
| a lab update with photos | 10, 1.7 MB | 1 to 2 | 0 % | 0 % | -2 % |
| a scanned paper from 1973 | 8, 2.3 MB | under 2 | 0 % | 0 % | 0 % |

**Ruling:** a JPEG that keeps its pixels is saved again only when it holds 2.5 bits per
pixel or more (the line already used for decks) and comes out a quarter smaller. Light
JPEGs cannot gain anything without visible loss. That is where Adobe's "Reduce File
Size" goes further: it accepts the loss.

### What fills the files Slim still calls "already small"

| kind of picture | example | bytes | state |
|---|---|---|---|
| four-ink (CMYK) JPEG, mostly with a mixed-in mask | a grant proposal, 5.0 of 7.8 MB | large | not handled yet |
| palette pictures over four-ink or spot colours | a product brochure, 5.8 of 8 MB | large | not handled yet |
| light JPEGs at low resolution | the PowerPoint talk, 10.4 of 12.5 MB | large | no gain without visible loss |
| 1-bit scans (fax coding) | old journal scans | 1 to 2 MB | already compact |
| lossless pictures behind a hard mask | a preprint, 4.7 of 5.3 MB | large | read since this change, see below |

### Result after the fix, before the independent review

The same 66 PDFs at Balanced:

| outcome | version 1.2 | version 1.3 |
|---|---|---|
| smaller copy | 16 | 19 |
| "already small" | 47 | 46 |
| "could not be made smaller without visible loss" | 2 | 0 |
| digitally signed, left alone | 1 | 1 |

| file | version 1.2 | version 1.3 |
|---|---|---|
| the thesis, 35 MB | gave up | 13 MB (-63 %), 31 of 33 pictures smaller, 24 s |
| the slide export, 15 MB | gave up | 4.4 MB (-71 %), 16 of 22 pictures smaller, 4 s |
| the same slides, exported once more | 8.8 MB (-43 %) | 5.0 MB (-67 %) |
| a journal paper from 2001, 2.9 MB | already small | 1.6 MB (-46 %), 7 of 10 JPEGs saved again |
| a form, 688 KB | 502 KB | 472 KB |

- No file came out larger and none lost its copy. The other 60 results are the same to the byte.
- Page check of the new copies, lowest "worst spot" per file: slide export 0.972, its
  second export 0.984, journal paper 0.977. The thesis had no failing page among the 39
  that were checked. In these four files no picture had to be given back.
- The page that had scored 0.459 (dark rims) now scores 0.972. Drawn at 600 per inch
  next to the original, the letters are softer, as 200 against 423 pixels per inch must
  be, and have no rim.
- A first version of the see-through step did its sums at 8 bits. A pixel that barely
  shows then came back with a colour that was off by up to 16 of 255, and the hidden
  pixels inherited it. Nothing of that could be seen, but the noise cost storage: a flat
  drawing came out larger than its original. The sums are now done at 16 bits.
- The preprint with hard masks is read now, but stays "already small": its figures are
  plots and text at 150 to 200 pixels per inch, and the quality guard refuses to turn
  them into JPEGs. That is the guard doing its job.
- Tests: 334 pass (316 before).

### After the independent review (same day)

A second reader went through the change and found two real faults. Both were confirmed
with a test that failed first.

1. **A bright rim inside hard edges.** The weighted resize held its sums at 16 bits with
   full scale 65025 of 65535. Next to a hard mask edge the resize overshoots by up to
   5 percent. The mask sum was cut off, the colour sums mostly were not, and the division
   gave a colour up to 12 of 255 too bright (pale discs, three times smaller: 816 of
   17,386 showing pixels off by more than 2). With full scale at half the range the
   largest error is 2. The old tests missed it because their edge fell exactly on a pixel
   boundary of the smaller picture.
2. **A mask that a page also draws as a picture.** The mask was resized for the picture
   it masks and then showed blurred where the page draws it. Such a mask now keeps its
   pixels, and is never taken as an ordinary picture either.

A third fault showed while fixing the first. The JPEG check compared the whole picture,
hidden parts included. Measured on a photo with a soft round edge, stored by Apple's PDF
writer (which leaves coarse colours in pixels that barely show):

| how hidden pixels are filled | JPEG check on the whole picture |
|---|---|
| from every pixel that shows, however faintly | passes at quality 0.87, 80 KB |
| from pixels that show 12 percent or more, faint ones keep their colour | fails at every quality (worst spot 0.87 to 0.92) |
| same, and the check looks only at what shows | passes: a JPEG of 66 KB in place of 356 KB |

The faint ring is two pixels wide and adds at most 2 of 255 to what the page shows, yet
it decided the verdict. The check now compares picture and JPEG as they show through the
mask, on white and on black, and counts only regions where something shows. Large hidden
areas used to lift the average too; they no longer do.

### Result of the final code (version 1.3 as installed)

- Tests: 343 pass (334 before the review, 316 before this work).
- The same 66 PDFs at Balanced: 19 smaller copies, 46 "already small", 1 signed, none
  refused, no error, no copy as large as its original. That is the outcome from before
  the review fixes, file by file.
- 14 of the 19 copies are the same to the byte as before the review fixes. The other five
  moved by 1.4 percent at most: the slide export 4.40 MB (was 4.42), its second export
  4.97 MB (was 5.04), the thesis 13.14 MB (was 13.07), the form and the poster by less
  than 400 bytes.
- Slide export: 17 of 22 pictures smaller (16 before), all 11 pages scored again, lowest
  worst spot 0.973 (page 10, the one with the former dark rims).
- Thesis: 31 of 33 pictures smaller, 39 pages checked, none failed, 18 s.
- Looked at next to the original: page 10 of the slide export at 600 per inch and a page
  of box plots in the thesis at 300 per inch. Softer lettering, as fewer pixels must give.
  No dark rim and no bright rim.

To see what Slim makes of each picture of a PDF, and how the page check scores a copy:
`SLIM_PDF_PICTURES=<file> swift test -c release --filter explainEachPictureOfAPDF` and
`SLIM_PDF_EXPLAIN=<file> [SLIM_TRY_OUT=<folder>] swift test -c release --filter explainThePageCheckOfAPDF`.

## A fourth level, and why Strong was weaker than Balanced (2026-12-16)

Stefan said yes to a fourth level that accepts some visible loss. Building it started with
a look at how the three existing levels behave on his 66 PDFs (237 MB), and that look found
a fault first.

### Strong gave larger copies than Balanced

With the code of version 1.3 the 66 files came to 142 MB at Balanced and to 166 MB at
Strong. On the large files the Strong copy was the larger one.

`explainThePageCheckOfAPDF` showed why. The page check of 1.3 draws every page at 150 per
inch and wants the worst spot at 0.80 or better, whatever the level. Strong keeps 150
pixels per inch in a picture, so the fine lettering inside slides and figures is a little
softer than at Balanced. Pages of that kind scored 0.63 to 0.75 at their worst spot. They
were looked at next to their originals at 300 per inch: slightly softer lettering, nothing
broken. Each of them still got its original pictures back, and an original picture is
several times the size of the one Balanced makes.

A second, smaller cause: a JPEG got at most three raises of quality. Strong starts at 0.72
and so stopped at 0.87. A picture that needs 0.90 became a JPEG at Balanced (which starts
at 0.82) and stayed as it was at Strong.

### From how far to look

The same copies were scored from several distances, with the larger drawing made at 300
per inch each time. Worst spot of the lowest page per file:

| copy | 150 per inch | 110 | 75 | 50 |
|---|---|---|---|---|
| the copy with dark rims from version 1.2 (real damage) | 0.47 | 0.54 | 0.67 | 0.70 |
| Strong, a slide export | | 0.90 | 0.98 | |
| Strong, a talk exported from PowerPoint | | 0.86 | 0.90 | |
| Strong, a thesis | | 0.91 | 0.95 | |
| Strong, a scanned document | | 0.76 | 0.89 | |
| Smallest, the talk export | | | 0.77 | 0.84 |
| Smallest, a grant proposal | | | | 0.91 |
| Smallest, the scanned document | | | 0.84 | 0.86 |

So Strong looks from 75 per inch with the old limit of 0.80, and Smallest from 50 per inch
with 0.78. Soft pages pass, the damaged copy fails at every distance. 60 per inch was
tried too and gave erratic scores, so it is not used.

One thesis page still fails at Smallest (0.66 at its worst spot): a figure of scatter
plots whose dots and axis lettering are too fine for 110 per inch. It now gets the picture
Strong makes and passes with 0.995. With the rule of version 1.3 it would have taken its
original back, and the copy would have been 6.7 MB instead of 5.0 MB (5.1 MB with the
final numbers).

### A filter for tiny lettering was tried and dropped

On a microscope manual Smallest makes the lettering in screenshots of the control program
unreadable. The screenshots are stored at about 400 per inch and their lettering is only
a few pixels high. The idea was to score every picture against a smaller version of
itself and to spare the ones that lose the most. The scores (average and worst spot) of
the picture at Strong's size against Smallest's size:

- manual screenshots: 0.97 to 0.98, worst spot 0.08 to 0.71 (the two that become
  unreadable: 0.19 and 0.08)
- thesis figures, which stay readable: 0.92 to 0.99, worst spot 0.09 to 0.70
- pictures of the talk export: 0.75 to 0.98, worst spot 0.19 to 0.85

The ranges overlap fully. The score cannot tell lettering that becomes unreadable from a
plot that merely gets softer. No filter was built. The app warns instead.

### Result on the 66 PDFs, final code

| | Gentle | Balanced | Strong | Smallest |
|---|---|---|---|---|
| all 66 files, from 237.0 MB | 203.4 MB | 141.6 MB | 117.1 MB | 87.9 MB |
| smaller copies | 12 | 19 | 25 | 31 |
| "already small" | 53 | 46 | 40 | 34 |
| digitally signed, left alone | 1 | 1 | 1 | 1 |

- No file is larger at a stronger level than at a gentler one.
- Balanced makes the same copies as version 1.3: 19 copies, same sizes. Between two runs
  of the same code one copy can differ by 3 bytes at its very end, where a PDF keeps an
  ID that changes with every save. Gentle gives the same sizes as before this work too.
- Slowest file: 20 seconds (the thesis at Smallest, with one page stepping back).

Some files, in MB:

| file | original | Balanced | Strong | Smallest |
|---|---|---|---|---|
| a thesis, 137 pages | 35.4 | 13.1 | 8.7 | 5.1 |
| a slide export | 15.1 | 4.4 | 3.6 | 2.8 |
| a microscope manual | 49.2 | 13.7 | 7.6 | 3.2 |
| a talk exported from PowerPoint | 12.5 | already small | 10.3 | 7.1 |
| a preprint | 5.3 | already small | 4.8 | 1.4 |
| a scanned document | 4.6 | 1.4 | 0.8 | 0.5 |

The talk export is the file that started this: version 1.3 could only call it "already
small".

Looked at next to the original, at 300 per inch: thesis plots at Smallest (softer
lettering, still readable), the thesis page that stepped back to Strong (hard to tell
from the original), slide illustrations at Smallest (softer, no rims, no colour fault).
The manual's screenshots at Smallest are the bad case described above.

### After the independent review (same day)

A second reader found four things to fix (`docs/design.md`, section 19.4a): the quality
steps of Smallest did not line up with Strong's, a gentler round read every picture out
again, the larger page drawing could reach 18000 pixels a side on a poster, and a page
sharing a picture with a failing page was not looked at again. All four are fixed, each
with a test that failed first.

The 66 PDFs were run once more at all four levels. Gentle, Balanced and Strong: same
copies as before the fixes. Smallest: 87.9 MB instead of 87.4 MB, because it now starts at
quality 0.62 instead of 0.60; no copy moved by more than 5 percent. Still no file that is
larger at a stronger level. The numbers above are those of the final code.

Decks at Smallest, into a scratch folder: a PowerPoint talk of 334 MB came to 12 MB in 18
seconds (Balanced: 28 MB), a Keynote talk of 969 MB to 172 MB in about 2 minutes. Both
copies passed Slim's own checks before they were handed over. Frames of two movies in the
PowerPoint copy were put next to the original: softer, same colours.

Tests: 365 pass.

To see what a level does to each picture of a PDF and how its pages score:
`SLIM_PDF_EXPLAIN=<file> SLIM_TRY_LEVEL=smallest [SLIM_TRY_OUT=<folder>] swift test -c release --filter explainThePageCheckOfAPDF`.
To score an existing copy from several distances:
`SLIM_PDF_PAIR="<original>|<copy>" swift test -c release --filter scoreTheCopyOfAPDFAtEveryLevelsDistance`.
