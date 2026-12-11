#!/bin/zsh
# Copy ffmpeg, ffprobe and mutool, plus every non-system library they need, into Vendor/
# and rewrite the library paths so the copies no longer depend on Homebrew.
# Result: Vendor/bin/{ffmpeg,ffprobe,mutool} and Vendor/lib/*.dylib (sibling folders).
set -euo pipefail
here="${0:A:h}"; root="${here:h}"
brew_prefix="$(brew --prefix)"
out="$root/Vendor"
rm -rf "$out"; mkdir -p "$out/bin" "$out/lib"

is_system() { [[ "$1" == /usr/lib/* || "$1" == /System/* ]]; }

# Print the non-system libraries a Mach-O file links to, one per line, as written in the file.
deps_of() { otool -L "$1" | tail -n +2 | awk '{print $1}' | while read -r d; do is_system "$d" || print -r -- "$d"; done; }

# Resolve a reference (absolute, @rpath/…, @loader_path/…) made by file $2 to a real path.
resolve() {
  local ref="$1" from="$2" base="${1:t}" c
  if [[ "$ref" == /* ]]; then print -r -- "${ref:A}"; return; fi
  local -a cands=("${from:A:h}/$base" "${from:A:h}/../lib/$base" "$brew_prefix/lib/$base")
  otool -l "$from" | awk '/LC_RPATH/{f=1} f && /path /{print $2; f=0}' | while read -r rp; do
    rp="${rp/@loader_path/${from:A:h}}"; print -r -- "$rp/$base"
  done | while read -r c; do cands+=("$c"); done
  for c in $cands; do [[ -e "$c" ]] && { print -r -- "${c:A}"; return; }; done
  print -u2 "cannot resolve $ref (needed by $from)"; return 1
}

typeset -A source_of      # library base name -> real source path
typeset -a queue
for tool in ffmpeg ffprobe mutool; do
  src="$(command -v "$brew_prefix/bin/$tool")"; src="${src:A}"
  cp "$src" "$out/bin/$tool"; chmod u+w "$out/bin/$tool"
  queue+=("$src")
done

# Breadth-first walk over the dependency graph, reading the ORIGINAL files.
while (( ${#queue} )); do
  f="${queue[1]}"; queue=("${queue[@]:1}")
  for d in $(deps_of "$f"); do
    base="${d:t}"
    [[ "$base" == "${f:t}" ]] && continue            # a library's own id line
    [[ -n "${source_of[$base]:-}" ]] && continue
    real="$(resolve "$d" "$f")"
    source_of[$base]="$real"
    cp "$real" "$out/lib/$base"; chmod u+w "$out/lib/$base"
    queue+=("$real")
  done
done

# Rewrite references in the copies.
for f in "$out"/bin/* "$out"/lib/*; do
  if [[ "$f" == "$out"/lib/* ]]; then prefix="@loader_path"; install_name_tool -id "@loader_path/${f:t}" "$f" 2>/dev/null
  else prefix="@loader_path/../lib"; fi
  for d in $(deps_of "$f"); do
    base="${d:t}"
    [[ "$base" == "${f:t}" && "$f" == "$out"/lib/* ]] && continue
    install_name_tool -change "$d" "$prefix/$base" "$f" 2>/dev/null
  done
  # Drop Homebrew rpaths so nothing can be found there by accident.
  otool -l "$f" | awk '/LC_RPATH/{f=1} f && /path /{print $2; f=0}' | while read -r rp; do
    install_name_tool -delete_rpath "$rp" "$f" 2>/dev/null || true
  done
  codesign --force -s - "$f" 2>/dev/null
done

print "bundled ${#source_of} libraries, $(du -sh "$out" | cut -f1) in $out"
