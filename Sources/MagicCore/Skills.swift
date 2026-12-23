// Built-in skills: SKILL.md playbooks plus bundled scripts, written into the app's skills folder at
// launch (Workspace.installSkills) whenever a file differs from the text below.

public enum Skills {
    public struct Bundled: Sendable { public let name: String; public let files: [String: String] }

    public static let all: [Bundled] = [
        Bundled(name: "video-audio", files: [
            "SKILL.md": #"""
---
name: video-audio
description: Trigger for any work on video or sound files — make a video smaller or fit it under a size (for mail, Telegram, upload), convert between formats (MOV, MP4, MKV, AVI, WebM, GIF, MP3, M4A, WAV, FLAC), cut, trim, split into parts, join, extract or remove the sound, rotate, change resolution or speed, louder/normalise.
---
# Video and sound — tested recipes

Check tools first: `command -v ffmpeg ffprobe brew`. Without ffmpeg, macOS's own tools do the common jobs:
- fit under a size: the script below works without ffmpeg too
- MOV → MP4, smaller, cut: `avconvert -s IN -p Preset1280x720 -o OUT.mp4 --start 90 --duration 75`
  (also Preset1920x1080, Preset960x540, PresetHighestQuality, PresetHEVC1920x1080)
- sound out of a video: `avconvert -s IN -p PresetAppleM4A -o OUT.m4a`; sound files: `afconvert -f m4af -d aac -b 192000 IN OUT.m4a`
For anything else (MP3, MKV, GIF, joining): `brew install ffmpeg` (the app asks the user). If `brew` is missing
as well, stop and tell the user: this needs ffmpeg; the simplest way is Homebrew, from https://brew.sh.

Look before you encode: `ffprobe -v error -show_entries format=duration,size,bit_rate:stream=codec_type,codec_name,width,height,avg_frame_rate,color_transfer -of compact "IN"`.

Always write NEW files next to the original ("name (small).mp4", "name.mp3"); never `-y` onto an
existing file — use `-n` so ffmpeg refuses to overwrite. Add `-hide_banner -loglevel error -nostats`
so the output stays short.

## Fit a video under a size ("до 100 МБ", "for email", "under 25 MB")
Use the bundled script — it measures the video, splits the budget between picture and sound,
lowers resolution only when the bitrate would look blocky, encodes in two passes and re-checks
the size. Never hand-roll this with a single CRF guess.
```
bash "$MAGIC_SKILLS/video-audio/assets/fit-to-size.sh" "IN" 100            # H.264, plays everywhere
bash "$MAGIC_SKILLS/video-audio/assets/fit-to-size.sh" "IN" 100 --hevc     # ~30% better quality per MB, Apple/modern devices
bash "$MAGIC_SKILLS/video-audio/assets/fit-to-size.sh" "IN" 100 --fast     # hardware encoder, much faster, a bit softer
```
It prints `OUTPUT=… SIZE_MB=… RESOLUTION=…`; report those. Exit 5 = target too small for the
length (tell the user and suggest a bigger size or a shorter clip); exit 6 = already under the
target (say so, do nothing). Common limits: Gmail 25 MB, Telegram 2000 MB, WhatsApp 100 MB (2 GB as
a document), Discord 10 MB. Videos over ~20 min take a while; tell the user in the final reply how
long it took.

## Make a video smaller (no exact size given)
Same look, much smaller — H.265 constant quality:
`ffmpeg -hide_banner -loglevel error -nostats -i "IN" -c:v libx265 -crf 26 -preset medium -tag:v hvc1 -c:a aac -b:a 128k -movflags +faststart -n "OUT.mp4"`
Must play on old Windows/TVs: `-c:v libx264 -crf 23 -preset slow -pix_fmt yuv420p` instead.
Also smaller: `-vf scale=-2:1080` (or 720) when the source is 4K. Long video and speed matters:
`-c:v hevc_videotoolbox -q:v 55 -tag:v hvc1` (hardware, several times faster).
iPhone HDR (color_transfer arib-std-b67 / smpte2084): stay on H.265 with `-pix_fmt yuv420p10le`;
H.264 makes HDR look washed out.

## Change the container / format
- MOV↔MP4↔MKV with H.264/H.265 + AAC inside: copy, no quality loss, seconds:
  `ffmpeg -i "IN" -c copy -movflags +faststart -n "OUT.mp4"` (MKV→MP4 fails on some subtitle or
  audio codecs: then `-c:v copy -c:a aac -b:a 192k -sn`).
- AVI, WMV, FLV, old codecs → re-encode with the "smaller" line above (H.264 for compatibility).
- WebM for the web: `-c:v libvpx-vp9 -crf 32 -b:v 0 -row-mt 1 -c:a libopus -b:a 96k`.
- GIF (short clips only): `ffmpeg -i "IN" -vf "fps=12,scale=640:-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse" -n "OUT.gif"`.
- ProRes for editing: `-c:v prores_videotoolbox -profile:v 2 -c:a pcm_s16le OUT.mov`.

## Cut, split, join
- Fast cut, no re-encode (starts on the nearest keyframe, can be off by a second or two):
  `ffmpeg -ss 00:01:30 -to 00:02:45 -i "IN" -c copy -avoid_negative_ts make_zero -n "OUT"`
- Frame-exact cut: put `-ss/-to` AFTER `-i` and re-encode (`-c:v libx264 -crf 18 -preset fast -c:a aac`).
- Split into parts: use the bundled script, video or sound, works without ffmpeg too. Never a plain
  `-f segment` with `-c copy`: it cuts at the nearest key frame and the parts come out uneven.
```
bash "$MAGIC_SKILLS/video-audio/assets/split.sh" "IN" --parts 3          # three equal parts
bash "$MAGIC_SKILLS/video-audio/assets/split.sh" "IN" --every 600        # a part every 10 minutes (seconds)
bash "$MAGIC_SKILLS/video-audio/assets/split.sh" "IN" --at 90,00:05:30   # cuts at these moments
```
  "3 parts" is --parts 3. "10 second pieces" or "по 10 секунд" is --every 10, "10 minutes each" is --every 600.
  It makes a subfolder and prints each part with its real length; report those.
- Join files one after another: use the bundled script, whatever their sizes and formats. Two `-i` with
  `-c copy` do NOT join: only one of the videos is kept. Convert nothing beforehand, the script does it.
```
bash "$MAGIC_SKILLS/video-audio/assets/join.sh" "OUT.mp4" "FIRST" "SECOND"    # more files may follow
```
  Files go in the user's order, or by name. It checks that the result is as long as all files together.

## Sound
- Extract from video without loss: AAC inside → `-vn -c:a copy OUT.m4a`; otherwise
  `-vn -c:a aac -b:a 192k OUT.m4a`.
- MP3: `-c:a libmp3lame -q:a 2` (≈190 kbit/s VBR, transparent). Voice/podcast: `-q:a 5` or `-ac 1 -b:a 64k`.
- WAV for editing: `-c:a pcm_s16le`; FLAC lossless: `-c:a flac`.
- Even out loudness (speech, lectures): `-af loudnorm=I=-16:TP=-1.5:LRA=11`.
- Remove the sound from a video: `-c:v copy -an`.
- Never re-encode a lossy file to a higher bitrate "for quality": it only grows the file.

## Other common asks
- Rotate: `-vf transpose=1` (90° right), `transpose=2` (left), `hflip,vflip` (180°). Phone video
  that only *shows* sideways: `-c copy -metadata:s:v:0 rotate=90` is NOT reliable; re-encode.
- Speed ×2: `-vf setpts=PTS/2 -af atempo=2`; slow ×0.5: `setpts=PTS*2`, `atempo=0.5`.
- Still frame: `-ss 00:00:10 -i "IN" -frames:v 1 -q:v 2 -n "OUT.jpg"`.
- Many files: loop in zsh (`for f in *.mov; do …; done`) and put results into a new subfolder.
"""#,
            "assets/split.sh": #"""
#!/bin/bash
# split.sh — cut a video or sound file into parts, one after another, nothing lost.
#
#   split.sh INPUT --parts 3          three parts of equal length
#   split.sh INPUT --every 600        a new part every 600 seconds
#   split.sh INPUT --at 90,00:05:30   cuts at these moments (seconds or HH:MM:SS)
#
# Parts go into a new subfolder "<name> (N parts)" next to the input. The picture is copied as it
# is when the file can be cut close enough to the asked moments, and encoded again when it cannot.
# Prints one line per part with its real length, then OUTPUT_FOLDER=…
set -euo pipefail
export LC_ALL=C

in="${1:-}"; how="${2:-}"; what="${3:-}"
case "$how" in *=*) what="${how#*=}"; how="${how%%=*}" ;; esac      # --parts=3
how="${how#--}"
# A number alone could mean parts or seconds, so it is not guessed: the message has both commands, ready to run.
usage() {
  echo "error: $1. Run one of these, with your number:" >&2
  echo "  bash \"\$MAGIC_SKILLS/video-audio/assets/split.sh\" \"$in\" --parts 3       (three equal parts)" >&2
  echo "  bash \"\$MAGIC_SKILLS/video-audio/assets/split.sh\" \"$in\" --every 600     (a new part every 600 seconds)" >&2
  echo "  bash \"\$MAGIC_SKILLS/video-audio/assets/split.sh\" \"$in\" --at 90,200     (cut at these seconds)" >&2
  exit 2
}
[ -n "$in" ] || { in=FILE; usage "no file given"; }
case "$how" in parts|every|at) ;; *) usage "say how to split: --parts, --every or --at" ;; esac
[ -n "$what" ] || usage "--$how needs a value"
[ -f "$in" ] || { echo "error: no such file: $in" >&2; exit 2; }
case "$in" in /*) ;; *) in="$PWD/$in" ;; esac
have=1; command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null || have=0

length() {
  if [ "$have" = 1 ]; then ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$1" | head -1
  else avmediainfo "$1" 2>/dev/null | sed -n 's/^Duration: \([0-9.]*\) seconds.*/\1/p' | head -1; fi
}
total=$(length "$in")
awk -v t="$total" 'BEGIN{exit !(t+0 > 0)}' || { echo "error: cannot read the length of this file" >&2; exit 4; }

