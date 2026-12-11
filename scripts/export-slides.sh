#!/bin/zsh
# Export every slide of a deck as PNG pictures, using Keynote or PowerPoint itself.
# usage: export-slides.sh <deck.key|deck.pptx> <output-folder>
# The deck is opened, exported and closed without saving. Other open documents are not touched.
set -euo pipefail
deck="${1:A}"; out="${2:A}"
mkdir -p "$out"
case "${deck:l}" in
  *.key)
    # Keynote is sandboxed: only a LaunchServices open gives it access to the file.
    open -a Keynote "$deck"
    osascript - "$deck" "$out" <<'OSA'
on run argv
  set deckPath to item 1 of argv
  set outPath to item 2 of argv
  with timeout of 3600 seconds
    tell application "Keynote"
      set d to missing value
      repeat 1200 times
        repeat with doc in documents
          try
            set docPath to POSIX path of ((file of doc) as alias)
            -- a folder-style deck is reported with a trailing slash
            if docPath ends with "/" then set docPath to text 1 thru -2 of docPath
            if docPath is deckPath then set d to contents of doc
          end try
        end repeat
        if d is not missing value then exit repeat
        delay 0.5
      end repeat
      if d is missing value then error "Keynote did not open " & deckPath
      if (system attribute "SLIM_EXPORT") is "pdf" then
        -- One PDF with pictures at full quality: shows the full-size pictures, which slide images do not.
        export d to (POSIX file (outPath & "/slides.pdf")) as PDF with properties {PDF image quality:Best, skipped slides:true}
      else
        export d to (POSIX file outPath) as slide images with properties {image format:PNG, skipped slides:true}
      end if
      close d saving no
    end tell
  end timeout
end run
OSA
    ;;
  *.pptx)
    osascript - "$deck" "$out" <<'OSA'
on run argv
  set deckPath to item 1 of argv
  set outPath to item 2 of argv
  with timeout of 3600 seconds
    tell application "Microsoft PowerPoint"
      open (POSIX file deckPath)
      set p to active presentation
      save p in (POSIX file outPath) as save as PNG
      close p saving no
    end tell
  end timeout
end run
OSA
    ;;
  *) echo "unsupported deck type: $deck" >&2; exit 2 ;;
esac
echo "exported $(find "$out" -type f -name '*.png' | wc -l | tr -d ' ') slides to $out"
