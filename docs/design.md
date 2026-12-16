# Slim: design

Date: 2026-12-11
Status: approved by Stefan on 2026-12-11, including the OK to install ffmpeg and
MuPDF with Homebrew.
Working name: "Slim" (Claude's call, easy to change).

## 1. Intent and why

Stefan leads a research group. His talks, grant slides and PDFs are full of
microscopy pictures and movies, and they are very large. He wants a Mac app
that makes a much smaller copy of a PDF, Keynote or PowerPoint file while the
result still looks high quality.

The why, in Stefan's words: big size reduction with high quality. The small
copies are for sending and sharing. Stefan keeps his originals as the master
(confirmed by Stefan, 2026-12-11). Claude's reading, not confirmed: there is no
single exact size limit to hit.

## 2. Who it is for

Only Stefan, on his own Mac (Apple Silicon, macOS 27, Keynote and PowerPoint
installed). Not for the lab, not for Windows. Decided by Stefan.

## 3. What his files look like (measured on his Mac, 2026-12-10)

- About 1,000 decks (541 Keynote, 456 PowerPoint), about 80 GB. 208 are over 100 MB.
- In the biggest decks, movies are 50 to 85 percent of the size.
  Example: one 924 MB Keynote file holds 472 MB of .mp4, 134 MB of .m4v,
  160 MB of TIFF, 116 MB of PNG and only about 29 MB of JPEG.
- Pictures are mostly TIFF and PNG, so they are stored in bulky formats.
- One PowerPoint holds a 240 MB .avi movie. Apple's own movie tools cannot read AVI.
- Keynote files come in two physical forms: a single zip file (with `Index/*.iwa`,
  `Data/`, `Metadata/`) and a folder package (with `Index.zip`, `Data/`, `Metadata/`,
  preview JPEGs). Media sits in `Data/` with names like `name-12345.png`, plus small
  thumbnail copies named `name-small-12346.png`. Some media files have no file
  extension at all (example: `Data/Hu2`, 120 MB).
- More than half of the decks are cloud-only placeholders (Google Drive). Reading
  one makes macOS download it first.
- About 9,000 PDFs, 35 GB. 87 are over 50 MB. The big ones are slide exports,
  theses with figures, and scanned books.

## 4. Goals

1. Drop one or many PDF, Keynote (.key) or PowerPoint (.pptx) files on a window
   and get a smaller copy of each.
2. Big savings on picture-heavy and movie-heavy files. Target at the default
   setting: at least 50 percent smaller on movie-heavy decks.
3. High quality. At the default setting a viewer should not see a difference
   on a laptop screen or a projector at full screen.
4. The copy stays a normal, editable Keynote, PowerPoint or PDF file.
5. Text, charts, vector drawings, animations, builds, notes and movie trim
   settings are left exactly as they are.
6. Three strengths: Gentle, Balanced (default), Strong. Since version 1.4 a fourth,
   Smallest, that accepts loss you can see (section 19).
7. The app lives in /Applications and works without anything else installed.

## 5. Non-goals (not in this version)

- Windows, or sharing the app with other people (no Apple notarization).
- A "must fit under X MB" setting.
- Removing cropped-away picture areas, unused slide layouts, hidden slides or notes.
- Word, Excel, Pages, Numbers, old .ppt files.
- Scanning the disk or the cloud for files on its own.
- A Finder right-click action.
- A side-by-side before and after viewer inside the app.
- Smart per-picture sizing for Keynote (see 8.2).
- Replacing originals to free up space. If this is added later, it needs gentler
  defaults, stricter checks, and file dates and Finder tags kept on the copy.

## 6. Anti-goals (these would make it a failure even if it "works")

- The original file is changed, moved or deleted. Never. The app only reads it.
- A result that opens with a repair prompt, missing media, broken animations
  or changed movie timing.
- Visible damage at Balanced: blocky dark areas, banding, soft fine structures
  in microscopy pictures, smeared movie detail.
- A "smaller" copy that is actually bigger, or barely smaller.
- Running the app again on its own output and making the quality worse each time.
- Sending any file content over the network. The app never goes online.

## 7. What Stefan sees

One window.

```
┌────────────────────────────────────────────────────┐
│  Slim                                              │
│                                                    │
│        Drop PDF, Keynote or PowerPoint files here  │
│                                                    │
│  Strength:   Gentle   [Balanced]   Strong          │
│                                                    │
│  MagNet_P5-2024.key     924 MB → 210 MB    -77 %   │
│  Z02_SU2.pptx           working, movie 3 of 6      │
│  ▓▓▓▓▓▓▓▓▓▓░░░░░░░░                                │
│  paper.pdf              already small, no copy     │
│                                                    │
│  [Show in Finder]                        [Stop]    │
└────────────────────────────────────────────────────┘
```

(The numbers in the sketch are made up.)

- Files can also be dropped on the Dock icon.
- Files are handled one at a time, in the order dropped.
- The copy is saved next to the original as `<name>-small.<ext>`. If that name is
  taken, `<name>-small 2.<ext>`, and so on. If the folder cannot be written to,
  the app asks where to save.
- Each finished row shows old size, new size and percent saved. Clicking a row
  shows a short plain-language report: how many pictures and movies were made
  smaller, how much each group saved, and what was left alone and why.
- "Already small": if the whole file would shrink by less than 5 percent, or by
  less than 100 KB, no copy is written and the row says so.
- Stop cancels the current file and leaves no half-written copy behind.
- Errors are one plain sentence per file (for example "This PDF is locked with a
  password"). The original is untouched in every error case.
- Cloud-only files: the app lets macOS download the file and shows
  "Downloading from the cloud" on that row. Stop cancels this too.
- Before starting a file the app checks for free disk space of about three times
  the file's size. If there is not enough, it says so and does not start.
- The copy is saved next to the original even inside Google Drive or FAUbox, so
  it syncs like any other file there.

## 8. How it works

Common steps for every file:

1. Copy nothing in place. Unpack or read the original into a private temp folder
   on the local disk.
2. Find the pictures and movies inside.
3. Shrink each one under the rules in section 9.
4. Rebuild the file.
5. Check the rebuilt file (section 10). Only then move it next to the original.

### 8.1 PowerPoint (.pptx)

A .pptx is a zip of XML files plus `ppt/media/`.

- Read the slide, layout and master XML and their relationship files to learn,
  for each picture, how large it is shown on the slide and how it is cropped.
  Needed pixels = shown size in inches × the level's pixels per inch, corrected
  for cropping, taking the largest use if a picture is used more than once.
  If the shown size cannot be worked out (for example nested group transforms),
  fall back to a cap based on the slide size.
- Pictures:
  - JPEG: downscale if larger than needed, re-encode under the quality guard.
  - PNG and TIFF with real transparency: stay PNG, downscaled, lossless.
  - PNG and TIFF without transparency: try JPEG under the quality guard. Use the
    JPEG only if the guard passes and it is at least 30 percent smaller than the
    best lossless PNG. Otherwise keep lossless PNG. This keeps flat graphics
    and screenshots crisp and turns photo-like microscopy pictures into JPEG.
  - A change of file type updates the relationship files and `[Content_Types].xml`.
  - Left untouched: EMF, WMF, SVG, embedded PDF, GIF, JPEG XR (.wdp), audio.
- Movies: re-encode to H.264 in .mp4 with AAC sound, so the deck still plays on
  Windows PowerPoint. Old formats (AVI, WMV, MPG, MOV) also become .mp4, and the
  references are updated. Poster pictures and trim settings stay as they are.
- Movies are also scaled to the frame they play in on the slide, at the level's
  pixels per inch, but never below 640 pixels on the long side and never up.
  A movie set to play full screen counts as the whole slide. (Added while
  building: at full size the four H.264 clips of the first real deck could not
  be made smaller at all. See section 15.)

### 8.2 Keynote (.key)

Apple does not document this format, so version 1 is deliberately careful.

- Rule for version 1: every file inside keeps its exact name and its file type.
  Only the bytes of media files in `Data/` change. In `Index/` only one thing is
  edited: the checksum that `Index/Metadata.iwa` keeps for each media file is
  replaced by the checksum of the new bytes (test S1 showed Keynote works
  without this, but warns less and saves cleanly with it). A media file whose
  checksum is not found exactly once in that list is left alone.
- Media files are recognised by their content, not their extension.
- Pictures are sized by how large the deck shows them, read from the deck's index
  (section 17, added 2026-12-15). A picture whose uses cannot all be found with
  certainty gets a cap on its longest side instead, as in version 1:
  - JPEG: downscale, re-encode under the quality guard.
  - PNG: stays PNG, downscale, lossless re-encode.
  - TIFF: stays TIFF, downscale, rewritten with lossless compression.
  - The `-small-` thumbnail copies, HEIC, GIF, PDF, SVG and audio are left alone.
- Movies: re-encode to H.264 with AAC sound, keeping the same container type and
  file name. Only movies in .mov, .mp4 and .m4v containers are touched. Movies
  with transparency and HDR movies are left alone. (The approved design said
  HEVC. Test S2 found H.264 gave the better quality for the size on his clips
  at these settings. See section 15.)
- Both physical forms are supported: single zip file and folder package. The
  rebuilt file mirrors the original's layout, entry order and zip storage method.
- Done on 2026-12-15 (section 17): the `.iwa` files are read to learn each picture's
  and movie's shown size. They are still never rewritten, apart from the checksums.
- Later improvement, still open: allow PNG or TIFF to become JPEG.

### 8.3 PDF

- Only the pictures inside the PDF are touched. Page content, text, fonts, links,
  bookmarks and form fields are not rebuilt.
- Pictures above the level's resolution are downsampled, and re-compressed.
  Slim does this itself, one picture at a time, under the same quality guard
  as for decks: MuPDF only reads the pictures out and writes the new ones back.
  (The approved design used MuPDF's own picture shrinking. Test S3 found it
  unsafe: it has no quality check and damaged some pictures. See section 15.)
- Only plain 8-bit grey or RGB pictures are candidates. Masks, indexed, CMYK,
  spot-colour and JPEG 2000 pictures are left alone.
- A see-through picture (colour plus a mask) is re-made together with its mask,
  so that nothing the mask hides can leak into what shows. See section 18.
- Then a lossless tidy-up: drop unused objects, merge duplicates, compress streams.
- Skipped with a clear message: password-locked PDFs and digitally signed PDFs
  (changing a signed PDF breaks its signature).
- Mostly-text PDFs will usually come out as "already small".
- On top of the per-picture guard there is a whole-file safety net: every page
  that shows a changed picture, plus a spread over the file, is rendered from
  the original and from the copy and compared. The pictures of a page that
  fails go back to their originals, and the rest of the copy stays small.
  (Until version 1.2 the whole file was redone one step gentler, once, and
  after a second failure no copy was written. See section 18.)
- A picture is replaced only when the new one is at least 10 percent smaller.
  A JPEG that keeps its pixels must come out a quarter smaller.
- The copy gets a small hidden note in its document info that says Slim made it
  and at which level. A PDF carrying that note is reported as "already small"
  and is not processed again. This stops repeated runs from degrading a PDF.

## 9. Strength levels and the quality guard

Starting values. The builder tunes them on Stefan's real files during the
feasibility tests, and reports the final numbers.

| | Gentle | Balanced (default) | Strong | Smallest (since 1.4) |
|---|---|---|---|---|
| PowerPoint pictures: pixels per inch as shown | 300 | 220 | 150 | 110 |
| Keynote pictures: longest side cap, pixels | 3840 | 2880 | 1920 | 1440 |
| PDF pictures: downsample above → to, ppi | 450 → 300 | 300 → 200 | 225 → 150 | 165 → 110 |
| Movie longest side cap, pixels | keep | 1920 | 1280 | 960 |
| Movie quality (lower number is better): H.264 | 18 | 21 | 24 | 27 |
| Guard strictness | strictest | strict | moderate | loose |

The first three levels keep a file looking the same. Smallest accepts loss that can be
seen. Section 19 says what it is for and where its limits are.

Rules that apply at every level:

- Never upscale. Never change frame rate, duration or picture proportions.
- **Quality guard for pictures.** After a lossy re-encode, the new picture is
  compared with a reference (the original, downscaled the same way). The
  comparison must judge the worst regions, not only the average, because in
  fluorescence pictures a mostly black background makes any average look
  perfect while the bright structures are damaged. If the picture fails, quality
  is raised and it is tried again, a few times at most. If it still fails, the
  original bytes are kept.
- **Quality guard for movies.** The same idea on sampled frames. One retry at
  higher quality, then keep the original. Since 2026-12-15 there is one more, finer
  retry when the second try failed the check at no more than half the original's
  size (section 17.7). The check itself is unchanged.
- **Skip rule.** A picture or movie is replaced only if the new version is at
  least 10 percent smaller. Otherwise its original bytes are kept. This also
  stops repeated runs from degrading a file that was already shrunk.
- 16-bit pictures may become 8-bit, since slides are shown at 8-bit. Colour
  profiles and greyscale are preserved.

The exact similarity measure, thresholds and encoder speed settings are left to
the builder, within the rules above.

## 10. Safety checks before a copy is handed over

- The original is opened read-only and never written to.
- PowerPoint: the rebuilt zip is intact, every XML file parses, every
  relationship points to a file that exists, every file type is declared.
- Keynote: the rebuilt file has exactly the same list of names as the original.
- PDF: opens, same page count, same page sizes.
- All: the new file is smaller than the original.
- If any check fails, the copy is deleted and the row shows an error.

## 11. Engines and packaging

- Pictures: Apple's built-in picture tools, inside the app.
- Movies: ffmpeg and ffprobe, packed inside the app. Chosen because they read
  every movie type in his decks, including AVI.
- PDF: MuPDF's `mutool`, packed inside the app, driven by two small scripts
  that live in Slim: one reads the pictures out with their shown size, one
  writes the new pictures back and tidies the file. Chosen over Ghostscript
  because Ghostscript rebuilds whole pages (fonts, transparency and links can
  change), while MuPDF can touch only the pictures. MuPDF's own `clean`
  picture options were tried first and dropped (section 15).
- Both engines are installed with Homebrew at build time, then copied into the
  app together with the libraries they need, with library paths rewritten so the
  installed app does not depend on Homebrew at run time. This needs Stefan's OK
  to install them (asked together with approval of this design).
- App: Swift and SwiftUI. Three parts: a core library with all the logic, a small
  command-line tool (for testing and for Claude to run on real files), and the
  window app. Built with Swift Package Manager plus a build script that
  assembles `Slim.app`, signs it locally and copies it to /Applications.
- Not sandboxed (it must run the packed engines and write next to any original).
- Project folder: `~/claude/slim/`, with its own git repository. This folder is
  not inside a cloud-synced folder.
- Licences: ffmpeg (with x264, x265) is GPL and MuPDF is AGPL. Fine for private
  use on Stefan's Mac. Must be looked at again before the app is given to anyone.

## 12. Risks, and the tests that retire them first

These four short feasibility tests come before the real build. Each uses copies
of Stefan's real files.

- **S1. Can Keynote media be replaced inside the file?** Take a copy of a real
  deck, replace one JPEG, one PNG, one TIFF and one movie with re-encoded bytes
  under the same names, open it in Keynote. Pass means: no warning, media shows
  and plays, and the deck survives a Save in Keynote. Tested on both physical forms.
  - If plain replacement fails, try patching the stored checksums in
    `Index/Metadata.iwa` (a same-length byte replacement).
  - If that also fails, stop and tell Stefan. Keynote support would then be
    dropped from version 1, and that is his decision to make.
- **S2. Which movie encoder?** Compare software and hardware encoders on three
  real clips for size, similarity and time. Pick per level.
- **S3. Does the PDF engine hold up?** Run it on real PDFs. Check that text is
  still selectable, links still work, pages look the same, and decide whether
  lossless pictures may become JPEG.
- **S4. Can the engines be packed inside the app?** Verify the packed copies run
  with no library loaded from Homebrew. If this proves too brittle, stop and ask
  Stefan, because it changes the "nothing else to install" promise.

## 13. Testing and acceptance

- Automated tests for the logic (size maths, reference rewriting, naming, skip
  rule, guard decisions) on small made-up files created by the tests themselves.
  None of Stefan's files go into the repository.
- Real-file test set, copied into a private, git-ignored folder in the project.
  All are already downloaded on this Mac:
  - Keynote, single file: `MagNet_P5-2024_Uderhardt.key` (924 MB)
  - Keynote, package: `2023-01_MolMed-Seminar.key` (902 MB)
  - PowerPoint: `Z02_SU2.pptx` (349 MB, mp4 and mov)
  - PowerPoint with AVI: `A9 Projektvortrag.pptx` (319 MB)
  - PDF, slide export: `2021-09_PANDORA_B5.pdf` (99 MB)
  - PDF, slide export: `2024-10_DGVS.pdf` (82 MB)
  - PDF, text only: any small paper, to prove the "already small" path
- Slide-by-slide check: Keynote and PowerPoint themselves export every slide of
  the original and of the copy as pictures, and the two sets are compared. This
  needs a one-time macOS permission click from Stefan to let the test control
  Keynote and PowerPoint.
- If quality and the size targets clash, quality wins. The tests tune for a
  fixed quality and report the saving that results. A missed size target is
  reported to Stefan honestly and is not fixed by lowering quality.
- Done means:
  1. Balanced makes the four test decks at least 50 percent smaller.
  2. Each copy opens in its own app with no warning, and all movies play.
  3. The slide-by-slide check finds no visible difference at Balanced.
  4. Slide-export PDFs shrink by at least 30 percent with text still selectable.
  5. Running the app on its own output reports "already small".
  6. Stefan flips through two shrunk decks and one PDF on his own screen and
     says the quality is good. His eyes are the final gate.

## 14. Who decided what

Decided by Stefan:
- Just for him, on this Mac.
- Option 1: a real Mac app with proven engines packed inside.
- The small copies are for sending and sharing. He keeps his originals.

Claude's calls, shown to Stefan and not objected to:
- Many files can be dropped at once.
- PowerPoint movies stay Windows-playable (H.264). Keynote movies use HEVC.
- No "fit under X MB" setting in version 1.

Claude's calls, new in this document:
- The name "Slim".
- Copies are named `<name>-small` and saved next to the original.
- Balanced is the default. The starting numbers in section 9.
- The quality guard and the 10 percent skip rule.
- Keynote version 1 keeps every file name and type (section 8.2).
- MuPDF for PDFs, ffmpeg for movies, Apple tools for pictures.
- The four feasibility tests come first, with the stop points named in section 12.
- The test set in section 13.
- Quality wins over the size targets when they clash.
- PDFs get a whole-file quality check and a "made by Slim" note, not the
  per-picture guard.
- Cloud-only files are downloaded by macOS, after a free-space check. Copies are
  saved next to the original even in synced folders.

Left to the builder:
- Similarity measure and thresholds, encoder choice and speed settings.
- Zip handling, code layout inside the three parts, the look of the window
  beyond the sketch in section 7.
- Final tuned numbers for the three levels, reported to Stefan.

## 15. What changed while building (2026-12-11)

These differ from the design Stefan approved. Each was decided by Claude while
building, for the reason given, and is reported to Stefan.

- **Keynote movies use H.264, not HEVC.** On his clips H.264 kept more detail
  for the size at the chosen settings, and every Apple and Windows player reads it.
- **PowerPoint movies are scaled to the size they are shown at** (never below
  640 pixels, never up). Without this the first real deck shrank by 34 percent
  only; with it, by 83 percent. Cost: someone who enlarges a movie far beyond
  its slide frame sees it softer than the original.
- **PDF pictures are shrunk by Slim itself, one at a time, under the quality
  guard.** MuPDF's built-in picture shrinking has no quality check.
- **Keynote checksums are always patched** (section 8.2).
- **A copy must save at least 5 percent and at least 100 KB.**
- **Keynote decks miss the 50 percent goal.** The two real decks shrink by
  38 percent at Balanced. PowerPoint decks reach 83 and 92 percent because
  Slim knows how large each picture and movie is shown; for Keynote it does
  not (section 8.2, "later improvement"). Quality was not lowered to close
  the gap.
- Small additions to the window: clicking the drop zone opens a file picker,
  the Mac stays awake while files are under way, quitting stops a running job
  cleanly first.

### After the independent review (2026-12-15)

Stefan checked three original and copy pairs by eye on 2026-12-15 and said the
quality looks good. A fresh reviewer then read the whole code. These changes
came out of that review. Measurements are in `docs/findings.md`.

- **A movie is only kept if Apple's reader draws it like the original.** After
  the similarity score, three frames of the original and of the copy are drawn
  the way Keynote, PowerPoint and QuickTime draw them, and compared. A copy
  that differs is dropped and the movie stays as it is.
- **Movie colour labels.** An HD movie without colour labels gets HD labels, so
  a smaller copy is not mistaken for standard definition. A movie stored as raw
  RGB gets the sRGB brightness curve. Before, the raw time-lapse in the A9 deck
  came out visibly brighter in its mid-tones.
- **Left alone, on purpose:** movies with transparency (also Apple's HEVC kind,
  which the first version missed) and interlaced movies.
- **A cropped movie is sized by what its frame shows.** If a slide shows half of
  a movie, the copy keeps twice the frame's width. The same holds for pictures
  drawn beyond their frame.
- **Stop and Quit no longer wait for a cloud download or a large folder-deck
  copy.** Files that are not on this Mac are fetched first, in a way Slim can
  walk away from. A failed download has its own message. The final save of the
  finished copy still cannot be interrupted.

## 16. Every call Claude made on Stefan's behalf

This is the complete list, in plain words. Each line says what was decided, why,
and what it costs if the call was wrong. Lines marked (review) come from the
independent review on 2026-12-15 and the fix pass after it.

### 16.1 Things you can notice in a copy

- **Keynote movies use H.264, not the newer HEVC.** On your clips HEVC was not
  smaller at the same quality, and H.264 plays everywhere. Cost: somewhat larger
  Keynote movies when a clip is very clean.
- **PowerPoint movies are scaled to the frame they play in**, never below 640
  pixels on the long side, never up, and only when that saves more than 10
  percent of the side. A movie set to play full screen keeps the whole slide.
  Without this the first real deck shrank by 34 percent only. Cost: a movie
  enlarged far beyond its frame looks softer than the original. (review: the
  reviewer called this risky; it stays, now with crop counted in and colours
  guarded.)
- **Keynote pictures are capped on the long side** (3840, 2880 or 1920 pixels by
  level), and Keynote movies at the level's cap, because Slim cannot see how
  large they are shown. Cost: a picture zoomed far in looks softer. (review)
- **Keynote decks shrink by about 38 percent, not 50.** No setting was lowered to
  close the gap, because quality wins. Cost: modest savings until Slim learns to
  read the slide layout.
- **A copy is only made if it saves at least 5 percent and at least 100 KB.**
  Cost: a small file that could have lost a few KB is called "already small".
- **A movie with an odd pixel count on one side loses up to one pixel there**
  (seen: 878x871 became 878x870). The movie format needs even sizes. Cost: the
  picture is squeezed by about 0.1 percent. (review)
- **Frames a movie holds but hides are not kept.** Three of your movies are
  trimmed clips (66 frames stored, 65 shown, and similar). The copy holds what a
  player shows. Cost: un-trimming the copy in an editor brings nothing back.
  (review)
- **Subtitles, extra sound tracks and other extra tracks of a movie are not
  carried into a re-encoded movie.** Only the first sound track is kept. Rare in
  slide decks. Cost: a movie with subtitles loses them in the copy. (review)
- **Stop stops the file under way and marks every waiting file "stopped".**
  Cost: you drop the remaining files again.
- **Small additions to the window:** clicking the drop zone opens a file picker,
  the Mac stays awake while files are under way, quitting stops a running job
  cleanly first, a folder picked after "cannot save here" is remembered until
  the app quits, a waiting row says "waiting", the row counts "picture 1 of 26".
- **Sizes read like Finder** ("3 GB", "8 MB", no ".0").
- **Two new messages:** "Save it again in Keynote" for very old Keynote files, and
  "This file is in the cloud and could not be downloaded" (review).

### 16.2 Protections that were added

- **Each shrunk picture is scored on red, green and blue separately**, and the
  worst channel counts. A brightness-only score missed colour damage in a
  false-colour picture. Cost: slightly larger files.
- **The score ignores brightness shifts of up to 2 of 255 steps.** The plain
  score would have blocked every dark microscopy picture over an invisible
  change of the black background. Cost: a uniform tint under 2 steps goes unseen.
- **Pictures shown at under 110 pixels per inch get the gentle limits at every
  level**, in PDFs and in PowerPoint. Magnified pictures show damage first.
  Cost: slightly larger files.
- **JPEGs are tried with halved colour detail first, then with full colour
  detail.** Full detail uses two Apple settings that are not documented; a test
  watches them. Cost: if Apple removes them, the test fails and the guard still
  protects quality.
- **Conservative picture rules:** a JPEG that is not made smaller in pixels is
  only re-saved when it is wastefully large; a size cut under 10 percent is
  skipped; pictures with a sideways tag are sized for both readings; cut-off
  picture files are left alone.
- **PDF pictures are shrunk by Slim itself, one by one, under the guard.** The
  engine's own method sized a reused picture by one of its uses and broke a
  zoomed picture. Cost: more code.
- **A whole-page check runs on every PDF** (average at least 0.96, worst spot at
  least 0.80; your files scored 0.997 / 0.928 and 0.998 / 0.970). Cost: a page
  that changed a little more than intended passes. Since version 1.3 a failing
  page gets its own pictures back instead of the whole file being redone a step
  gentler (section 18).
- **A movie Slim made is marked and never re-encoded again**, and a PDF Slim made
  carries a note. This prevents quality loss from repeated runs.
- **Keynote's checksum for every replaced picture and movie is updated.** Keynote
  knows its media by checksum. A file whose checksum is not found exactly once
  is left untouched.
- **A movie is only kept if Apple's reader draws it like the original**
  (review). Limits: 8 of 255 steps in one spot, 3 steps for a whole brightness
  range. Cost: a good copy could be refused and the movie stays large. None of
  your 35 movies was refused.
- **Movie colour labels are set where they were missing** (review). The rule
  Apple uses to guess was measured on this Mac. Cost: on another macOS version
  the guess could differ; then the check above refuses the copy.
- **Cropped movies and pictures drawn beyond their frame are sized by what is
  really shown** (review). A picture drawn smaller than its frame keeps the
  frame's size. Cost: such pictures stay slightly larger than needed.
- **PowerPoint files are checked before and after**, and only problems Slim
  introduced stop the job. Cost: a deck that was already broken stays broken in
  the copy.
- **The save folder is checked before any work.** The copy arrives under a hidden
  name and gets its real name only when it is whole.

### 16.3 Left alone on purpose

- HDR movies. Converting them washes out the colours. Cost: they stay large.
- Movies with transparency, including Apple's HEVC kind (review).
- Interlaced movies, such as old camcorder footage (review). Scaling smears
  their half-pictures together. Cost: they stay large.
- Movies whose own colour labels Apple's reader ignores are not relabelled; the
  drawn-colour check decides (review). Cost: such a movie may stay large.
- Keynote movies in containers other than mov, mp4 and m4v, because name and
  type inside a Keynote file must not change.
- PDF pictures that are masks, indexed, CMYK, Lab, spot colour or JPEG 2000, and
  pictures no page draws. Cost: some savings are left on the table. Among
  see-through pictures: those whose colour is already mixed with a backdrop,
  those that use one colour to mean "see-through", and those whose mask reads
  its numbers the other way round (section 18).
- Unreadable movies and failed encodes: the original movie stays in the copy.
- Password-locked files of all three kinds, and digitally signed PDFs.

### 16.4 Checks done differently, or not done

- **PowerPoint's own slide export was not run.** macOS asks a permission question
  that only you may answer. PowerPoint opened both copies without a repair
  prompt, and the slides were compared through Keynote's import. Cost: a
  difference only PowerPoint's own drawing shows stays unseen. (review: the
  reviewer disagreed; it stays open until you allow that permission.)
- **Keynote decks were also compared as full-quality PDF exports**, because the
  slide pictures were a weak check. An extra check, no cost.
- **The second test run (2026-12-15) did not reopen the copies in Keynote and
  PowerPoint** or repeat the slide comparison. Only movie data changed since the
  first run. Cost: a problem that only shows inside the apps stays unseen until
  you open a copy. (review)
- **Movie colours are checked against Apple's reader only**, not PowerPoint on
  Windows. No Windows machine here. Cost: slightly different movie colours on
  Windows. (review)
- **A movie Apple's reader cannot open at all** (and that is not raw RGB) skips
  the drawn-colour check. Cost: a colour shift there would go unnoticed.
  (review)
- **The drawn-colour check looks up to two frames either side in the copy** and
  three in the original, because real movies had uneven timing. Cost: a
  difference in single frames could be missed. (review)
- **Cloud behaviour was tested with stand-in files**, not with a real cloud-only
  file from Google Drive or FAUbox. Cost: the download notice or the quick Stop
  may not work on real cloud files. (review)
- **A cloud file is recognised as "has a size, takes no space on disk"** and is
  read once before the work starts. Cost: a file that is only partly on this
  Mac is not noticed, and Stop waits for it. (review)
- **Keynote's own record of a picture's pixel size is not updated.** Keynote
  opened and exported both real decks with matching slides. Cost: a later
  Keynote version could draw a changed picture wrongly. (review)
- **PDFs are cleaned with the engine's merging of identical parts.** Text, links
  and fonts matched on both real PDFs. Cost: an unusual PDF with forms or
  scripts could behave differently. (review)
- **Re-saved JPEGs are the progressive kind.** Cost: a very old print system may
  refuse a PDF that holds them. (review)

### 16.5 Limits to know

- **Stop walks away from a download or folder copy**; the read ends by itself in
  the background. Cost: the cloud service may finish that download anyway.
  (review)
- **The final save of a finished copy cannot be stopped.** A half-saved copy
  would be worse. Cost: Stop waits for the save on another disk. (review)
- **A force-quit or power loss can leave a hidden ".slim-….partial" file** next to
  the original and a work folder in the system's temp folder. (review)
- **The app is signed for this Mac only.** It does not open on another Mac
  without extra steps. (review)
- **The packed engines carry licences** (ffmpeg with x264: GPL; MuPDF: AGPL). Fine
  for your own use. Passing the app on to others would need those licences to
  be met. (review)
- **Reading the Keynote slide layout is not part of this version.** It is its own
  build with its own tests. (review)

### 16.6 Technical calls with no effect on you

- Work happened on its own branch in the project folder, and Claude carried out
  the plan itself with one independent review at the end.
- The finished work was moved onto the project's main line on 2026-12-15, after
  you said the quality looks good, as announced beforehand. Nothing was sent
  anywhere: the project has no online copy. Cost if wrong: none, it can be undone.
- Tests use Swift Testing, because this Mac has no XCTest without accepting
  Xcode's licence with your password.
- Slim has its own zip reader and writer, to keep order, dates and very large
  files exact. Six redundant fields Keynote writes are not mirrored.
- Movie settings are one quality number per level (18, 21, 24).
- Several function shapes differ from the plan (output folder for movies, stop
  checks in the zip code, extra arguments for Keynote rebuilding, the window's
  model takes its helpers as arguments, the command-line logic sits in the core
  so it can be tested).
- PowerPoint: a "grow" animation enlarges the needed size; tiled fills and media
  nobody references count as slide-sized; links inside the file are edited as
  text and never rewritten.
- PDF: a replaced picture is stored directly and only its size and packing
  entries change; the two engine scripts live inside the program.
- The app's id is local.slim.app. The build script only ever replaces an older
  Slim in Applications.

### 16.7 Small findings left for later

None of these was fixed. Each is minor in effect.

- One half of an "or" check in a window test can never be true.
- Problems with the temp folder are reported as "could not be saved in this
  folder".
- Free disk space is only checked on the temp disk, and PDFs write full-size
  work pictures there.
- One PDF check treats an unreadable answer as "yes".
- A PDF that opens freely but restricts editing is reported as password-locked.
- A very old single-file Keynote deck is reported as damaged, not as "save it
  again in Keynote".
- Keynote movies in other containers are skipped without a note; an .m4a sound
  file is taken for a movie and then skipped.
- Helper threads are not cleaned up if a helper program fails to start.
- The movie score file lives in the system temp folder under a path that is not
  escaped for ffmpeg.
- Sound that is not AAC is re-encoded at 128k.
- No automatic length and frame check after a movie is re-encoded (done by hand
  on the real files).
- No check for zip entries whose names differ only in upper and lower case.
- A PNG's rotation note is not carried over; many large pictures decoded at once
  use much memory.
- Found on 2026-12-15 (Keynote layout run): a movie whose frames are not evenly
  spaced in time gets evenly spaced frames in the copy. Seen on one real movie
  (73 frames, the first ones 1/30 s apart and the rest 1/20 s): the copy is 0.08 s
  longer (3.56 s to 3.63 s). Same frames, same order, not visible, but it bends the
  rule "never change duration". ffmpeg's `-enc_time_base demux` keeps the original
  times exactly on that movie. Not changed here, because it alters every movie Slim
  writes and the PowerPoint test decks were not at hand to check it against.
- The same file dropped twice makes two copies; a tiny saving can read
  "saved 0 KB".
- A leftover ".partial" file after a force-quit is never cleaned up.
- A compiled Python cache file from the feasibility tests is in the repository.

## 17. Keynote layout: sizing pictures and movies by how large they are shown (2026-12-15)

Status: merged into `main` and in the installed app as version 1.2 since 2026-12-15, on
Stefan's OK. Built on branch `keynote-layout`. Feasibility test S5 passed (`docs/findings.md`, "S5"); the result on the
real decks is in `docs/findings.md`, "Third acceptance run". This replaces "no per-picture
shown size is known" in section 8.2.

### 17.1 Intent

Keynote decks shrank by 38 percent because Slim could only cap sizes. The goal is at
least 50 percent on the two real decks at Balanced, with no visible loss. Quality still
wins over size.

### 17.2 What is read

Slim reads every `.iwa` file in the deck's index. It never writes to them (the only
edit stays the checksum swap in `Index/Metadata.iwa`).