# The moments to cut at, in seconds.
cuts=$(awk -v how="$how" -v what="$what" -v t="$total" 'BEGIN{
  if (how == "parts") { n = int(what); if (n < 2 || n > 200) exit 3; for (i = 1; i < n; i++) printf "%.3f\n", t*i/n }
  else if (how == "every") { s = what+0; if (s < 1 || t/s > 500) exit 3; for (x = s; x < t-0.5; x += s) printf "%.3f\n", x }
  else if (how == "at") { k = split(what, a, ","); for (i = 1; i <= k; i++) { m = split(a[i], p, ":"); x = 0; for (j = 1; j <= m; j++) x = x*60 + p[j]; if (x <= last || x >= t) exit 3; last = x; printf "%.3f\n", x } }
  else exit 3 }') || usage "'--$how $what' does not work for a file of $total seconds"
[ -n "$cuts" ] || { echo "note: the file is $total seconds long, shorter than one part; nothing to split." >&2; exit 6; }
n=$(($(printf '%s\n' "$cuts" | wc -l) + 1))

name=$(basename "$in"); stem="${name%.*}"; ext="${name##*.}"
video=""; [ "$have" = 1 ] && video=$(ffprobe -v error -select_streams V:0 -show_entries stream=index -of csv=p=0 "$in" | head -1)

copy=0
if [ "$have" = 1 ]; then
  copy=1
  if [ -n "$video" ]; then
    # A picture can be cut without encoding only at a key frame: is there one near every moment?
    keys=$(ffprobe -v error -select_streams V:0 -show_entries packet=pts_time,flags -of csv=p=0 "$in" | awk -F, '$2 ~ /K/ && $1+0 == $1 {print $1}')
    near=$({ printf '%s\n' "$cuts" | sed 's/^/C /'; printf '%s\n' "$keys" | sed 's/^/K /'; } | awk -v t="$total" -v n="$n" '
      $1 == "C" { c[++m] = $2 } $1 == "K" { k[++q] = $2 }
      END { tol = t/n*0.01; if (tol < 0.5) tol = 0.5; if (tol > 5) tol = 5; prev = 0
        for (i = 1; i <= m; i++) { best = -1; for (j = 1; j <= q; j++) { d = k[j]-c[i]; if (d < 0) d = -d; if (best < 0 || d < bd) { best = k[j]; bd = d } }
          if (best <= prev || bd > tol) exit 1; prev = best; printf "%.3f\n", best } }') && cuts="$near" || copy=0
  fi
fi
[ "$copy" = 1 ] || ext=mp4

dir="$(dirname "$in")/$stem ($n parts)"; k=2; base="$dir"
while [ -e "$dir" ]; do dir="$base $k"; k=$((k+1)); done
mkdir "$dir"

if [ "$copy" = 1 ]; then
  maps=(-map 0:a?); [ -n "$video" ] && maps=(-map 0:V:0 -map 0:a?)
  pattern=$(printf '%s' "$dir/$stem" | sed 's/%/%%/g')
  # A hair before the key frame, so rounding cannot push the cut to the next one.
  ffmpeg -hide_banner -loglevel error -nostats -i "$in" ${maps[@]+"${maps[@]}"} -c copy -f segment -segment_start_number 1 -reset_timestamps 1 \
    -segment_times "$(printf '%s\n' "$cuts" | awk '{printf "%s%.3f", (NR>1?",":""), $1-0.002}')" -n "$pattern part %02d.$ext"
else
  trc=""; [ "$have" = 1 ] && trc=$(ffprobe -v error -select_streams V:0 -show_entries stream=color_transfer -of default=nw=1:nk=1 "$in" | head -1)
  enc=(-c:v libx264 -crf 18 -preset veryfast -pix_fmt yuv420p)
  case "$trc" in smpte2084|arib-std-b67) enc=(-c:v libx265 -crf 20 -preset fast -pix_fmt yuv420p10le -tag:v hvc1 -color_primaries bt2020 -color_trc "$trc" -colorspace bt2020nc -x265-params log-level=error) ;; esac
  from=0; i=1
  for to in $cuts "$total"; do
    part=$(awk -v a="$from" -v b="$to" 'BEGIN{printf "%.3f", b-a}'); f="$dir/$stem part $(printf %02d "$i").mp4"
    if [ "$have" = 1 ]; then
      ffmpeg -hide_banner -loglevel error -nostats -ss "$from" -i "$in" -t "$part" -map 0:V:0 -map "0:a?" "${enc[@]}" -c:a aac -b:a 192k -movflags +faststart -n "$f" </dev/null
    else
      avconvert --source "$in" --preset PresetHighestQuality --start "$from" --duration "$part" --output "$f" >/dev/null 2>"$dir/.log" || true
      rm -f "$dir/.log"
      [ -s "$f" ] || { echo "error: macOS's own converter cannot split this file. ffmpeg can: brew install ffmpeg" >&2; rmdir "$dir" 2>/dev/null || true; exit 4; }
    fi
    from=$to; i=$((i+1))
  done
fi

