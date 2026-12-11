#!/bin/zsh
# Spike S3: run mutool clean with two policies for lossless pictures and check the results.
MT=/opt/homebrew/bin/mutool; FF=/opt/homebrew/bin/ffmpeg
T=../../../testdata
common=(-gggg -z -f -i -Z --recompress-images-when=smaller)
lossy=(--color-lossy-image-subsample-method=bicubic --color-lossy-image-subsample-dpi=300,200 --color-lossy-image-recompress-method=jpeg:82
       --gray-lossy-image-subsample-method=bicubic --gray-lossy-image-subsample-dpi=300,200 --gray-lossy-image-recompress-method=jpeg:82)
keep=(--color-lossless-image-subsample-method=bicubic --color-lossless-image-subsample-dpi=300,200 --color-lossless-image-recompress-method=lossless
      --gray-lossless-image-subsample-method=bicubic --gray-lossless-image-subsample-dpi=300,200 --gray-lossless-image-recompress-method=lossless)
tojpeg=(--color-lossless-image-subsample-method=bicubic --color-lossless-image-subsample-dpi=300,200 --color-lossless-image-recompress-method=jpeg:82
        --gray-lossless-image-subsample-method=bicubic --gray-lossless-image-subsample-dpi=300,200 --gray-lossless-image-recompress-method=jpeg:82)
for f in 2021-09_PANDORA_B5 2024-10_DGVS text-only; do
  src=$T/$f.pdf
  pages=$($MT show $src trailer/Root/Pages/Count 2>/dev/null)
  $MT draw -F txt -o $f.orig.txt $src 2>/dev/null
  links0=$($MT show -g $src grep 2>/dev/null | grep -c '/Subtype */Link')
  echo "== $f: $(( $(stat -f %z $src) / 1024 )) KB, pages $pages, links $links0"
  for pol in keep tojpeg tidy; do
    out=$f.$pol.pdf
    case $pol in keep) args=($common $lossy $keep);; tojpeg) args=($common $lossy $tojpeg);; tidy) args=($common);; esac
    s=$(date +%s); $MT clean $args $src $out 2>$f.$pol.err; e=$(date +%s)
    p2=$($MT show $out trailer/Root/Pages/Count 2>/dev/null)
    $MT draw -F txt -o $f.$pol.txt $out 2>/dev/null
    same=$(cmp -s $f.orig.txt $f.$pol.txt && echo same || echo DIFF)
    links1=$($MT show -g $out grep 2>/dev/null | grep -c '/Subtype */Link')
    printf "   %-7s %7d KB  %5.1f%%  pages %s  text %s  links %s  %ss  warnings %s\n" $pol $(( $(stat -f %z $out) / 1024 )) $(( 100.0 * $(stat -f %z $out) / $(stat -f %z $src) )) "$p2" $same $links1 $((e-s)) $(wc -l < $f.$pol.err | tr -d ' ')
  done
done