- Each `.iwa` file is a row of records. A record header gives an id, a type number, and
  the list of media files the record uses. So every use of a media file is known
  without understanding every record type.
- The deck's own media list ties each file name to a media id and a checksum.
- Picture and movie records (types 3005 and 3007) hold their size on the slide in
  points, and the id of their parent. Parents are groups (type 3008) and, at the top,
  a slide (type 5). Groups do not stretch what is inside them (measured in S5).
- A masked (cropped) picture stores the size of the whole picture, not of the visible
  part. That is exactly the size the file must cover.
- A "Scale" animation stores its factor. It can sit on the picture or on a group above it.
- The slide size comes from the show record (type 2).

### 17.3 The sizing rule

- Pixels per point = the level's long-side number (3840, 2880, 1920) divided by the
  slide's long side. A picture that fills the slide gets what the old cap gave it.
- Needed pixels = shown size in points x pixels per point x every Scale factor above 1
  on the picture and on the groups above it (factors multiply).
- A file used more than once gets the largest width and the largest height of its uses.
- From there the existing rules apply unchanged: never upscale, a cut under 10 percent
  is skipped, movies never go below 640 pixels on the long side and never above the
  level's movie cap, the quality guard, the drawn-colour check for movies, and the
  rule that a replacement must be at least 10 percent smaller.