made=0
for f in "$dir"/*; do d=$(length "$f"); made=$((made+1)); printf '%s: %.1f s\n' "$(basename "$f")" "$d"; done
[ "$made" = "$n" ] || { echo "error: $made parts instead of $n" >&2; exit 7; }
printf 'OUTPUT_FOLDER=%s  PARTS=%s  WHOLE=%.1f s  %s\n' "$dir" "$n" "$total" "$([ "$copy" = 1 ] && echo 'quality unchanged' || echo 'encoded again at high quality, to cut at the exact moments')"
echo "DONE: the whole file is in these $n parts, nothing is missing and nothing else needs to be done. Tell the user the lengths."
"""#,
            "assets/join.sh": #"""
#!/bin/bash
# join.sh — put videos (or sound files) one after another into one file.
#
#   join.sh "OUT.mp4" "FIRST" "SECOND" ["THIRD" …]
#
# Works for files of different size, format and speed: files that match are copied without loss, others
# are encoded again and fitted, with black edges, into the largest picture. A file without sound gets
# silence. OUT must be a new name (a free one is picked otherwise). Checks that nothing is missing.
set -euo pipefail
export LC_ALL=C

[ $# -ge 2 ] || { echo "usage: join.sh OUT FIRST SECOND …" >&2; exit 2; }
command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null || { echo "error: joining videos needs ffmpeg: brew install ffmpeg (a step of its own; the user is asked)" >&2; exit 3; }
out="$1"
# The name of the result was forgotten: the first argument is a file to join.
if [ -f "$out" ]; then n=$(basename "$out"); out="$(dirname "$out")/${n%.*} (joined).${n##*.}"; else shift; fi
[ $# -ge 2 ] || { echo "error: at least two files to join are needed: join.sh OUT FIRST SECOND …" >&2; exit 2; }
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac

files=()
for f in "$@"; do
  [ -f "$f" ] || { echo "error: no such file: $f" >&2; exit 2; }
  case "$f" in /*) ;; *) f="$PWD/$f" ;; esac
  files+=("$f")
done
get() { ffprobe -v error "${@:2}" -of default=nw=1:nk=1 "$1" | head -1; }

videos=0; same=1; first=""; sum=0; W=0; H=0; fps=0; trcs=""; durs=(); sounds=()
for f in "${files[@]}"; do
  d=$(get "$f" -show_entries format=duration)
  awk -v d="$d" 'BEGIN{exit !(d+0 > 0)}' || { echo "error: cannot read as video or sound: $f" >&2; exit 4; }
  durs+=("$d"); sum=$(awk -v a="$sum" -v b="$d" 'BEGIN{printf "%.3f", a+b}')
  a=$(get "$f" -select_streams a:0 -show_entries stream=index); sounds+=("${a:-no}")
  look=$(ffprobe -v error -show_entries stream=codec_type,codec_name,profile,width,height,pix_fmt,avg_frame_rate,time_base,sample_rate,channels:stream_side_data=rotation -of csv=p=0 "$f" | sort | tr '\n' ';')
  [ -z "$first" ] && first="$look"; [ "$look" = "$first" ] || same=0
  w=$(get "$f" -select_streams V:0 -show_entries stream=width); [ -n "$w" ] || continue
  videos=$((videos+1)); h=$(get "$f" -select_streams V:0 -show_entries stream=height)
  case "$(get "$f" -select_streams V:0 -show_entries stream_side_data=rotation)" in 90|-90|270|-270) t=$w; w=$h; h=$t ;; esac
  if [ $((w*h)) -gt $((W*H)) ]; then W=$w; H=$h; fi
  fps=$(awk -v r="$(get "$f" -select_streams V:0 -show_entries stream=avg_frame_rate)" -v m="$fps" 'BEGIN{split(r,p,"/"); f=(p[2]>0)?p[1]/p[2]:p[1]; if(f>60)f=60; printf "%.3f", (f>m)?f:m}')
  trcs="$trcs $(get "$f" -select_streams V:0 -show_entries stream=color_transfer)"
done
[ "$videos" = 0 ] || [ "$videos" = "${#files[@]}" ] || { echo "error: some of these files are only sound, others are video; they cannot follow each other in one video" >&2; exit 4; }
W=$((W/2*2)); H=$((H/2*2)); awk -v f="$fps" 'BEGIN{exit !(f > 0)}' || fps=30

ext="${out##*.}"; stem="${out%.*}"
case "$(printf %s "$ext" | tr A-Z a-z)" in
  mp4|mov|m4v|mkv) [ "$videos" -gt 0 ] || { ext=m4a; } ;;
  mp3|m4a|wav|flac) [ "$videos" = 0 ] || ext=mp4 ;;
  *) ext=mp4; [ "$videos" -gt 0 ] || ext=m4a ;;
esac
out="$stem.$ext"; k=2; while [ -e "$out" ]; do out="$stem $k.$ext"; k=$((k+1)); done
mkdir -p "$(dirname "$out")"
work=$(mktemp -d "${TMPDIR:-/tmp}/join.XXXXXX"); trap 'rm -rf "$work"' EXIT
tmp="$work/out.$ext"
whole() { awk -v a="$(get "$tmp" -show_entries format=duration)" -v b="$sum" -v n="${#files[@]}" 'BEGIN{d=a-b; if(d<0)d=-d; exit !(a+0 > 0 && d <= 0.3*n+0.01*b)}'; }

how=""
if [ "$same" = 1 ]; then
  for f in "${files[@]}"; do printf "file '%s'\n" "$(printf %s "$f" | sed "s/'/'\\\\''/g")"; done > "$work/list.txt"
  maps=(-map "0:a?"); [ "$videos" -gt 0 ] && maps=(-map 0:V:0 -map "0:a?")
  if ffmpeg -hide_banner -loglevel error -nostats -f concat -safe 0 -i "$work/list.txt" "${maps[@]}" -c copy -n "$tmp" 2>/dev/null && whole; then how="quality unchanged"; else rm -f "$tmp"; fi
fi
if [ -z "$how" ]; then
  args=(); graph=""; chain=""; i=0; m=${#files[@]}
  hdr=$(printf '%s\n' $trcs | sort -u | tr '\n' ' ')
  pix=yuv420p; enc=(-c:v libx264 -crf 18 -preset fast)
  case "$hdr" in "smpte2084 "|"arib-std-b67 ") if [ "$(printf '%s\n' $trcs | wc -l)" -eq "$m" ]; then
    pix=yuv420p10le; enc=(-c:v libx265 -crf 20 -preset fast -tag:v hvc1 -color_primaries bt2020 -color_trc ${hdr% } -colorspace bt2020nc -x265-params log-level=error); fi ;; esac
  for f in "${files[@]}"; do
    args+=(-i "$f")
    if [ "$videos" -gt 0 ]; then
      graph="$graph[$i:V:0]scale=$W:$H:force_original_aspect_ratio=decrease:force_divisible_by=2,pad=$W:$H:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=$fps,format=$pix[v$i];"
      chain="$chain[v$i]"
    fi
    if [ "${sounds[$i]}" = no ]; then graph="${graph}anullsrc=r=48000:cl=stereo,atrim=duration=${durs[$i]}[a$i];"
    else graph="$graph[$i:a:0]aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo[a$i];"; fi
    chain="$chain[a$i]"; i=$((i+1))
  done
  case "$ext" in mp3) snd=(-c:a libmp3lame -q:a 2) ;; wav) snd=(-c:a pcm_s16le) ;; flac) snd=(-c:a flac) ;; *) snd=(-c:a aac -b:a 192k) ;; esac
  if [ "$videos" -gt 0 ]; then
    ffmpeg -hide_banner -loglevel error -nostats "${args[@]}" -filter_complex "$graph${chain}concat=n=$m:v=1:a=1[v][a]" -map "[v]" -map "[a]" "${enc[@]}" "${snd[@]}" -movflags +faststart -n "$tmp"
  else
    ffmpeg -hide_banner -loglevel error -nostats "${args[@]}" -filter_complex "$graph${chain}concat=n=$m:v=0:a=1[a]" -map "[a]" "${snd[@]}" -n "$tmp"
  fi
  whole || { echo "error: the joined file is not as long as its parts together; nothing was saved" >&2; exit 7; }
  how="encoded again at high quality, because the files differ"
fi
mv -n "$tmp" "$out"; [ -s "$out" ] || { echo "error: could not save $out" >&2; exit 7; }
printf 'OUTPUT=%s  LENGTH=%.1f s (all %s files together)  SIZE_MB=%.1f  %s%s\n' "$out" "$(get "$out" -show_entries format=duration)" "${#files[@]}" \
  "$(awk -v b="$(stat -f %z "$out")" 'BEGIN{print b/1000000}')" "$([ "$videos" -gt 0 ] && echo "RESOLUTION=${W}x$H  ")" "$how"
"""#,
            "assets/fit-to-size.sh": #"""
#!/bin/bash
# fit-to-size.sh — re-encode a video so the new file lands just under a size limit,
# at the best quality that fits (two-pass encoding, resolution lowered only when needed).
#
#   fit-to-size.sh INPUT TARGET_MB [OUTPUT] [--hevc] [--fast]
#
#   TARGET_MB  the limit in megabytes as Finder shows them (1 MB = 1,000,000 bytes)
#   OUTPUT     optional; default: "<name> (under N MB).mp4" next to the input.
#              An existing file is never replaced: a free name is picked instead.
#   --hevc     H.265 instead of H.264: about a third smaller at the same look; plays on
#              Apple devices and modern PCs/phones, not on some old players. HDR sources
#              always use H.265 10-bit (H.264 would wash the colours out).
#   --fast     the Mac's hardware encoder, one pass: several times faster, a bit less
#              sharp at the same size, size hits the target less precisely.
#
# Prints one summary line at the end: OUTPUT=…  SIZE_MB=…  RESOLUTION=…  VIDEO_KBPS=…
set -euo pipefail
export LC_ALL=C

in=""; target=""; out=""; hevc=0; fast=0
for a in "$@"; do
  case "$a" in
    --hevc) hevc=1 ;;
    --fast) fast=1 ;;
    *) if [ -z "$in" ]; then in="$a"; elif [ -z "$target" ]; then target="$a"; elif [ -z "$out" ]; then out="$a"; fi ;;
  esac
done
[ -n "$in" ] && [ -n "$target" ] || { echo "usage: fit-to-size.sh INPUT TARGET_MB [OUTPUT] [--hevc] [--fast]" >&2; exit 2; }
[ -f "$in" ] || { echo "error: no such file: $in" >&2; exit 2; }
# A name such as "-clip.mov" would be read as an option.
case "$in" in /*) ;; *) in="$PWD/$in" ;; esac
case "$out" in /*|"") ;; *) out="$PWD/$out" ;; esac

# Without ffmpeg: macOS's own converter. It has fixed steps of quality instead of a free choice,
# so the best step that fits is taken.
if ! command -v ffmpeg >/dev/null || ! command -v ffprobe >/dev/null; then
  limit=$(awk -v mb="$target" 'BEGIN{printf "%d", mb*1000000}')
  [ "$(stat -f %z "$in")" -gt "$limit" ] || { echo "note: the video is already under ${target} MB; encoding anyway would only lose quality." >&2; exit 6; }
  if [ -z "$out" ]; then stem=$(basename "$in"); out="$(dirname "$in")/${stem%.*} (under ${target} MB).mp4"; fi
  o_stem="${out%.*}"; n=2; out="$o_stem.mp4"
  while [ -e "$out" ]; do out="$o_stem $n.mp4"; n=$((n+1)); done
  work=$(mktemp -d "${TMPDIR:-/tmp}/fit2size.XXXXXX"); trap 'rm -rf "$work"' EXIT
  # Each step with its usual size in percent of the first one: hopeless steps are skipped.
  steps="Preset1920x1080:100 Preset1280x720:54 Preset960x540:33 Preset640x480:17 PresetMediumQuality:6 PresetLowQuality:1"
  [ "$hevc" = 1 ] && steps="PresetHEVC1920x1080:100 $steps"
  n=0; first=""
  for p in $steps; do
    percent=${p#*:}; p=${p%:*}; n=$((n+1)); f="$work/$n.mp4"
    if [ -n "$first" ] && [ "$p" != PresetLowQuality ] && [ $((first * percent / 100)) -gt $((limit * 3 / 2)) ]; then continue; fi
    avconvert --source "$in" --preset "$p" --output "$f" >"$work/log" 2>&1 || true
    [ -s "$f" ] || continue
    size=$(stat -f %z "$f"); first=${first:-$size}
    if [ "$size" -le "$limit" ]; then
      mv -n "$f" "$out"; [ -e "$out" ] || { echo "error: could not save $out" >&2; exit 7; }
      printf 'OUTPUT=%s  SIZE_MB=%.1f  STEP=%s  (made with the converter of macOS; with ffmpeg the picture can be better at the same size)\n' \
        "$out" "$(awk -v b="$size" 'BEGIN{print b/1000000}')" "$p"
      exit 0
    fi
  done
  [ -n "${size:-}" ] || { echo "error: macOS cannot read this video. ffmpeg can: brew install ffmpeg. $(tail -1 "$work/log")" >&2; exit 4; }
  echo "error: ${target} MB is too small for this video with the converter of macOS. ffmpeg can go smaller (brew install ffmpeg); or ask for a bigger size or a shorter clip." >&2
  exit 5
fi

probe() { ffprobe -v error "$@" -of default=nw=1:nk=1 "$in" | head -1; }
dur=$(probe -show_entries format=duration)
[ -n "$dur" ] && [ "$dur" != "N/A" ] || { echo "error: cannot read the video's duration" >&2; exit 4; }
w=$(probe -select_streams v:0 -show_entries stream=width)
h=$(probe -select_streams v:0 -show_entries stream=height)
fps_raw=$(probe -select_streams v:0 -show_entries stream=avg_frame_rate)
trc=$(probe -select_streams v:0 -show_entries stream=color_transfer)
rot=$(ffprobe -v error -select_streams v:0 -show_entries stream_side_data=rotation -of default=nw=1:nk=1 "$in" | head -1)
has_audio=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$in" | head -1)
in_bytes=$(stat -f %z "$in")

read -r fps <<<"$(awk -v r="$fps_raw" 'BEGIN{split(r,p,"/"); f=(p[2]>0)?p[1]/p[2]:p[1]; if(f<=0||f>240)f=30; printf "%.3f", f}')"
# A portrait phone video is stored landscape with a rotation tag: plan on the shown shape.
case "$rot" in 90|-90|270|-270) t=$w; w=$h; h=$t ;; esac

hdr=0; case "$trc" in smpte2084|arib-std-b67) hdr=1; hevc=1 ;; esac

# Budget: 3% for the container, the rest split between sound and picture.
total_kbps=$(awk -v mb="$target" -v d="$dur" 'BEGIN{printf "%d", mb*8000*0.97/d}')
if [ -z "$has_audio" ]; then a_kbps=0
elif [ "$total_kbps" -gt 3000 ]; then a_kbps=160
elif [ "$total_kbps" -gt 1000 ]; then a_kbps=128
elif [ "$total_kbps" -gt 400 ]; then a_kbps=96
else a_kbps=64; fi
v_kbps=$((total_kbps - a_kbps))
if [ "$v_kbps" -lt 120 ]; then
  echo "error: ${target} MB is too small for $(awk -v d="$dur" 'BEGIN{printf "%d", d/60}') min of video (would leave ${v_kbps} kbit/s for the picture). Ask for a bigger size, a shorter clip, or audio only." >&2
  exit 5
fi
if [ $((in_bytes)) -le $(awk -v mb="$target" 'BEGIN{printf "%d", mb*1000000}') ]; then
  echo "note: the video is already under ${target} MB ($(awk -v b="$in_bytes" 'BEGIN{printf "%.1f", b/1000000}') MB); encoding anyway would only lose quality." >&2
  exit 6
fi

# Pick the largest common height whose bits-per-pixel stays watchable
# (H.264 needs about 0.06, H.265 about 0.035 for a clean picture).
need=$([ "$hevc" = 1 ] && echo 0.035 || echo 0.06)
fps_out=$fps
read -r out_h fps_out <<<"$(awk -v v="$v_kbps" -v w="$w" -v h="$h" -v f="$fps" -v need="$need" 'BEGIN{
  split("4320 2160 1440 1080 720 540 480 360", H, " ");
  if (f > 31 && v*1000/(w*h*f) < need) f = 30;          # 60 fps costs bits; drop to 30 first
  best = 360;
  for (i = 1; i <= 8; i++) { c = H[i]; if (c > h) continue;
    cw = w * c / h; if (v*1000/(cw*c*f) >= need) { best = c; break } }
  if (best > h) best = h;
  printf "%d %s", best, f }')"

vf=""
if [ "$out_h" -lt "$h" ]; then vf="scale=-2:${out_h}:flags=lanczos"; fi
if [ "$fps_out" != "$fps" ]; then vf="${vf:+$vf,}fps=${fps_out}"; fi
res="$(awk -v w="$w" -v h="$h" -v o="$out_h" 'BEGIN{ow=int(w*o/h/2+0.5)*2; printf "%dx%d", ow, o}')"

# Output name: never replace an existing file.
dir=$(cd "$(dirname "$in")" && pwd); base=$(basename "$in"); stem="${base%.*}"
if [ -z "$out" ]; then out="$dir/$stem (under ${target} MB).mp4"; fi
if [ -e "$out" ]; then
  o_stem="${out%.*}"; o_ext="${out##*.}"; n=2
  while [ -e "$o_stem $n.$o_ext" ]; do n=$((n+1)); done
  out="$o_stem $n.$o_ext"
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/fit2size.XXXXXX"); trap 'rm -rf "$work"' EXIT
dur_min=$(awk -v d="$dur" 'BEGIN{printf "%d", d/60}')
preset=slow; [ "$dur_min" -ge 20 ] && preset=medium; [ "$dur_min" -ge 60 ] && preset=fast

audio_args=(-an)
[ "$a_kbps" -gt 0 ] && audio_args=(-c:a aac -b:a "${a_kbps}k" -ac 2)
vf_args=(); [ -n "$vf" ] && vf_args=(-vf "$vf")
common=(-hide_banner -loglevel error -nostats -i "$in" -map 0:v:0 -map "0:a:0?" ${vf_args[@]+"${vf_args[@]}"})

encode() {   # $1 = video kbit/s, $2 = output
  local vk=$1 dst=$2
  if [ "$fast" = 1 ]; then
    local enc=h264_videotoolbox tag=(); [ "$hevc" = 1 ] && enc=hevc_videotoolbox && tag=(-tag:v hvc1)
    ffmpeg "${common[@]}" -c:v "$enc" -b:v "${vk}k" -maxrate "$((vk*3/2))k" -bufsize "$((vk*2))k" ${tag[@]+"${tag[@]}"} \
      -pix_fmt yuv420p "${audio_args[@]}" -movflags +faststart -n "$dst"
  elif [ "$hevc" = 1 ]; then
    local pix=yuv420p hdr_args=()
    [ "$hdr" = 1 ] && pix=yuv420p10le && hdr_args=(-color_primaries bt2020 -color_trc "$trc" -colorspace bt2020nc)
    ffmpeg "${common[@]}" -c:v libx265 -preset "$preset" -b:v "${vk}k" -pix_fmt "$pix" ${hdr_args[@]+"${hdr_args[@]}"} \
      -x265-params "pass=1:stats=$work/x265.log:log-level=error" -an -f null /dev/null
    ffmpeg "${common[@]}" -c:v libx265 -preset "$preset" -b:v "${vk}k" -pix_fmt "$pix" ${hdr_args[@]+"${hdr_args[@]}"} \
      -x265-params "pass=2:stats=$work/x265.log:log-level=error" -tag:v hvc1 \
      "${audio_args[@]}" -movflags +faststart -n "$dst"
  else
    ffmpeg "${common[@]}" -c:v libx264 -preset "$preset" -b:v "${vk}k" -pix_fmt yuv420p \
      -pass 1 -passlogfile "$work/x264" -an -f null /dev/null
    ffmpeg "${common[@]}" -c:v libx264 -preset "$preset" -b:v "${vk}k" -pix_fmt yuv420p \
      -pass 2 -passlogfile "$work/x264" "${audio_args[@]}" -movflags +faststart -n "$dst"
  fi
}

limit=$(awk -v mb="$target" 'BEGIN{printf "%d", mb*1000000}')
encode "$v_kbps" "$work/out.mp4"
size=$(stat -f %z "$work/out.mp4")
if [ "$size" -gt "$limit" ]; then
  # Rare with two passes: shrink the picture budget by the overshoot and encode once more.
  v_kbps=$(awk -v v="$v_kbps" -v s="$size" -v l="$limit" 'BEGIN{printf "%d", v*l/s*0.96}')
  rm -f "$work/out.mp4" "$work"/x264* "$work"/x265*
  encode "$v_kbps" "$work/out.mp4"
  size=$(stat -f %z "$work/out.mp4")
fi
mv -n "$work/out.mp4" "$out"
[ -e "$out" ] || { echo "error: could not save $out" >&2; exit 7; }
printf 'OUTPUT=%s  SIZE_MB=%.1f  RESOLUTION=%s  FPS=%s  VIDEO_KBPS=%s  AUDIO_KBPS=%s  CODEC=%s%s\n' \
  "$out" "$(awk -v b="$size" 'BEGIN{print b/1000000}')" "$res" "$fps_out" "$v_kbps" "$a_kbps" \
  "$([ "$hevc" = 1 ] && echo H.265 || echo H.264)" "$([ "$size" -gt "$limit" ] && echo '  WARNING=still over the limit' || true)"
"""#,
        ]),
        Bundled(name: "images", files: [
            "SKILL.md": #"""
---
name: images
description: Trigger for work on pictures and photos — convert between formats (HEIC, JPG, PNG, WebP, AVIF, TIFF, GIF, PDF), resize or shrink, compress for mail or web, rotate, strip location/metadata, combine images into one PDF, make a contact sheet.
---
# Images and photos — tested recipes

macOS's own `sips` does most of it with no install. It reads WebP and JPEG-XL but cannot WRITE
WebP: use `cwebp` if it is installed, otherwise Pillow in the Magic Python environment (no
system install, never asks): `"$MAGIC_VENV/bin/pip" install -q pillow`, then
`Image.open(src).save(dst, "WEBP", quality=82)` in a short script in $MAGIC_TMP. sips writes JPEG,
PNG, HEIC, AVIF, TIFF, GIF, JPEG-2000 and PDF.

Always write NEW files: `--out` into a new subfolder named after the result ("JPG", "Small",
"Web") next to the originals, and make that folder first with `mkdir -p`: without it sips writes
one file with the folder's name.
ONLY when the user asked to replace or overwrite the original: the same command without `--out`,
e.g. `sips --resampleWidth 1024 "IN"`, with the file listed in changes_files (the user is asked, the earlier
version goes to the Trash).

## Convert
`mkdir -p "JPG" && for f in *.(heic|HEIC|png|PNG); do sips -s format jpeg -s formatOptions 85 "$f" --out "JPG/${f:r}.jpg"; done`
- Quality (`formatOptions`): JPEG/HEIC/AVIF 80–90 for photos (85 is a good default); 70 when
  size matters most. PNG has no quality setting (lossless).
- Transparent PNG → JPEG: sips fills the transparency with white; say so if the images have it
  (`sips -g hasAlpha`).
- Screenshots, diagrams, text → keep PNG (JPEG blurs sharp edges); photos → JPEG or HEIC.
- HEIC is ~half the size of JPEG at the same look but old Windows apps may not open it;
  for sharing with anyone, JPEG.
- WebP: `cwebp -q 82 -metadata icc "IN" -o "OUT.webp"` (or Pillow, above); lossless for graphics: `cwebp -lossless`.
- AVIF (smallest, modern browsers): `sips -s format avif -s formatOptions 70 "IN" --out "OUT.avif"`.

## Under a size ("to 3 MB")
`bash "$MAGIC_SKILLS/images/assets/fit-image.sh" "IN" 3` saves a copy "IN (under 3 MB).jpg" next to the original at the
best quality that fits, and prints its size. One command, no trying out of qualities by hand. A bit below the limit is fine.

## Resize / shrink
- Longest side to N pixels, keeps proportions: `mkdir -p "Small" && sips -Z 2048 "IN" --out "Small/IN"`.
- Exact width: `sips --resampleWidth 1600 "IN" --out …`; exact height: `--resampleHeight`. Use ONE of these or
  `-Z`, never two together (sips then applies both and the picture comes out far too small). Never upscale small images (it only blurs).
- For mail/messengers: longest side 2048, JPEG 80 → usually 300–800 KB per photo.
- Check sizes: `sips -g pixelWidth -g pixelHeight "IN"`.

## Rotate, crop
`sips -r 90 "IN" --out "OUT"` (clockwise). Crop to a box: `sips -c HEIGHT WIDTH "IN" --out "OUT"`
(centre crop). Most photos only *display* rotated via EXIF orientation; sips applies it on export.

## Metadata, location
- Look: `mdls -name kMDItemLatitude -name kMDItemLongitude -name kMDItemContentCreationDate "IN"`.
- Remove location and camera data on copies: `exiftool -all= -tagsfromfile @ -orientation -icc_profile -o "Clean/" "IN"`
  (`brew install exiftool`). Without exiftool: re-encode through sips loses most EXIF but keeps some.

## Images → one PDF
One page per picture, in the order given, nothing to install:
`osascript -l JavaScript "$MAGIC_SKILLS/documents/assets/pdf-tool.js" merge "Album.pdf" "1.jpg" "2.png"`.
Big photos: make smaller JPEGs first (above), or the PDF gets as heavy as the originals together.
One page per image, quick: `sips -s format pdf "IN" --out "OUT.pdf"`.

## Many files
zsh globs: `*.(jpg|jpeg|JPG|JPEG)`; recursive `**/*.heic`. Count first (`ls … | wc -l`), and say in
the reply how many were converted and where they went.
"""#,
            "assets/fit-image.sh": #"""
#!/bin/bash
# fit-image.sh — save a copy of a picture just under a size limit: first by quality, and only
# when that would show, by fewer pixels as well.
#
#   fit-image.sh INPUT TARGET_MB [OUTPUT]
#
#   TARGET_MB  the limit in megabytes as Finder shows them (1 MB = 1,000,000 bytes); 0.5 is fine
#   OUTPUT     optional; default: "<name> (under N MB).<ext>" next to the input.
#              An existing file is never replaced: a free name is picked instead.
#
# JPEG, HEIC and AVIF keep their format; PNG with transparency stays PNG; all else becomes JPEG.
# Prints one summary line at the end: OUTPUT=…  SIZE_MB=…  PIXELS=…  QUALITY=…
set -euo pipefail
export LC_ALL=C

in="${1:-}"; target="${2:-}"; out="${3:-}"
[ -n "$in" ] && [ -n "$target" ] || { echo "usage: fit-image.sh INPUT TARGET_MB [OUTPUT]" >&2; exit 2; }
[ -f "$in" ] || { echo "error: no such file: $in" >&2; exit 2; }
limit=$(awk -v mb="$target" 'BEGIN{printf "%d", mb*1000000}')
[ "$limit" -gt 0 ] || { echo "error: TARGET_MB must be a number of megabytes, for example 3 or 0.5" >&2; exit 2; }
case "$in" in /*) ;; *) in="$PWD/$in" ;; esac              # a name may start with a dash
case "$out" in ''|/*) ;; *) out="$PWD/$out" ;; esac
in_bytes=$(stat -f %z "$in")

prop() { sips -g "$1" "$2" 2>/dev/null | awk -v k="$1:" '$1 == k {print $2}'; }
w=$(prop pixelWidth "$in"); h=$(prop pixelHeight "$in")
case "$w$h" in ''|*[!0-9]*) echo "error: this file cannot be read as a picture" >&2; exit 4 ;; esac
if [ "$in_bytes" -le "$limit" ]; then
  echo "note: the picture is already under ${target} MB ($(awk -v b="$in_bytes" 'BEGIN{printf "%.2f", b/1000000}') MB); nothing to do." >&2
  exit 6
fi

case "$(prop format "$in")" in
  jpeg) fmt=jpeg; ext=jpg ;;
  heic) fmt=heic; ext=heic ;;
  avif) fmt=avif; ext=avif ;;
  png) if [ "$(prop hasAlpha "$in")" = yes ]; then fmt=png; ext=png; else fmt=jpeg; ext=jpg; fi ;;
  *) fmt=jpeg; ext=jpg ;;
esac
name=$(basename "$in"); stem="${name%.*}"
if [ "$fmt" = jpeg ]; then case "$name" in *.jpeg|*.JPEG|*.JPG) ext="${name##*.}" ;; esac; fi

work=$(mktemp -d "${TMPDIR:-/tmp}/fitimage.XXXXXX"); trap 'rm -rf "$work"' EXIT
long=$w; [ "$h" -gt "$w" ] && long=$h
best=""; best_q=""

try() {   # $1 = longest side, $2 = quality; true when the result fits
  local args=(-s format "$fmt")
  [ "$fmt" != png ] && args+=(-s formatOptions "$2")
  [ "$1" -lt "$long" ] && args+=(-Z "$1")
  sips "${args[@]}" "$in" --out "$work/try.$ext" >/dev/null 2>&1 || { echo "error: the picture could not be converted" >&2; exit 5; }
  if [ "$(stat -f %z "$work/try.$ext")" -le "$limit" ]; then
    mv -f "$work/try.$ext" "$work/best.$ext"; best="$work/best.$ext"; best_q=$2; return 0
  fi
  return 1
}

side=$long
while :; do
  if [ "$fmt" = png ]; then
    try "$side" - && break
  elif try "$side" 60; then
    lo=60; hi=100                       # the best quality that still fits
    while [ $((hi - lo)) -gt 1 ]; do
      mid=$(((lo + hi) / 2))
      if try "$side" "$mid"; then lo=$mid; else hi=$mid; fi
    done
    break
  fi
  side=$((side * 82 / 100))
  [ "$side" -ge 64 ] || { echo "error: ${target} MB is too small for this picture" >&2; exit 5; }
done

[ -n "$out" ] || out="$(dirname "$in")/$stem (under ${target} MB).$ext"
if [ -e "$out" ]; then
  o_stem="${out%.*}"; o_ext="${out##*.}"; n=2
  while [ -e "$o_stem $n.$o_ext" ]; do n=$((n+1)); done
  out="$o_stem $n.$o_ext"
fi
mv -n "$best" "$out"
[ -e "$out" ] || { echo "error: could not save $out" >&2; exit 7; }
printf 'OUTPUT=%s  SIZE_MB=%s  PIXELS=%sx%s (was %sx%s)  QUALITY=%s\n' "$out" \
  "$(awk -v b="$(stat -f %z "$out")" 'BEGIN{printf "%.2f", b/1000000}')" "$(prop pixelWidth "$out")" "$(prop pixelHeight "$out")" "$w" "$h" "$best_q"
"""#,
        ]),
        Bundled(name: "documents", files: [
            "SKILL.md": #"""
---
name: documents
description: Trigger for documents and spreadsheets — convert between TXT, RTF, DOC/DOCX, ODT, HTML, Markdown and PDF; make a nicely formatted Word file; read, sum or summarise Excel/Numbers/CSV tables; merge, split or extract pages from PDFs; get text out of PDFs or Word files.
---
# Documents, tables, PDF — tested recipes

## Reading (no install)
- To READ a PDF, DOCX, RTF or text file use the read_file tool: it already converts them to text.
- CSV: read_file, or Python's built-in `csv` module.
- XLSX/XLS: openpyxl or pandas in the Magic Python environment (see the rules):
  `"$MAGIC_VENV/bin/pip" install openpyxl` once, then a short script in $MAGIC_TMP that prints the
  sheet names, the header row and only the rows you need — never dump a whole big sheet.
  Read values with `load_workbook(path, data_only=True, read_only=True)` (formulas → their values).
- Numbers files (.numbers): open with `osascript` + Numbers and export to CSV into $MAGIC_TMP
  (the app asks first), or ask the user to export.

## Markdown or text → a nicely formatted Word file (the usual ask)
Use the bundled script; it needs no system install (python-docx goes into the Magic environment
silently). Headings, nested lists, bold/italic, links, quotes, code, tables with a shaded header:
```
[ -x "$MAGIC_VENV/bin/python" ] || python3 -m venv "$MAGIC_VENV"
"$MAGIC_VENV/bin/pip" show python-docx >/dev/null 2>&1 || "$MAGIC_VENV/bin/pip" install -q python-docx
"$MAGIC_VENV/bin/python" "$MAGIC_SKILLS/documents/assets/md-to-docx.py" "IN.md"      # → IN.docx next to it
```
Options: `--font "Georgia" --size 12`, or an output path as the second argument. It never
replaces a file (adds " 2"). Prints `OUTPUT=…`. Use pandoc only when it is already installed
(`command -v pandoc`) or the user asks for it; do not install pandoc with Homebrew just for this.

## PDF → Word (nothing to install)
`osascript -l JavaScript "$MAGIC_SKILLS/documents/assets/pdf-to-docx.js" "IN.pdf"` makes IN.docx next to it with the
text, fonts, bold and paragraphs, and prints OUTPUT=…. Pictures and table lines are not carried over: say so in the
reply. textutil CANNOT read PDF, and a text file named .docx does not open in Word. If the user needs the tables or pictures
as well, use the pdf2docx package in the Magic Python environment (a bigger download) with a short script in $MAGIC_TMP.

## Other text conversions
macOS's own `textutil` converts between txt, rtf, rtfd, html, doc, docx, odt, wordml, webarchive:
`textutil -convert docx -output "OUT.docx" "IN.rtf"`; `textutil -convert txt -stdout "IN.docx"`.
- Formatting the script can't do (colours per speaker, timestamps in bold, page layout):
  python-docx in the Magic environment with your own short script in $MAGIC_TMP. If this is
  likely to be asked again, keep the script in $MAGIC_TOOLS (see the rules).
- DOCX/HTML/MD → PDF: textutil cannot make PDF and `cupsfilter` produces empty files on current
  macOS. Options in order: Google Chrome if installed —
  `"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --disable-gpu --no-pdf-header-footer --print-to-pdf="OUT.pdf" "file:///abs/IN.html"`
  (convert DOCX/MD to HTML first with textutil/pandoc); LibreOffice if installed —
  `soffice --headless --convert-to pdf --outdir "DIR" "IN.docx"`; Pages/Word via osascript.
  LibreOffice is a ~1 GB install: ask the user in words before installing it.

