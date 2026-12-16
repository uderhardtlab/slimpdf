<p align="center">
  <img src="docs/logo.png" width="160" alt="Slim logo">
</p>

<h1 align="center">Slim</h1>

<p align="center">
  A Mac app that makes much smaller copies of PDF, Keynote and PowerPoint files<br>
  while they still look the same.
</p>

---

Talks and slide exports full of microscopy pictures and movies get very large. Slim makes
a smaller copy for sending and sharing. The original file is never changed.

On two real Keynote talks of almost 1 GB each, the Balanced level makes copies that are
about half the size, with no difference seen on the slides.

## What it does

- **Pictures** are resized to what the slide or page really shows, and stored in a
  compact format. A picture is never enlarged.
- **Movies** are re-encoded as H.264 at the size they play on the slide. Length, frame
  count and sound stay the same.
- **Every change is checked.** A picture or movie is only replaced when the smaller
  version passes a similarity check against the original. If it fails, the original
  piece stays in the copy.
- **The copy is a normal file.** It opens in Keynote, PowerPoint or any PDF reader, and
  is saved next to the original with `-small` in its name.
- A file that cannot be made at least 5 percent and 100 KB smaller gets no copy. Slim
  says "already small" instead.

## Levels

| Level | Meant for | Pictures | Movies |
|---|---|---|---|
| Gentle | 4K and Retina screens | about 2 pixels per slide point, 300 ppi | original size, finest setting |
| **Balanced** (default) | projectors, mail, sharing | about 1.5 pixels per slide point, 220 ppi | up to 1920 pixels |
| Strong | small files that still look the same | about 1 pixel per slide point, 150 ppi | up to 1280 pixels |
| Smallest | files that are already tightly packed | about 0.75 pixels per slide point, 110 ppi | up to 960 pixels |

Gentle, Balanced and Strong keep a file looking the same. **Smallest accepts loss you can
see**: pictures get softer, and tiny text inside a picture (a screenshot, a scanned page)
can become unreadable. Text that is real text stays sharp at every level. Pick Smallest
yourself when a file has to get under a size limit. Balanced stays the default, and the app
goes back to it each time it starts.

In a PDF, a page that would lose too much at the chosen level keeps the pictures the next
gentler level makes, so a stronger level never gives a larger copy than a gentler one.

## What you need

- A Mac with an Apple chip and macOS 15 or newer. Slim does not run on Windows or Linux.
- Xcode or the Swift command-line tools, to build it.
- [Homebrew](https://brew.sh) with ffmpeg and MuPDF, the two engines Slim uses:

```bash
brew install ffmpeg mupdf
```

There is no ready-made download. You build the app on your own Mac.

## Build and install

```bash
git clone https://github.com/uderhardtlab/slimpdf.git
```

```bash
cd slimpdf && scripts/build-app.sh
```

The script copies the engines into the app, so the finished app no longer needs Homebrew.
It signs the app for your Mac only and puts it in `/Applications/Slim.app`. Use
`scripts/build-app.sh --no-install` to build into `dist/` without installing.

## Use

**The app.** Open Slim and drop files on its window, or drop them on its Dock icon. Pick
a level, wait, then click "Show in Finder".

**The command line.**

```bash
swift run -c release slim shrink --level balanced --out ~/Desktop/small talk.key slides.pptx paper.pdf
```

`--level` is `gentle`, `balanced`, `strong` or `smallest`. Without `--out` the copy is saved next to
the original.

## Tests

```bash
swift test
```

## Good to know

- Slim was built for one person's own files. It is shared as is, with no promise of
  support.
- Always keep your original. The copy is for sending, not for archiving.
- Password-protected files and very old Keynote files are not handled.
- Movies in unusual containers are left as they are.
- How it works and why, in detail: [docs/design.md](docs/design.md). What was measured on
  real files: [docs/findings.md](docs/findings.md).

## Licence

Slim's own code is under the [MIT licence](LICENSE).

The two engines are not part of this repository and keep their own licences:
[FFmpeg](https://ffmpeg.org/legal.html) (LGPL or GPL, depending on the build) and
[MuPDF](https://mupdf.com/licensing/) (AGPL). The build script copies them from your
Homebrew into your own app. If you pass a built app on to others, those licences apply
to it.