- A picture shown magnified (under 110 source pixels per inch, as for PowerPoint) gets
  the gentle quality limits at every level.
- A picture zoomed in beyond the slide needs more pixels than the old cap gave it. The
  layout is the truth, so it keeps them.

### 17.4 "Cannot tell" means today's cap

A media file keeps today's behaviour (long-side cap, movie cap) unless all of this holds:

- every `.iwa` file in the index reads cleanly, there is exactly one show record with a
  slide size and exactly one media list;
- the file's name and checksum match exactly one entry of the media list;
- every record that uses the file is a picture or a movie record;
- each of those has a readable size, and its parents are groups up to a slide, with no
  loop and no missing record;
- none of those records, and no animation on them, carries a patch (a second message
  or the merge flag);
- every animation on them is understood: appear and disappear animations (they last a
  moment), move, rotate and opacity actions (no size change), and Scale (factor read).
  Any other action, or a Scale without a factor, means "cannot tell".

If the first point fails, the whole deck is handled as before.

### 17.5 Parts

- `IWAReader`: decoded `.iwa` bytes to records, plus a small schema-free protobuf reader.
- `KeynoteLayout`: records to "shown size in points" per media file, and needed pixels
  per level.
- `KeynoteHandler`: asks the layout first, falls back to the cap.
- Tests are written first, on index files the tests build themselves
  (`KeynoteLayoutTests`, `KeynoteLayoutFixture`).