## PDF pages
Ready script, nothing to install (macOS's own PDFKit). OUT must be a new name; page numbers start at 1:
- Join PDFs (pictures too), in the user's order:
  `osascript -l JavaScript "$MAGIC_SKILLS/documents/assets/pdf-tool.js" merge "OUT.pdf" "A.pdf" "B.pdf"`
- Take out or reorder pages: `… pdf-tool.js" pages "OUT.pdf" "IN.pdf" 3-7,1` (one call per part to split).
- Turn pages: `… pdf-tool.js" rotate "OUT.pdf" "IN.pdf" 90` (add `2-4` for some pages only).
- Page count: `… pdf-tool.js" info "IN.pdf"`.
- Make a scanned PDF smaller: `brew install ghostscript` (a step of its own), then
  `gs -sDEVICE=pdfwrite -dPDFSETTINGS=/ebook -dNOPAUSE -dBATCH -dQUIET -sOutputFile="OUT.pdf" "IN.pdf"`.
- Scanned PDF without text: say that the pages are pictures and text recognition is needed.

## Answering about a table
Find the right sheet and rows with a small script, print only what you need, then answer with the
numbers AND where they come from (sheet, row/column). Keep the currency and number format of the
file.
"""#,
            "assets/pdf-to-docx.js": #"""
// pdf-to-docx.js: the text of a PDF as an editable Word file, with macOS's own tools; nothing to install.
//   osascript -l JavaScript pdf-to-docx.js IN.pdf [OUT.docx]
// Keeps fonts, sizes, bold, colours and pages; joins the lines of a paragraph again. Pictures and the
// lines of tables are not carried over. An existing file is never replaced.
ObjC.import('PDFKit'); ObjC.import('AppKit');

// macOS fills the error output with notes about fonts; only this script's own words should be seen.
ObjC.bindFunction('dup', ['int', ['int']]); ObjC.bindFunction('dup2', ['int', ['int', 'int']]); ObjC.bindFunction('open', ['int', ['char *', 'int']]);
function run(argv) {
  const errors = $.dup(2);
  $.dup2($.open('/dev/null', 1), 2);
  try { return convert(argv); } finally { $.dup2(errors, 2); }
}

function convert(argv) {
  const files = $.NSFileManager.defaultManager;
  const full = p => $.NSURL.fileURLWithPath($(p).stringByStandardizingPath).path.js;
  if (!argv.length) throw new Error('usage: pdf-to-docx.js IN.pdf [OUT.docx]');
  const src = full(argv[0]), doc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(src));
  if (doc.isNil()) throw new Error('cannot open as PDF: ' + argv[0]);
  if (doc.isLocked) throw new Error('needs a password: ' + argv[0]);
  let stem = argv[1] ? full(argv[1]) : src;
  stem = stem.replace(/\.(docx?|pdf)$/i, '');
  let out = stem + '.docx';
  for (let n = 2; files.fileExistsAtPath(out); n++) out = stem + ' ' + n + '.docx';

  const all = $.NSMutableAttributedString.alloc.init;
  let letters = 0, empty = 0;
  for (let i = 0; i < doc.pageCount; i++) {
    const text = doc.pageAtIndex(i).attributedString;
    const page = text.isNil() ? $.NSMutableAttributedString.alloc.init : text.mutableCopy;
    const s = page.string.js, here = (s.match(/[\p{L}\p{N}]/gu) || []).length;
    letters += here; if (!here) empty++;
    // Where each line ends, and whether the next one goes on with the same sentence.
    const lines = []; let at = 0;
    for (const l of s.split('\n')) { lines.push({ at, l }); at += l.length + 1; }
    const long = lines.map(x => x.l.trim().length).filter(x => x).sort((a, b) => a - b);
    const usual = long.length ? long[Math.floor((long.length - 1) * 0.8)] : 0;
    const size = p => { const f = page.attributeAtIndexEffectiveRange('NSFont', p, null); return f.isNil() ? 0 : f.pointSize; };
    for (let k = lines.length - 2; k >= 0; k--) {
      const a = lines[k], b = lines[k + 1], x = a.l.trimEnd(), y = b.l.trimStart();
      if (!x || !y || usual < 40 || x.length < usual * 0.8) continue;
      if (/^([-–—•▪◦*·]|\(?[\p{L}\p{N}]{1,3}[.)])\s/u.test(y)) continue;
      if (/[.!?:]$/.test(x) && x.length < usual * 0.95) continue;
      if (Math.abs(size(a.at + x.length - 1) - size(b.at)) > 0.6) continue;
      const end = a.at + a.l.length, hyphen = /\p{Ll}[-\u00ad]$/u.test(x) && /^\p{Ll}/u.test(y);
      if (hyphen && /\u00ad$/.test(x)) page.replaceCharactersInRangeWithString($.NSMakeRange(a.at + x.length - 1, end - a.at - x.length + 2), '');
      else page.replaceCharactersInRangeWithString($.NSMakeRange(a.at + x.length, end - a.at - x.length + 1), hyphen ? '' : ' ');
    }
    if (i > 0) all.mutableString.appendString('\n\f');
    all.appendAttributedString(page);
  }
  if (!letters) throw new Error('the PDF has no text, its ' + doc.pageCount + ' page(s) are pictures (a scan). Text recognition is needed; no file was made');
  const style = $.NSMutableParagraphStyle.alloc.init; style.paragraphSpacing = 5;
  all.addAttributeValueRange('NSParagraphStyle', style, $.NSMakeRange(0, Number(all.length)));
  const kind = $.NSDictionary.dictionaryWithObjectForKey('NSOfficeOpenXML', 'DocumentType');
  const data = all.dataFromRangeDocumentAttributesError($.NSMakeRange(0, Number(all.length)), kind, null);
  if (data.isNil() || !data.writeToFileAtomically(out, false)) throw new Error('could not write: ' + out);
  return 'OUTPUT=' + out + '  PAGES=' + doc.pageCount + '  LETTERS=' + letters + (empty ? '  PAGES_WITHOUT_TEXT=' + empty : '')
    + '  (text with its look; tell the user that pictures and table lines are not carried over)';
}
"""#,
            "assets/pdf-tool.js": #"""
