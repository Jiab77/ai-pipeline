#!/usr/bin/env bash
# shellcheck shell=bash
# ==============================================================================
# plugins/avatar/clips/make.sh — From the videos of a character to its clips
# ==============================================================================
# Removes the flat background and repairs what video models get wrong: camera
# zoom, repeated images, end pose. Writes the clips that avatar.sh plays.
# It generates nothing and never pays: make the portrait and the videos first,
# as explained in skills/avatar-animation/SKILL.md.
#
# Author: Jiab77
# Collaborator: Claude
# Version: 0.1.0
#
# Dependencies: ffmpeg (with libvpx-vp9 and ffprobe), awk, od
# Uses Bash 3.2-compatible syntax. No installation or network.
# ==============================================================================

# Options
[[ -e $HOME/.debug ]] && set -x
set -uo pipefail

# Config
WIDTH=310 HEIGHT=420       # Size of the clips, the one avatar.sh shows by default
RATE=24                    # Images per second

# Internals
WORK=''                    # Private folder for the images, removed at the end
KEY=''                     # The filter that makes the background transparent
CUTTING=''                 # Filters that remove the background, set by avatar_background
BACKGROUND=''              # Its color, measured in a corner of the picture
STILL=''                   # First filters of the graph, set by avatar_still
FEET=false
SWING=false