- Two prints for real decks, both off unless asked for (`CalibrationTests`): what the
  layout says about every media file, and which step decides for every movie.

### 17.6 Calls made by Claude here

- Pixels per point is tied to the old cap, so nothing gets fewer pixels than a
  full-slide picture got before, relative to its size on the slide.
- Appear and disappear animations do not enlarge the need, as for PowerPoint.
- Several Scale actions on one object multiply. This can only overestimate.
- Type 5 is the only accepted top of a parent chain, because it is the only one seen.
- Keynote's record of a picture's pixel size stays untouched. S5 found that Keynote's
  own "Reduce File Size" leaves it untouched too.

### 17.7 What changed while building

- **One more, finer try for movies.** Sized to a small frame, two very grainy microscope
  movies in the MolMed deck (49 MB and 22 MB) failed the quality check at both regular
  settings, at 39 and 32 percent of their size, so they were left alone at full size.
  At the next finer setting they pass the same check at 55 and 48 percent. Rule: when
  the second try fails the check at no more than half the original's bytes, one third
  try is made, three steps finer. The check, its limits and the 10 percent rule are
  unchanged. This applies to PowerPoint movies too. Cost: one more encode for such a
  movie.
- **Not done: a slower encoder mode.** `-preset veryslow` instead of `slow` made the two
  largest MolMed movies 2 to 5 percent smaller at three times the encode time, with a
  slightly lower similarity score. That is a trade of Stefan's waiting time for about
  one percent of the deck. Left as it is.