// pdf-tool.js: joins, splits and turns PDF pages with macOS's own PDFKit; nothing to install.
//   osascript -l JavaScript pdf-tool.js info   IN.pdf
//   osascript -l JavaScript pdf-tool.js merge  OUT.pdf IN1.pdf IN2.pdf …      (pictures work too)
//   osascript -l JavaScript pdf-tool.js pages  OUT.pdf IN.pdf 1-3,7           (keeps this order)
//   osascript -l JavaScript pdf-tool.js rotate OUT.pdf IN.pdf 90 [1-3,7]      (90, 180 or 270)
// OUT must not exist yet.
ObjC.import('PDFKit'); ObjC.import('AppKit');

function path(p) { return $(p).stringByStandardizingPath.js }
function url(p) { return $.NSURL.fileURLWithPath(path(p)) }
function open(p) {
  const d = $.PDFDocument.alloc.initWithURL(url(p));
  if (d.isNil()) throw new Error('cannot open as PDF: ' + p);
  if (d.isLocked) throw new Error('needs a password: ' + p);
  return d;
}
function list(spec, count) {
  if (!spec) return Array.from({ length: count }, (_, i) => i);
  const out = [];
  for (const part of spec.split(',')) {
    const m = part.trim().match(/^(\d+)(?:-(\d+)?)?$/);
    if (!m) throw new Error('not a page range: ' + part);
    const from = +m[1], to = m[2] ? +m[2] : part.includes('-') ? count : from;
    if (from < 1 || to > count || from > to) throw new Error('pages ' + part + ' are not in a PDF of ' + count + ' pages');
    for (let i = from; i <= to; i++) out.push(i - 1);
  }
  return out;
}
function save(doc, out) {
  if ($.NSFileManager.defaultManager.fileExistsAtPath(path(out))) throw new Error('already exists: ' + out);
  $.NSFileManager.defaultManager.createDirectoryAtURLWithIntermediateDirectoriesAttributesError(url(out).URLByDeletingLastPathComponent, true, $(), $());
  if (!doc.writeToURL(url(out))) throw new Error('could not write: ' + out);
  return out + ': ' + doc.pageCount + ' pages';
}