# Helpers
fail() { printf '%s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "Missing dependency: $1 (no installation attempted)"; }
number() { [[ $1 =~ ^[0-9]+$ ]] || fail "Not an image number: $1"; }
decimal() { [[ $1 =~ ^[0-9]+(\.[0-9]+)?$ && $1 =~ [1-9] ]] || fail "Not a positive number: $1"; }

# Functions
usage() {
  cat <<'USAGE'
Usage: make.sh <command>

  start <portrait> <start.png>          Flat background and right margins: the picture to animate
  look  <video> <sheet.png> [step]      One image out of 4 (or [step]), to choose the numbers below;
                                        for a finished clip, also tells which sides are cut
  cut   <video> <clip> <idle|mood|plain>
                                        idle:  forward, then backward
                                        mood:  the last images melt into the first one (floating)
                                        plain: as it is (standing, with --feet)
  talk  <video> <clip> [open closed] [slowdown]
                                        Calm talking loop, 1.7 times slower. With two image numbers
                                        (mouth closed and eyes open, then the eyes closed just before),
                                        a single blink per loop
  hold  <video> <clip> <arrived> [seconds]
                                        A gesture (0.85 second), its pose, then the way back; prints
                                        the part to repeat while the pose is held
  steps <video>                         Walking: where the steps repeat (start, end, difference)
  walk  <video> <folder> <left|right> <start> <end> [speed]
                                        Walking: the three clips of one side

Options:
  --feet   Undoes the slow camera zoom, measured on the feet of a standing character
  --swing  Walking without legs: the step goes forward, then backward

The background must be one flat color, magenta or green. Images are counted from 0.
USAGE
}

# Measures the background and prepares its removal
avatar_background() {
  local hex r g b key clean spill
  hex=$(ffmpeg -v error -i "$1" -vf "crop=16:16:8:8,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo - | od -An -tx1 | tr -d ' \n')
  [[ ${#hex} -eq 6 ]] || fail "Unreadable picture or video: $1"
  BACKGROUND=0x$hex r=$(( 16#${hex:0:2} )) g=$(( 16#${hex:2:2} )) b=$(( 16#${hex:4:2} ))

  # colorkey also compares the brightness: on green it eats cyan eyes and white reflections, chromakey does not
  if (( g > r + 60 && g > b + 60 )); then
    key="format=yuva444p,chromakey=$BACKGROUND:0.10:0.05"
    # Only the green above both red and blue is background: skin and cyan keep their color.
    # Stricter on the last 3 pixels before the edge, where the background shines on the hair
    spill="min(min(alpha(X-3,Y),alpha(X+3,Y)),min(alpha(X,Y-3),alpha(X,Y+3)))"
    spill="if(gt($spill,250),max(r(X,Y),b(X,Y)),max(b(X,Y),(2*r(X,Y)+b(X,Y))/3))"
    clean="format=gbrap,geq=r='r(X,Y)':g='min(g(X,Y),$spill)':b='b(X,Y)':a='alpha(X,Y)'"
  elif (( r > g + 60 && b > g + 60 )); then
    key="format=rgba,colorkey=$BACKGROUND:0.30:0.10"
    # Where red and blue both exceed green, the excess is background
    spill="max(0,min(r(X,Y),b(X,Y))-g(X,Y))"
    clean="format=gbrap,geq=r='r(X,Y)-$spill':g='g(X,Y)':b='b(X,Y)-$spill':a='alpha(X,Y)'"
  else
    fail "The background is neither magenta nor green: $BACKGROUND"
  fi
  KEY=$key
  # Take one pixel off the edge and soften it, scale, clean the color left on the edge
  CUTTING="$key,split[c][k];[k]alphaextract,erosion,gblur=sigma=0.7[a];[c][a]alphamerge"
  CUTTING+=",scale=$WIDTH:$HEIGHT:flags=lanczos,$clean,format=yuva420p,setsar=1"
}

# The video as it is or, with --feet, without the slow zoom that models add to a fixed camera
avatar_still() {
  local size zoom
  STILL="[0:v:0]fps=$RATE"
  [[ $FEET == true ]] || return 0

  size=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$1" | head -n 1)
  # Zoom per image: how far the feet moved away from the center between the first and the last image
  zoom=$(ffmpeg -hide_banner -i "$1" -map 0:v:0 -vf "fps=$RATE,$KEY,alphaextract,bbox=min_val=128" -f null - 2>&1 |
    sed -n 's/.* y2:\([0-9]*\) .*/\1/p' |
    awk -v c="$(( ${size#*x} / 2 ))" 'NR == 1 { a = $1 } { z = $1 } END { if (NR > 1 && a != c) printf "%.8f", ((z - c) / (a - c) - 1) / (NR - 1) }')
  [[ -n $zoom ]] || fail "No character found in $1"
  zoom="(1+($zoom)*n)"
  STILL+=",scale=w='iw/$zoom':h='ih/$zoom':eval=frame:flags=lanczos[s];color=c=$BACKGROUND:s=$size:r=${RATE}[bg]"
  STILL+=";[bg][s]overlay=(W-w)/2:(H-h)/2:shortest=1:format=gbrp"
}

# <clip> <filters before the cutting> <filters after it> <inputs...>
avatar_encode() {
  local clip=$1 before=$2 after=$3
  shift 3
  ffmpeg -v error -y "$@" -filter_complex "$before,$CUTTING${after}[v]" -map '[v]' -an -map_metadata -1 \
    -c:v libvpx-vp9 -pix_fmt yuva420p -crf 24 -b:v 0 -row-mt 1 -cpu-used 2 -auto-alt-ref 0 "$clip" \
    || fail "ffmpeg could not make $clip"
  printf 'Clip created: %s\n' "$clip"
}

# Every image of the video in WORK/images; twice the size of the clips is enough. LAST: number of the last one
avatar_images() {
  local images
  avatar_still "$1"
  mkdir "$WORK/images" || exit 1
  ffmpeg -v error -y -i "$1" -filter_complex "${STILL},scale=$(( WIDTH * 2 )):$(( HEIGHT * 2 )):flags=lanczos[v]" -map '[v]' \
    -start_number 0 "$WORK/images/%04d.png" || fail "ffmpeg could not read $1"
  images=("$WORK/images/"*.png)
  LAST=$(( ${#images[@]} - 1 ))
  (( LAST > 8 )) || fail "Too short: $1"
}

# <clip> <end in ms>, with one "image ms" per line on stdin: places the images in time and draws the missing ones
avatar_retime() {
  local clip=$1 end=$2 image ms count=0 times=''
  mkdir "$WORK/timed" || exit 1
  while read -r image ms; do
    cp "$WORK/images/$(printf '%04d' "$image").png" "$WORK/timed/$(printf '%04d' "$count").png" || exit 1
    times+="+eq(N,$count)*$ms"
    count=$(( count + 1 ))
  done
  avatar_encode "$clip" "[0:v]settb=1/1000,setpts='${times#+}',minterpolate=fps=$RATE:mi_mode=mci:mc_mode=aobmc:me_mode=bidir:vsbmc=1,trim=end=${end}ms" \
    '' -framerate "$RATE" -i "$WORK/timed/%04d.png"
}

avatar_first() {
  local portrait=$1 picture=$2 x1 x2 y1 y2 w h x y
  read -r x1 x2 y1 y2 < <(ffmpeg -hide_banner -i "$portrait" -vf "$KEY,alphaextract,bbox=min_val=128" -f null - 2>&1 |
    sed -n 's/.* x1:\([0-9]*\) x2:\([0-9]*\) y1:\([0-9]*\) y2:\([0-9]*\) .*/\1 \2 \3 \4/p' | head -n 1)
  [[ -n ${y2:-} ]] || fail "No character found in $portrait"
  # 78 % of the height or 74 % of the width, whichever comes first, a little more room above than below
  read -r w h x y < <(awk -v a="$x1" -v b="$x2" -v c="$y1" -v d="$y2" 'BEGIN {
    h = (d - c) / 0.78; if ((b - a) / 0.74 / 0.75 > h) h = (b - a) / 0.74 / 0.75
    w = h * 0.75; printf "%d %d %d %d\n", w, h, (a + b) / 2 - w / 2, d + 0.09 * h - h }')
  ffmpeg -v error -y -i "$portrait" -filter_complex "[0:v]$KEY,format=rgba,pad=iw*3:ih*3:iw:ih:color=black@0,crop=$w:$h:$x+iw/3:$y+ih/3,scale=768:1024:flags=lanczos[c];color=c=$BACKGROUND:s=768x1024[b];[b][c]overlay=format=rgb" \
    -frames:v 1 "$picture" || fail "ffmpeg could not make $picture"
  printf 'Picture created: %s (background %s)\n' "$picture" "$BACKGROUND"
}

avatar_look() {
  local video=$1 sheet=$2 step=${3:-4} graph side name w h x y hits input r b back=0xFF8800
  number "$step" ; (( step )) || fail 'The step starts at 1'
  input=(-i "$video") graph="[0:v:0]fps=$RATE"
  if [[ $video == *.webm ]]; then
    # On a bright color: dark, white and grey hide half-transparent eyes and reflections
    input=(-c:v libvpx-vp9 -i "$video")
    # Orange, or turquoise when the character has more red than blue: orange would hide a fox
    read -r r _ b < <(ffmpeg -v error "${input[@]}" -frames:v 1 -vf 'format=rgba,premultiply=inplace=1,scale=1:1:flags=area,format=rgb24' -f rawvideo - | od -An -tu1)
    (( r > b )) && back=0x00B8D9
    graph="color=$back:s=${WIDTH}x${HEIGHT}:r=${RATE}[o];[o][0:v:0]overlay=shortest=1"
  fi
  ffmpeg -v error -y "${input[@]}" -filter_complex "$graph,select=not(mod(n\,$step)),scale=-2:260,tile=8x12:padding=4[v]" \
    -map '[v]' -frames:v 1 "$sheet" || fail "ffmpeg could not make $sheet"
  printf 'Sheet created: %s (8 images per row: 0, %s, %s...)\n' "$sheet" "$step" "$(( step * 2 ))"
  [[ $video == *.webm ]] || return 0

  for side in "top:$WIDTH:3:0:0" "bottom:$WIDTH:3:0:$(( HEIGHT - 3 ))" "left:3:$HEIGHT:0:0" "right:3:$HEIGHT:$(( WIDTH - 3 )):0"; do
    IFS=: read -r name w h x y <<<"$side"
    hits=$(ffmpeg -v error "${input[@]}" -vf "alphaextract,crop=$w:$h:$x:$y,signalstats,metadata=print:key=lavfi.signalstats.YMAX:file=-" -f null - |
      awk -F= '/YMAX/ && $2 > 128 { n++ } END { print n + 0 }')
    (( hits )) && printf 'Cut at the %s: %s images\n' "$name" "$hits"
  done
  return 0
}

avatar_cut() {
  local video=$1 clip=$2 mode=$3 count at after=''
  avatar_still "$video"
  case $mode in
    idle) after=",split[f][b];[b]reverse,trim=start_frame=1,setpts=PTS-STARTPTS[r];[f][r]concat=n=2:v=1:a=0" ;;
    mood)
      count=$(ffprobe -v error -select_streams v:0 -count_packets -show_entries stream=nb_read_packets -of csv=p=0 "$video" | head -n 1 | tr -dc '0-9')
      at=$(awk -v n="$count" -v r="$RATE" 'BEGIN { printf "%.4f", (n - 11) / r }')
      after=",split[f][s1];[s1]trim=end_frame=1,loop=loop=11:size=1:start=0,setpts=N/$RATE/TB,fps=${RATE}[end]"
      after+=";[f][end]xfade=transition=fade:duration=0.4:offset=$at"
    ;;
    plain) ;;
    *) fail "Unknown mode: $mode (idle, mood or plain)" ;;
  esac
  avatar_encode "$clip" "$STILL" "$after" -i "$video"
}

# Turns back on the last image and where the eyes are closed: one blink, and no joint to hide
avatar_talk() {
  local video=$1 clip=$2 open=0 closed=0 slow=1.7
  case $# in
    2) ;;
    3) slow=$3 ;;
    *) open=$3 closed=$4 slow=${5:-$slow} ;;
  esac
  number "$open" ; number "$closed" ; decimal "$slow"
  avatar_images "$video"
  (( closed <= open && open < LAST )) || fail "The eyes must close before image $open, in a video that ends at image $LAST"

  awk -v s="$open" -v c="$closed" -v n="$LAST" -v k="$slow" -v r="$RATE" '
    function place(i) { print (i > n ? n : i), int(t++ * k * 1000 / r) }
    BEGIN {
      for (i = s; i <= n; i++) place(i)
      for (i = n - 1; i >= c; i--) place(i)
      for (i = c + 1; i <= s + 8; i++) place(i)     # A little more than the loop, cut off at the end
    }' > "$WORK/list" || exit 1
  avatar_retime "$clip" "$(awk -v n="$(( 2 * (LAST - closed) ))" -v k="$slow" -v r="$RATE" 'BEGIN { printf "%d", n * k * 1000 / r }')" < "$WORK/list"
}

# Video models repeat images in the middle of a movement: these are dropped, and the others are placed in time
# by how much really moves, slowly at both ends
avatar_hold() {
  local video=$1 clip=$2 arrived=$3 seconds=${4:-0.85} end
  number "$arrived" ; decimal "$seconds"
  avatar_images "$video"
  (( arrived > 1 && arrived < LAST )) || fail "The pose must be reached between image 2 and image $LAST"

  ffmpeg -v error -framerate "$RATE" -start_number 0 -i "$WORK/images/%04d.png" \
    -vf "scale=-2:120,format=gray,tblend=all_mode=difference,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-" -f null - |
    awk -F= -v R="$arrived" -v T="$seconds" -v r="$RATE" '
      /YAVG/ { moved[n++] = $2 }                     # From image n to image n+1
      END {
        for (i = 0; i < R; i++) all += moved[i]
        for (i = 1; i <= R; i++) {
          sum += moved[i - 1]
          if (moved[i - 1] >= all / R / 4 || i == R) { image[++k] = i; done[k] = sum }
        }
        for (j = 1; j < k; j++) {                    # When 3t2 - 2t3 reaches this part of the movement
          low = 0; high = 1
          for (i = 0; i < 40; i++) { t = (low + high) / 2; if (3 * t * t - 2 * t * t * t < done[j] / all) low = t; else high = t }
          at[j] = low * T
        }
        at[k] = T
        for (j = 0; j <= k; j++) print image[j] + 0, int(at[j] * 1000)
        for (i = R + 1; i <= n; i++) print i, int((T + ++held * 1.8 / r) * 1000)    # The pose, 1.8 times slower
        for (i = n - 1; i >= R; i--) print i, int((T + ++held * 1.8 / r) * 1000)
        back = T + held * 1.8 / r
        for (j = k - 1; j >= 0; j--) print image[j] + 0, int((back + T - at[j]) * 1000)
        for (i = 1; i <= 4; i++) print 0, int((back + T + i / r) * 1000)
      }' > "$WORK/list" || fail "No movement found in $video"
  end=$(tail -n 5 "$WORK/list" | head -n 1) end=${end#* }
  avatar_retime "$clip" "$end" < "$WORK/list"
  awk -v T="$seconds" -v e="$end" 'BEGIN { printf "Pose to repeat: from %.2f to %.2f seconds\n", T + 0.1, e / 1000 - T - 0.15 }'
}

avatar_steps() {
  ffmpeg -v error -i "$1" -vf "fps=$RATE,scale=34:46,format=gray" -f rawvideo - | od -An -v -tu1 | awk '
    BEGIN { size = 34 * 46 }
    { for (k = 1; k <= NF; k++) { image[int(c / size), c % size] = $k; c++ } }
    function gap(a, b,   k, x, sum) { for (k = 0; k < size; k++) { x = image[a, k] - image[b, k]; sum += x * x } return sum / size }
    END {
      total = int(c / size)
      for (s = 40; s <= total - 17; s += 2) for (e = s + 16; e <= s + 48 && e < total; e++) {
        g = gap(s, e); half = gap(s, int((s + e) / 2)); b = int(s / 12)
        # Something must move in between, or it is standing still; one line for each half second of start
        if (half > 4 * g && (!(b in best) || g < best[b])) { best[b] = g; line[b] = s " " e " " g }
      }
      for (b in line) print line[b]
    }' | sort -n
}

avatar_walk() {
  local video=$1 folder=$2 side=$3 s=$4 e=$5 speed=${6:-1} at steps
  [[ $side == left || $side == right ]] || fail "Unknown side: $side (left or right)"
  number "$s" ; number "$e" ; decimal "$speed"
  (( s >= 4 && e > s + 4 )) || fail 'The step must start at image 4 or later, and last more than 4 images'
  mkdir -p "$folder" || exit 1

  avatar_encode "$folder/$side-turn.webm" "[0:v:0]fps=$RATE,trim=end_frame=$s,setpts=PTS/1.3,fps=$RATE" '' -i "$video"
  avatar_encode "$folder/$side-back.webm" "[0:v:0]fps=$RATE,trim=end_frame=$s,reverse,setpts=PTS/1.3,fps=$RATE" '' -i "$video"
  if [[ $SWING == true ]]; then
    steps="[0:v:0]fps=$RATE,trim=start_frame=$s:end_frame=$e,setpts=PTS-STARTPTS,split[f][b];[b]reverse,trim=start_frame=1,setpts=PTS-STARTPTS[r];[f][r]concat=n=2:v=1:a=0"
  else
    # The last 4 images of the step melt into the 4 that come before its start: the loop has no jump
    at=$(awk -v n="$(( e - s ))" -v r="$RATE" 'BEGIN { printf "%.4f", (n - 4) / r }')
    steps="[0:v:0]fps=$RATE,split[a0][b0];[a0]trim=start_frame=$s:end_frame=$e,setpts=PTS-STARTPTS,settb=1/$RATE,fps=${RATE}[a1];[b0]trim=start_frame=$(( s - 4 )):end_frame=$s,setpts=PTS-STARTPTS,settb=1/$RATE,fps=${RATE}[b1];[a1][b1]xfade=transition=fade:duration=0.1666:offset=$at"
  fi
  avatar_encode "$folder/$side-step.webm" "$steps,setpts=PTS/$speed,fps=$RATE" '' -i "$video"
}

# Composition root
avatar_make() {
  local cmd=${1:-} least most
  local -a args
  [[ $# -gt 0 ]] && shift
  args=()
  while (( $# )); do
    case $1 in
      --feet) FEET=true ;;
      --swing) SWING=true ;;
      -*) fail "Unknown option: $1" ;;
      *) args+=("$1") ;;
    esac
    shift
  done

  case $cmd in
    start) least=2 most=2 ;;
    look)  least=2 most=3 ;;
    cut)   least=3 most=3 ;;
    talk)  least=2 most=5 ;;
    hold)  least=3 most=4 ;;
    steps) least=1 most=1 ;;
    walk)  least=5 most=6 ;;
    ""|-h|--help|help) usage ; return 0 ;;
    *) usage >&2 ; return 2 ;;
  esac
  (( ${#args[@]} >= least && ${#args[@]} <= most )) || { usage >&2 ; return 2 ; }

  need ffmpeg ; need ffprobe ; need awk ; need od
  [[ -r ${args[0]} ]] || fail "Unreadable file: ${args[0]}"
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/aide-clips.XXXXXX") || exit 1
  trap 'rm -r -- "$WORK"' EXIT
  [[ $cmd == look || $cmd == steps ]] || avatar_background "${args[0]}"

  case $cmd in
    start) avatar_first "${args[@]}" ;;
    look)  avatar_look "${args[@]}" ;;
    cut)   avatar_cut "${args[@]}" ;;
    talk)  avatar_talk "${args[@]}" ;;
    hold)  avatar_hold "${args[@]}" ;;
    steps) avatar_steps "${args[@]}" ;;
    walk)  avatar_walk "${args[@]}" ;;
  esac
}

[[ ${BASH_SOURCE[0]} == "$0" ]] && avatar_make "$@"