- **Not done: anything that lowers a limit.** No quality limit, floor or cap was moved
  to reach the 50 percent goal.

### 17.8 Result and what is open

- MagNet: 52.2 percent smaller. MolMed: 49.4 percent, so 0.6 points under the goal.
  Details and every check: `docs/findings.md`, "Third acceptance run".
- MolMed is 87 percent movies. Eleven of them (130 MB) cannot be made smaller at the
  same quality: a re-encode comes out larger or fails the check.
- What a copy trades away at Balanced: pictures now carry 1.5 pixels per slide point,
  as PowerPoint copies do. A Full HD projector shows 1 pixel per point, so nothing is
  lost there. On a 4K or Retina screen a picture that had 2 or more pixels per point
  can look a touch softer next to its original. Gentle keeps 2 pixels per point.
- Decided by Stefan on 2026-12-15: MolMed stays at 49.4 percent. The encoder's slowest
  mode is not used (about one point more for three times the wait).
- Merged into `main` and installed as version 1.2 on 2026-12-15, on Stefan's OK. He
  gave it before looking at the two copies himself, so that look is still open.
- Open: the uneven frame timing noted in section 16.7.

## 18. PDFs that Slim gave up on (2026-12-16)

Status: merged into `main` and in the installed app as version 1.3 since 2026-12-16.
Evidence and measurements: `docs/findings.md`, "PDFs that Slim gave up on".