function run(argv) {
  const [what, ...a] = argv;
  if (what === 'info') { const d = open(a[0]); return a[0] + ': ' + d.pageCount + ' pages'; }
  if (a.length < 2) throw new Error('usage: info IN | merge OUT IN… | pages OUT IN RANGES | rotate OUT IN DEGREES [RANGES]');
  const result = $.PDFDocument.alloc.init;
  if (what === 'merge') {
    for (const p of a.slice(1)) {
      if (/\.pdf$/i.test(p)) {
        const d = open(p);
        for (let i = 0; i < d.pageCount; i++) result.insertPageAtIndex(d.pageAtIndex(i).copy, result.pageCount);
      } else {
        const img = $.NSImage.alloc.initWithContentsOfURL(url(p));
        if (img.isNil()) throw new Error('cannot open: ' + p);
        result.insertPageAtIndex($.PDFPage.alloc.initWithImage(img), result.pageCount);
      }
    }
  } else if (what === 'pages') {
    const d = open(a[1]);
    for (const i of list(a[2], d.pageCount)) result.insertPageAtIndex(d.pageAtIndex(i).copy, result.pageCount);
  } else if (what === 'rotate') {
    const d = open(a[1]), turn = parseInt(a[2]), which = list(a[3], d.pageCount);
    if (![90, 180, 270].includes(turn)) throw new Error('turn by 90, 180 or 270');
    for (let i = 0; i < d.pageCount; i++) {
      const p = d.pageAtIndex(i).copy;
      if (which.includes(i)) p.rotation = (p.rotation + turn) % 360;
      result.insertPageAtIndex(p, result.pageCount);
    }
  } else throw new Error('unknown: ' + what);
  return save(result, a[0]);
}
"""#,
            "assets/md-to-docx.py": #"""
#!/usr/bin/env python3
"""md-to-docx.py — a nicely formatted Word document from Markdown or plain text.

    python md-to-docx.py INPUT [OUTPUT] [--font "Calibri"] [--size 11]

Headings (#…######), bullet and numbered lists (nested by indent), **bold**, *italic*,
`code`, [links](url), > quotes, ``` code blocks ```, | tables |, --- rules.
Plain text: the first short line becomes the title, blank lines separate paragraphs.
OUTPUT defaults to "<name>.docx" next to the input; an existing file is never replaced
(" 2", " 3"… is added). Needs python-docx. Prints OUTPUT=<path>.
"""
import os, re, sys

try:
    from docx import Document
    from docx.enum.table import WD_TABLE_ALIGNMENT
    from docx.oxml import OxmlElement
    from docx.oxml.ns import qn
    from docx.shared import Pt, RGBColor
except ImportError:
    sys.exit("error: python-docx is missing: \"$MAGIC_VENV/bin/pip\" install -q python-docx")


def free_name(path):
    if not os.path.exists(path):
        return path
    stem, ext = os.path.splitext(path)
    n = 2
    while os.path.exists(f"{stem} {n}{ext}"):
        n += 1
    return f"{stem} {n}{ext}"


INLINE = re.compile(r"(\*\*\*[^*]+\*\*\*|\*\*[^*]+\*\*|__[^_]+__|\*[^*\s][^*]*\*|_[^_\s][^_]*_|`[^`]+`|\[[^\]]+\]\([^)]+\))")