### 18.1 Intent

Stefan kept getting "This file could not be made smaller without visible loss." on PDFs
that Adobe shrinks. He asked for a way. Quality still comes first: the answer could not be
to lower the bar.

### 18.2 What was wrong

- **See-through pictures got dark rims.** A PDF stores such a picture as colour plus a
  mask. Slim resized the colour alone, so the black that sits under the hidden parts was
  mixed into the edges. The page check saw it and refused the copy. This is how slide
  exports and thesis figures are stored, so the files Stefan cares about were hit most.
- **The page check raised a false alarm.** Apple's renderer draws a JPEG that it has to
  shrink differently from a lossless picture of the same pixels.
- **Page sizes that differ by a rounding hair** made a page count as failed.
- **One failing page cost the whole file.**

### 18.3 What changed

- **See-through pictures are re-made together with their mask** (`Cutout`). Colour and
  mask are resized as one picture, each colour weighted by how much of it shows. The mask
  goes down with the picture and is stored without loss. Hidden pixels take the colour of
  the nearest pixels that show well (12 percent or more), also when a picture only becomes
  a JPEG at its own size. A pixel that shows at all keeps its own colour.
- **A JPEG of a see-through picture is judged by what shows of it.** Picture and JPEG are
  compared as they look on white and on black, and only regions where something shows take
  part. What the mask hides can neither spoil the verdict nor lift the average.
- **A hard mask** (a 1-bit stencil, as older writers store cut-outs) is read the same way.
  The stencil itself is left as it is.
- **A mask that a page also draws as a picture of its own** keeps its pixels, and is never
  re-made as an ordinary picture either.
- **A page passes when it matches in one of two drawings:** directly, or drawn twice as
  large and averaged down. Real damage shows in both. Each drawing has one quirk the other
  does not have. The limits are unchanged (average 0.96, worst spot 0.80).
- **Both files are drawn at the original's pixel size.**
- **A failing page gets its own pictures back.** The rest of the copy stays small. Only a
  page that still looks different with its own pictures is an error.
- **More pages are checked:** every page that shows a changed picture (up to 120, spread
  evenly beyond that), plus 12 spread over the file. Before: 12 pages in all.
- **A heavy JPEG is saved again at its own size** when it holds 2.5 bits per pixel or more
  and comes out a quarter smaller, under the same quality guard. Before, a JPEG was only
  touched when it got fewer pixels.

### 18.4 Calls made by Claude here

- The retry "one level gentler" is gone. It hid the real fault, and a copy marked Balanced
  could silently be a Gentle one. Cost: none known. A picture that fails the page check
  now stays as it is instead of getting a gentler try. (Changed in version 1.4, section
  19.3: a failing page steps one level gentler again, but page by page, not the whole
  file.)
- "This file could not be made smaller without visible loss." can no longer appear for a
  PDF. If every picture has to go back, the row says "already small".
- A page passes if either drawing matches. Cost: damage that only one of the two drawings
  shows would pass. None was found: dark rims, a colour cast, a mirrored, a blank and a
  blurred page fail in both.
- Hidden pixels are filled outwards from what shows, by averaging. This costs a little
  storage in lossless pictures (the old black compressed better) and saves more in JPEGs.
- A mask is stored anew only together with its picture, only when it is a plain soft mask
  of the picture's own size that no other picture uses, and only for a 10 percent gain.
- A JPEG that keeps its pixels needs a 25 percent gain, not 10. Every new save of a JPEG
  costs a little quality, so a small gain is not worth it.
- Left alone: see-through pictures whose colour is already mixed with a backdrop, those
  that use one colour to mean "see-through", and those whose mask reads its numbers the
  other way round. They are rare.
- The page check may use up to four processor cores at once.
- A pixel that shows less than 12 percent is not used as a source for the colour of hidden
  pixels, when the picture has pixels that show more. Its own colour is often off (rounding
  in the writer, or in the resize). Cost if wrong: none that shows; hidden pixels only
  matter to readers that enlarge colour and mask separately.
- An entry under `/Mask` that is not a 1-bit stencil is not understood, so that picture is
  left alone.
- `SlimError.qualityNotMet` and `Level.gentler` are removed. Nothing used them any more.
  (`Level.gentler` is back in version 1.4 for the page-by-page step, section 19.3.)

### 18.4a What the independent review found

A second reader went through the change before it was installed. Two real faults, both
fixed with a test that failed first:

- **A bright rim inside hard edges.** The weighted resize kept its sums at 16 bits with
  almost no headroom. Next to a hard edge the resize overshoots by a few percent, the mask
  sum was cut off at the top and the colour came back up to 12 of 255 too bright. The sums
  now use half the range.
- **A mask that a page draws itself** could be resized for the picture it masks, and then
  showed blurred where the page draws it.

It also found a test that passed with its feature removed (the pages it used were in the
even spread anyway). That test and the 120-page limit were then checked by breaking the
code on purpose: both fail when they should.

Fixing the first fault uncovered a third: the JPEG check scored the hidden part of a
see-through picture too. Noise in pixels that barely show could then refuse a JPEG nobody
could tell from the original. That is what "judged by what shows" above settles.

### 18.5 Result on Stefan's PDFs

The 66 PDFs in his Desktop and Downloads folders at Balanced, before and after:

| outcome | version 1.2 | version 1.3 |
|---|---|---|
| "could not be made smaller without visible loss" | 2 | 0 |
| smaller copy | 16 | 19 |
| "already small" | 47 | 46 |
| digitally signed, left alone | 1 | 1 |

The files whose result changed:

| file | version 1.2 | version 1.3 |
|---|---|---|
| a thesis, 137 pages, 35 MB | gave up | 13 MB, 63 percent smaller |
| a slide export, 15 MB | gave up | 4.4 MB, 71 percent smaller |
| the same slides, exported once more, 15 MB | 8.8 MB, 43 percent smaller | 5.0 MB, 68 percent smaller |
| a journal paper from 2001, 2.9 MB | already small | 1.6 MB, 46 percent smaller |
| a form, 688 KB | 502 KB | 472 KB |
| a poster, 5 MB | 4.1 MB | 4.1 MB (183 bytes less) |

No file came out larger than before and none lost its copy. The other 60 files give the
same result as before, to the byte. These are the numbers of the final code, after the
review fixes (section 18.4a); those fixes moved five copies by 1.4 percent at most and
changed no outcome. In the slide export 17 of 22 pictures got smaller and every page
passes the page check on the first try (worst spot 0.97 or better). In the thesis 31 of
33 pictures got smaller and none of the 39 checked pages failed. The page that had dark
rims, and a page of plots in the thesis, were looked at next to their originals at high
zoom: no dark rim, no bright rim, softer lettering as fewer pixels must give.

Tests: 343 pass (316 before this work).

### 18.6 What is open

- **Files that are already tightly packed stay "already small".** A talk exported from
  PowerPoint holds JPEGs at about 1 bit per pixel. Nothing can be taken out of those
  without visible loss. Adobe's "Reduce File Size" takes it out anyway. A fourth level
  that accepts visible loss would do the same. Stefan has to want that. (He said yes on
  2026-12-16: section 19.)
- **Four-ink (CMYK) and palette pictures** are still left alone. They fill a grant
  proposal and a product brochure among his files.
- **Stefan's own look at a copy** of the two files that used to fail.

## 19. A fourth level, Smallest, and Strong made stronger again (2026-12-16)

Status: in the installed app as version 1.4 since 2026-12-16. Saved to the project
history the same day, after Stefan said to.
Evidence and measurements: `docs/findings.md`, "A fourth level".

### 19.1 Intent

Version 1.3 left one thing open (section 18.6): a file that is already tightly packed
stays "already small", because nothing can be taken out of it without loss that shows.
Stefan was asked: "Do you want a fourth level that accepts some visible loss?" He said:
"Yes, add it". The offer he said yes to: a level he picks himself, for files like his talk
export from PowerPoint. Balanced stays the default, so nothing gets worse unless he
chooses it.

Quality still comes first for him. So the new level is honest about what it costs, the
other three levels do not change what they promise, and nothing is ever damaged: softer is
allowed at Smallest, wrong colours, rims and broken pictures are not, at any level.

### 19.2 What Smallest does

- Pictures go down to 110 pixels per inch as shown (PowerPoint and PDF) or 1440 pixels on
  the long side (Keynote). Movies go down to 960 pixels and one quality step lower.
- JPEGs start at a lower quality (0.62) and pass a looser check (0.93 average, 0.78 worst
  spot). The check still fails a colour swap, a colour cast and scattered bright damage.
  That is tested at every level.
- In a PDF, a JPEG that keeps its pixel count is saved again when it holds 1.0 bits per
  pixel or more. The other levels only touch such a JPEG from 2.5 bits per pixel. This is
  what reaches the tightly packed talk exports.
- The app shows one line under the level picker while Smallest is chosen: "Pictures get
  softer. Tiny text inside pictures can become unreadable."
- The app starts at Balanced every time. The choice is not remembered, on purpose.

Its limit, found by looking at copies: a screenshot of a program window, stored at 400
pixels per inch, has lettering only a few pixels high. At 110 per inch that lettering can
no longer be read. A filter that spots such pictures and spares them was tried and dropped
(section 19.4). The warning line says it instead.

### 19.3 Strong was weaker than Balanced, and why

Looking at how the levels behave on Stefan's 66 PDFs showed a fault that version 1.3 had
brought in: at Strong the 66 files came to 166 MB, at Balanced to 142 MB. The stronger
level gave the larger copies.

Cause: the page check of version 1.3 has one fixed setting, tuned for Balanced. It draws a
page at 150 per inch and wants the worst spot at 0.80 or better. A Strong copy holds its
pictures at 150 per inch, so fine lettering in them is a little softer than at Balanced.
Soft and intact, but under 0.80 from that close. Those pages "failed" and got their
original pictures back, which are far larger than what Balanced makes.

What changed:

- **Each level looks at a page from its own distance.** Gentle and Balanced as before
  (150 per inch). Strong from 75 per inch, Smallest from 50. The rule of thumb: half the
  resolution the level keeps in pictures. A level that gives sharpness away is not judged
  on sharpness. The limits stay where they catch real damage: average 0.96, worst spot
  0.80 (0.78 at Smallest).
- **The larger of the two drawings is made at 300 per inch or more** at every distance,
  then averaged down. Before it was always twice the size.