def add_inline(par, text, bold=False):
    for part in INLINE.split(text):
        if not part:
            continue
        run_bold, italic, code, link = bold, False, False, None
        if part.startswith("***") and part.endswith("***"):
            part, run_bold, italic = part[3:-3], True, True
        elif (part.startswith("**") and part.endswith("**")) or (part.startswith("__") and part.endswith("__")):
            part, run_bold = part[2:-2], True
        elif len(part) > 2 and ((part[0] == part[-1] == "*") or (part[0] == part[-1] == "_")):
            part, italic = part[1:-1], True
        elif part.startswith("`") and part.endswith("`"):
            part, code = part[1:-1], True
        elif part.startswith("[") and "](" in part:
            label, url = part[1:].split("](", 1)
            part, link = label, url[:-1]
        run = par.add_run(part)
        run.bold, run.italic = run_bold or None, italic or None
        if code:
            run.font.name = "Menlo"
            run.font.size = Pt(9.5)
        if link:
            run.font.color.rgb = RGBColor(0x1F, 0x5F, 0xBF)
            run.underline = True


def shade(cell, hex_fill):
    tcPr = cell._tc.get_or_add_tcPr()
    shd = OxmlElement("w:shd")
    shd.set(qn("w:val"), "clear")
    shd.set(qn("w:color"), "auto")
    shd.set(qn("w:fill"), hex_fill)
    tcPr.append(shd)


def add_table(doc, rows):
    cells = [[c.strip() for c in r.strip().strip("|").split("|")] for r in rows]
    cells = [r for r in cells if not all(re.fullmatch(r":?-{2,}:?", c or "--") for c in r)]
    if not cells:
        return
    width = max(len(r) for r in cells)
    table = doc.add_table(rows=len(cells), cols=width)
    table.style = "Table Grid"
    table.alignment = WD_TABLE_ALIGNMENT.CENTER
    for i, r in enumerate(cells):
        for j in range(width):
            cell = table.cell(i, j)
            cell.text = ""
            add_inline(cell.paragraphs[0], r[j] if j < len(r) else "", bold=(i == 0))
            if i == 0:
                shade(cell, "DCE6F2")
    doc.add_paragraph()


def hr(doc):
    p = doc.add_paragraph()
    pPr = p._p.get_or_add_pPr()
    bdr = OxmlElement("w:pBdr")
    bottom = OxmlElement("w:bottom")
    for k, v in (("w:val", "single"), ("w:sz", "6"), ("w:space", "1"), ("w:color", "AAAAAA")):
        bottom.set(qn(k), v)
    bdr.append(bottom)
    pPr.append(bdr)


def convert(src, dst, font, size):
    text = open(src, encoding="utf-8", errors="replace").read().replace("\r\n", "\n")
    doc = Document()
    normal = doc.styles["Normal"]
    normal.font.name = font
    normal.font.size = Pt(size)
    normal.element.rPr.rFonts.set(qn("w:eastAsia"), font)
    for lvl in range(1, 4):
        st = doc.styles[f"Heading {lvl}"]
        st.font.name = font
        st.font.color.rgb = RGBColor(0x1F, 0x3A, 0x5F)

    is_md = src.lower().endswith((".md", ".markdown")) or re.search(r"^(#{1,6} |\s*[-*+] |\s*\d+[.)] |\|)", text, re.M)
    lines = text.split("\n")
    if not is_md:
        blocks = [b.strip() for b in re.split(r"\n\s*\n", text) if b.strip()]
        if blocks and len(blocks[0]) < 90 and "\n" not in blocks[0]:
            doc.add_heading(blocks.pop(0), level=0)
        for b in blocks:
            add_inline(doc.add_paragraph(), " ".join(l.strip() for l in b.split("\n")))
        doc.save(dst)
        return

    i, para = 0, []

    def flush():
        if para:
            add_inline(doc.add_paragraph(), " ".join(para))
            para.clear()

    title_used = False
    while i < len(lines):
        line = lines[i]
        s = line.strip()
        if s.startswith("```"):
            flush()
            i += 1
            code = []
            while i < len(lines) and not lines[i].strip().startswith("```"):
                code.append(lines[i])
                i += 1
            p = doc.add_paragraph()
            run = p.add_run("\n".join(code))
            run.font.name, run.font.size = "Menlo", Pt(9.5)
            i += 1
            continue
        if s.startswith("|"):
            flush()
            rows = []
            while i < len(lines) and lines[i].strip().startswith("|"):
                rows.append(lines[i])
                i += 1
            add_table(doc, rows)
            continue
        m = re.match(r"^(#{1,6})\s+(.*)", s)
        if m:
            flush()
            level = len(m.group(1))
            if level == 1 and not title_used:
                doc.add_heading(m.group(2).strip("# "), level=0)
                title_used = True
            else:
                doc.add_heading(m.group(2).strip("# "), level=min(level - (1 if title_used else 0), 9) or 1)
            i += 1
            continue
        m = re.match(r"^(\s*)([-*+]|\d+[.)])\s+(.*)", line)
        if m:
            flush()
            depth = min(len(m.group(1).replace("\t", "    ")) // 2, 2)
            numbered = m.group(2)[0].isdigit()
            style = ("List Number" if numbered else "List Bullet") + ("" if depth == 0 else f" {depth + 1}")
            item = re.sub(r"^\[( |x|X)\]\s+", lambda k: "☑ " if k.group(1).lower() == "x" else "☐ ", m.group(3))
            add_inline(doc.add_paragraph(style=style), item)
            i += 1
            continue
        if re.fullmatch(r"(-{3,}|\*{3,}|_{3,})", s):
            flush()
            hr(doc)
            i += 1
            continue
        if s.startswith(">"):
            flush()
            p = doc.add_paragraph(style="Intense Quote")
            add_inline(p, s.lstrip("> "))
            i += 1
            continue
        if not s:
            flush()
        else:
            para.append(s)
        i += 1
    flush()
    doc.save(dst)


def main():
    args = sys.argv[1:]
    font, size, pos = "Calibri", 11.0, []
    k = 0
    while k < len(args):
        if args[k] == "--font" and k + 1 < len(args):
            font, k = args[k + 1], k + 2
        elif args[k] == "--size" and k + 1 < len(args):
            size, k = float(args[k + 1]), k + 2
        else:
            pos.append(args[k])
            k += 1
    if not pos or not os.path.isfile(pos[0]):
        sys.exit(__doc__)
    src = os.path.abspath(pos[0])
    dst = pos[1] if len(pos) > 1 else os.path.splitext(src)[0] + ".docx"
    dst = free_name(os.path.abspath(dst))
    convert(src, dst, font, size)
    print(f"OUTPUT={dst}")


if __name__ == "__main__":
    main()
"""#,
        ]),
    ]
}