- **A page that still does not pass steps one level gentler.** Its pictures are made again
  as the next gentler level makes them, and the page is then judged the way that level
  judges. Only after Gentle does a page get its own pictures back. A picture that several
  pages show follows the page that needs it gentlest. The rest of the copy stays as it is.
- **Every level climbs the same quality ladder for a JPEG,** from its own start up to
  0.95. Before, each level could raise the quality three times, so Strong stopped at 0.87
  and gave up on a picture that Balanced, starting higher, turned into a JPEG.

Together these make one promise hold that the design always implied: a stronger level
never gives a larger copy than a gentler one.

### 19.4 Calls made by Claude here

- **The numbers of Smallest** (section 9 table, and 19.2). Picked by making copies of his
  files with two sets of numbers and looking at them at high zoom. The looser set looked
  the same as the tighter one and saved more. Cost if wrong: Smallest is softer than he
  wants; the numbers sit in one table in `Level.swift`.
- **The page distances** (75 and 50 per inch). Picked so that soft but intact pages pass
  and the one real damaged copy on file, the dark rims of section 18, still fails at every
  distance. The gap is narrow at Smallest (damage 0.70, limit 0.78, soft pages 0.84 and
  up). Cost if wrong: either a damaged page slips through at Smallest, or soft pages fall
  back one level and the copy is larger than it could be.
- **No filter for pictures with tiny lettering.** Tried: scoring each picture against a
  smaller version of itself. Screenshots whose lettering becomes unreadable, thesis plots
  that stay readable and the pictures of a talk export all land in the same range of
  scores, so the score cannot tell them apart. A filter built on it would spare the wrong
  pictures. The warning line is the honest answer. Cost: he has to know his file. A manual
  full of screenshots is a job for Strong.
- **A page steps one level gentler instead of straight back to its original.** Section
  18.4 removed a gentler retry for the whole file because it hid a fault and mislabelled
  the copy. This one is per page, comes after the real faults are fixed, and the copy is
  still made at the level it is marked with on every page that passes. Cost: a copy marked
  Smallest can hold a few pages at Strong's size. That is the point.
- **Gentle and Balanced are not touched.** Same distance, same limits, same ladder steps
  as before for Balanced. On his 66 PDFs Balanced makes the same copies as version 1.3.
- **The level is not remembered between launches.** He was told Balanced stays the
  default. A remembered Smallest would break that quietly.
- **Decks get the same level without the page logic.** PowerPoint and Keynote files have
  no page check; there Smallest is simply fewer pixels and a looser guard.
- A helper draws the app's window content into a picture file without showing a window
  (`SLIM_DRAW_WINDOW=<folder> swift test --filter drawTheWindowContentWithoutShowingIt`).
  That is how the four-button picker and the warning line were checked.

### 19.4a What the independent review found

A second reader went through the change before it was installed. It found no way for a
picture to be damaged and no way for the new loop to run forever. It found four things
worth fixing, each fixed with a test that failed first:

- **The quality steps of the levels did not line up.** Strong climbs 0.72, 0.77, 0.82,
  0.87, 0.92, 0.95. Smallest started at 0.60 and so climbed 0.65 ... 0.85, 0.90, 0.95. A
  picture that is judged the same way at every level (one shown magnified) and first
  passes at 0.91 would be stored at 0.92 by Strong and at 0.95 by Smallest: the stronger
  level with the larger picture. Smallest now starts at 0.62 and shares every step with
  Strong and Balanced.
- **A gentler round read every picture of the file out again,** although it needs a few.
  On a long scan with one failing page that meant several times the run time and the disk
  space. Now only the pictures of the failing pages are read out.
- **The larger page drawing could get very large.** At Smallest it is six times the
  compared size, which for a poster page meant up to 18000 pixels a side, half a gigabyte
  a drawing. It is now held at 6000 pixels, what the check drew before this work, and
  stays at twice the compared size at least.
- **A page that shares a picture with a failing page was not looked at again** after the
  picture was made gentler. A gentler picture is closer to the original, so this could
  hardly show, but no check had drawn that page as it ends up. Every checked page that
  shows a re-made picture is now looked at again.

It also found that one test passed with its feature taken out (two pages asking for
different levels in the same round never happened in it). A test for exactly that case was
added and checked by breaking the code on purpose.

Left as it is, and known: Gentle's steps (0.90, 0.95) do not line up with Balanced's
(0.82, 0.87, 0.92, 0.95). This is as it has been since version 1.0. For a magnified
picture that first passes between 0.87 and 0.90, Balanced stores a slightly finer JPEG
than Gentle. Lining them up would change what Gentle or Balanced make today, so it was
not done here. Cost: on such a picture Balanced is a little larger than Gentle. No file of
his shows it.

### 19.5 Result on Stefan's PDFs

The 66 PDFs in his Desktop and Downloads folders, 237.0 MB together, final code:

| | Gentle | Balanced | Strong | Smallest |
|---|---|---|---|---|
| all 66 files | 203.4 MB | 141.6 MB | 117.1 MB | 87.9 MB |
| smaller copies | 12 | 19 | 25 | 31 |
| "already small" | 53 | 46 | 40 | 34 |
| digitally signed, left alone | 1 | 1 | 1 | 1 |

- No file is larger at a stronger level than at a gentler one. With version 1.3 Strong
  came to 166 MB, more than Balanced.
- Balanced makes the same copies as version 1.3. (One differs by 3 bytes at its very
  end, where a PDF keeps an ID that changes with every save.)
- The talk exported from PowerPoint (12.5 MB), which 1.3 could only call "already small":
  10.3 MB at Strong, 7.1 MB at Smallest.
- A thesis of 35.4 MB: 13.1 MB at Balanced, 8.7 MB at Strong, 5.1 MB at Smallest.
- A slide export of 15.1 MB: 4.4, 3.6 and 2.8 MB.
- Slowest file: 20 seconds (the thesis at Smallest, with one page stepping back).
- These are the numbers of the final code, after the review fixes (19.4a). Those fixes
  left Gentle, Balanced and Strong as they were and moved the Smallest copies by 5
  percent at most, 0.5 MB over all 66 files.

Decks at Smallest, one of each kind from his grant talks:

- A PowerPoint talk of 334 MB: 12 MB (Balanced: 28 MB). 18 seconds.
- A Keynote talk of 969 MB: 172 MB, 82 percent smaller (Balanced: about half). About 2
  minutes.
- Two movies of the PowerPoint copy were looked at frame by frame next to the original:
  softer, as 640 pixels instead of 2048 must be, colours the same.

Tests: 365 pass (343 before this work).

Copies were looked at next to their originals at 300 per inch (`docs/findings.md`). Strong:
slightly softer lettering in pictures. Smallest: clearly softer, plots and slides still
readable, no rims and no colour faults. The screenshots in a microscope manual are the
case the warning line is for.

### 19.6 What is open

- **Stefan's own look at a Smallest copy.** The numbers are Claude's pick (19.4).
- **Tiny lettering inside pictures at Smallest** is warned about, not prevented.
- **Four-ink (CMYK) and palette pictures, 1-bit scans** and the rare see-through pictures
  of section 18.4 are still left alone at every level.
- **A copy Slim made is never shrunk again.** To try another level, drop the original.
