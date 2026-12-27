# 🐾 Desktop Pet — Making Your Own Character
> **AI Pipeline Skills Library** — From a text description to a living character on the desktop: portrait, clips, cutting, walking, checks.

---

## 1. Purpose and scope

The `pet` plugin plays short transparent clips in a small window above the desktop. It ships a few characters; this skill explains how to make another one, for example your own look.

You need an image model, an image-to-video model, `ffmpeg` with `libvpx-vp9`, and the plugin's own documentation: [`plugins/pet/pet.md`](../plugins/pet/pet.md) for the folder layout and the commands. The exact recipe of each shipped character, failures included, is in [`plugins/pet/clips/README.md`](../plugins/pet/clips/README.md).

**Models used so far**, as examples: seen on Venice in December 2026. Any equivalent works, names and prices change, so check before paying.

| Step | Model | Settings | Price seen |
| --- | --- | --- | --- |
| Portrait | `nano-banana-3` | ratio 3:4 | $0.13 |
| Clips, standing characters | `grok-imagine-1-5-lite-image-to-video` | 720p: `idle` 5 s, emotions 2 s, walking 6 s | $0.19, $0.08, $0.23 each |
| Clips, floating character | `grok-imagine-1-5-image-to-video-private` | 720p: `idle` 5 s, emotions 4 s | $0.82, $0.66 each |

With the first two, a complete character costs about $1.10 when nothing has to be redone, and something usually has to be. The third one costs four times more for the same length. In the pipeline: `create_image` for the portrait, then `create_video` with the portrait as `image`.

**Before you start:**

- Images and videos cost money. Tell the human how many you plan (one portrait, five clips, two more for walking) and wait for a yes. Ask again before redoing one.
- Create the character from a **text description only**, never from the photo of a real person.
- Work in the workspace, never in `plugins/`: finished clips in `data/pet/<name>/`, sources and scripts in `data/pet/<name>-work/`.
- Keep the prompts and the failed videos until the human is happy: they show what to change.

**Order of work:** portrait → `idle` → try it on screen → the other emotions → walking. Only `idle.webm` is required, so the human can say "yes, that's me" or "no" before you pay for the rest.

## 2. The portrait

Everything comes from this one image: a defect here is in every clip.

- **Portrait format, 3:4**, one character, whole body, facing the viewer, simple neutral pose.
- **Margins:** the character takes about 75 % of the height, with free space on all sides. It will jump, stretch and yawn: without margin, the picture cuts it.
- **One flat background color that the character does not have.** No floor, no shadow, no gradient. Both of these were used for real:

  | Background | For | Words in the prompt | Never on the character | In `cut.sh` (section 4) |
  | --- | --- | --- | --- | --- |
  | Magenta | most characters, green ones included | "solid pure magenta color (#FF00FF)" | pink, purple, magenta | `FRINGE=magenta`, `BG` close to `0xFF00FF` |
  | Green | violet, pink or purple ones | "pure chroma green color (#00FF00)" | green | `FRINGE=green`, `BG` close to `0x3EE74F` |

  The examples below say **magenta**: with a green background, replace the word everywhere, portrait and clips.
- **Glass, chrome and wet surfaces mirror the background.** Ask for "no reflection of the background on the character", and look at the result closely.
- Avoid thin loose parts (threads, sparks, smoke): they disappear when the background is removed.
- **You already have an avatar?** Start from it with `edit_image`, and ask only for the whole body and the flat background: the example below describes eyes and a pose that would change your look. Do not write "like a sticker": it adds a white outline. Check that no floor or shadow is left. (On Venice, `edit_image` refuses the `format` argument.)

A prompt that worked at the first try. Replace the first sentence, keep the rest, and adapt the background color:

> *A little crocheted cat, amigurumi style, chunky soft grey and white yarn with clearly visible crochet stitches, small pointed ears, short yarn whiskers, an upright tail visible behind it, holding a small ball of green yarn against its belly with both front paws.*
>
> Full body, standing, front view, facing the viewer, centered with a wide margin on every side, nothing cut off. Tiny cute mascot character, soft sculpted 3D look, warm light, big glossy black eyes, small gentle smile, suitable for young children. The background is one perfectly flat, uniform, solid pure **magenta** color (#FF00FF): no floor, no shadow, no gradient, no reflection of **magenta** on the character, crisp clean edges. No text, no letters, no logo. No pink, purple or **magenta** on the character.

With a green background, on a dark and shiny floating character, these words gave clean edges after two failures. A dark green tint still showed inside the glass, so look closely:

> The background is one flat uniform solid **green** from edge to edge. The character's own dark edge touches the **green** directly, with no outline and no border around it. Reflections on the head and body are white, blue or violet only.

One clear material (yarn, felt, folded paper, tin, clay) gives the character its style, and one object of its own (a ball, a lantern, a light bulb) gives it something to do in the clips.

Models rarely give the exact color you asked for. Measure it, the cutting needs the real one (`fb 01 fe` is written `0xFB01FE` below):

```bash
ffmpeg -v error -i portrait.png -vf "crop=16:16:8:8,scale=1:1,format=rgb24" -frames:v 1 -f rawvideo - | od -An -tx1
```

**Then prepare the starting picture.** The background of a generated portrait is never perfectly flat, and the margins are rarely right. This writes `start.png`: 768x1024, one single background color, the character at 78 % of the height. Animate this one, not the portrait:

```bash
#!/usr/bin/env bash
# start.sh <portrait.png> <background color> <magenta|green>: flat background and right margins -> start.png
set -euo pipefail
in=$1 BG=$2
if [[ $3 == green ]]; then key="format=yuva444p,chromakey=$BG:0.10:0.05"; else key="format=rgba,colorkey=$BG:0.30:0.10"; fi
read -r x1 x2 y1 y2 < <(ffmpeg -hide_banner -i "$in" -vf "$key,alphaextract,bbox=min_val=128" -f null - 2>&1 |
  sed -n 's/.* x1:\([0-9]*\) x2:\([0-9]*\) y1:\([0-9]*\) y2:\([0-9]*\) .*/\1 \2 \3 \4/p' | head -1)
# 78 % of the height or 74 % of the width, whichever comes first, a little more room above than below
read -r w h x y < <(awk -v a="$x1" -v b="$x2" -v c="$y1" -v d="$y2" 'BEGIN {
  h = (d - c) / 0.78; if ((b - a) / 0.74 / 0.75 > h) h = (b - a) / 0.74 / 0.75
  w = h * 0.75; printf "%d %d %d %d\n", w, h, (a + b) / 2 - w / 2, d + 0.09 * h - h }')
ffmpeg -v error -y -i "$in" -filter_complex "[0:v]$key,format=rgba,pad=iw*3:ih*3:iw:ih:color=black@0,crop=$w:$h:$x+iw/3:$y+ih/3,scale=768:1024:flags=lanczos[c];color=c=$BG:s=768x1024[b];[b][c]overlay=format=rgb" -frames:v 1 start.png
```

## 3. The clips

Animate **the same portrait** each time (image-to-video): `idle` in 4 to 5 seconds, each emotion in 2 to 4. 720p is more than enough, the character is 420 pixels high on screen.

One prompt = the movement, then what must not change:

> *Sleepy: the cat gives a small cute yawn, its eyes close, its ears droop a little, it opens its eyes again, then it returns exactly to the starting pose.*
>
> The camera is completely fixed: no zoom, no pan, no cut, constant framing, the character keeps exactly the same size on screen. Its whole body always stays inside the picture, with free space around it. Same shape, colors and materials. The background stays one perfectly flat solid **magenta** color: no shadow, no particles, no new object, no text. Silent.

Movements that worked, to adapt to your character:

| Clip | Standing (cat, magenta background) | Floating (liquid, green background) |
| --- | --- | --- |
| `idle` | it breathes gently, its tail sways slowly behind it, one ear twitches, it blinks twice | it floats gently in place, breathing slowly: the head rises and sinks very slightly, the ribbon tail sways softly like silk underwater, its eyes blink once |
| `joy` | it squints with happiness, hugs its ball tight, makes one very small hop, its tail wags once | its eyes close into two happy upward arcs, its smile grows wide, it makes two small bounces in place, its tail wiggles quickly |
| `think` | it tilts its head to the side and looks up, curious, it pats its ball once with one paw | its eyes look up and to the side, narrow a little, the head tilts slowly, the smile becomes a small straight line, the tail curls slowly |
| `yawn` | it gives a small cute yawn, its eyes close, its ears droop a little, it opens its eyes again | its eyes squeeze shut into two thin lines, its mouth opens into one big round yawn, the head leans back slightly |
| `cry` | it lowers its head and its ears, its eyes get shiny and one small clear tear rolls down its cheek | its eyes droop, the smile turns upside down, the head lowers a little, two tears roll down its cheeks, the tail hangs limp |

- Small movements look better than big ones: "one very small hop", not "jumps".
- Say what must stay still when it goes wrong: "both paws keep holding the ball", "its ears stay upright".
- `idle`: breathing, two blinks, one small detail that moves. It is on screen most of the time.
- `joy`, `think` and `yawn` are played at random, and the pipeline plays `think`, `joy` and `cry` while it works: make these five first.

## 4. Cutting the clips

Every clip must start and end in the same pose, but video models are never exact. There are two ways to repair the end, and the character decides:

| Character | What goes wrong | Method |
| --- | --- | --- |
| **Standing** on its feet (cat, robot...) | The model adds a slow camera zoom: the feet do not end where they started | `plain feet`: measures the zoom on the feet and undoes it, then plays the clip as it is. Sharp until the last image |
| **Floating**, liquid, no feet | Nothing to measure, the body never comes back exactly | `mood`: the last images melt into the first one |

`idle` is the same for both: played forward, then backward, so the loop cannot jump. For a standing character, add `feet` to it too.

Save this as `cut.sh` in your work folder, and set the two lines of the background:

```bash
#!/usr/bin/env bash
# cut.sh <in.mp4> <out.webm> <idle|mood|plain> [feet]: flat background -> transparent VP9, 310x420, 24 fps, no sound
#   idle:  forward then backward       mood: the last images melt into the first one
#   plain: as it is                    feet: undoes the slow camera zoom, for a character standing on its feet
set -euo pipefail
in=$1 out=$2 mode=$3 feet=${4:-}

BG=0xFF00FF    # The color measured on the portrait (a green one: 0x3EE74F)
FRINGE=magenta # Color left on the edges: magenta or green

# colorkey also compares the brightness: on green it eats cyan eyes and white reflections, chromakey does not
if [[ $FRINGE == green ]]; then
  key="format=yuva444p,chromakey=$BG:0.10:0.05"
  clean="despill=type=green:mix=0:expand=0"
else
  key="format=rgba,colorkey=$BG:0.30:0.10"
  # Where red and blue both exceed green, the excess is background
  extra="max(0,min(r(X,Y),b(X,Y))-g(X,Y))"
  clean="format=gbrap,geq=r='r(X,Y)-$extra':g='g(X,Y)':b='b(X,Y)-$extra':a='alpha(X,Y)'"
fi
# Remove the background, take one pixel off the edge and soften it, scale, clean the edge color
cut="fps=24,$key,split[c][k];[k]alphaextract,erosion,gblur=sigma=0.7[a]"
cut+=";[c][a]alphamerge,scale=310:420:flags=lanczos,$clean,format=yuva420p,setsar=1"

if [[ $feet == feet ]]; then
  size=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$in" | head -1)
  # Zoom per image: how far the feet moved away from the center between the first and the last image
  zoom=$(ffmpeg -hide_banner -i "$in" -vf "$key,alphaextract,bbox=min_val=128" -f null - 2>&1 |
    sed -n 's/.* y2:\([0-9]*\) .*/\1/p' |
    awk -v c="$(( ${size#*x} / 2 ))" 'NR == 1 { a = $1 } { z = $1 } END { printf "%.8f", ((z - c) / (a - c) - 1) / (NR - 1) }')
  z="(1+($zoom)*n)"
  still="[0:v:0]scale=w='iw/$z':h='ih/$z':eval=frame:flags=lanczos[s];color=c=$BG:s=$size:r=24[bg]"
  cut="${still};[bg][s]overlay=(W-w)/2:(H-h)/2:shortest=1:format=gbrp,$cut"
else
  cut="[0:v:0]$cut"
fi

case $mode in
  idle) graph="${cut},split[f][b];[b]reverse,trim=start_frame=1,setpts=PTS-STARTPTS[r];[f][r]concat=n=2:v=1:a=0[v]" ;;
  mood)
    count=$(ffprobe -v error -select_streams v:0 -count_packets -show_entries stream=nb_read_packets -of csv=p=0 "$in" | tr -dc '0-9\n' | head -1)
    at=$(awk -v n="$count" 'BEGIN { printf "%.4f", (n - 11) / 24 }')
    graph="${cut},split[f][s1];[s1]trim=end_frame=1,loop=loop=11:size=1:start=0,setpts=N/24/TB,fps=24[end]"
    graph+=";[f][end]xfade=transition=fade:duration=0.4:offset=${at}[v]" ;;
  plain) graph="${cut}[v]" ;;
  *) echo "Unknown mode: $mode" >&2; exit 2 ;;
esac
ffmpeg -v error -y -i "$in" -filter_complex "$graph" -map '[v]' -an -map_metadata -1 \
  -c:v libvpx-vp9 -pix_fmt yuva420p -crf 24 -b:v 0 -row-mt 1 -cpu-used 2 -auto-alt-ref 0 "$out"
```

```bash
# Standing character                          # Floating character
bash cut.sh idle.mp4 idle.webm idle feet      # bash cut.sh idle.mp4 idle.webm idle
bash cut.sh joy.mp4 joy.webm plain feet       # bash cut.sh joy.mp4 joy.webm mood
```

Unsure? Make both and compare the last image with the first one.

If holes appear inside the character, lower the first number of `key` (`0.30` or `0.10`); if background remains around it, raise it. Holes everywhere mean that the character has the background's color: change the portrait, not the numbers.

## 5. Checking

Never say that a clip is good before having looked at it. Dark, white and grey backgrounds hide half-transparent eyes and reflections: lay the images on a bright color that the character does not have (here orange), and look at the sheet:

```bash
ffmpeg -v error -y -f lavfi -i color=0xFF8800:s=310x420:r=24 -c:v libvpx-vp9 -i clip.webm \
  -filter_complex "[0:v][1:v]overlay=shortest=1,select=not(mod(n\,8)),scale=-2:260,tile=6x2" -frames:v 1 sheet.png
```

Then check that nothing is cut by the picture. This prints one line for each side that the character touches, and nothing when all is well:

```bash
for side in top:310:3:0:0 bottom:310:3:0:417 left:3:420:0:0 right:3:420:307:0; do
  IFS=: read -r name w h x y <<<"$side"
  hits=$(ffmpeg -v error -c:v libvpx-vp9 -i clip.webm -vf "alphaextract,crop=$w:$h:$x:$y,signalstats,metadata=print:key=lavfi.signalstats.YMAX:file=-" -f null - | awk -F= '/YMAX/ && $2 > 128 { n++ } END { print n + 0 }')
  (( hits )) && echo "cut at the $name: $hits images"
done
```

A few images on a jump can be accepted. More than that, redo the video and ask for "free space around it".

On the sheet, look for: the bright color showing through the eyes or the reflections, a colored line around the body, holes, a reflection of the background, an extra object, a face that changes, a first and a last image that differ.

Finally the real test, with the human watching:

```bash
bash plugins/pet/pet.sh start data/pet/<name>
bash plugins/pet/pet.sh play joy
```

## 6. Walking (optional)

`pet.sh start --walk` needs three clips per side in `data/pet/<name>/walk/`: `<side>-turn`, `<side>-step` and `<side>-back`. The window moves by itself during `step`, so the character must walk **on the spot**.

This is the hard part. Ask for one 6-second video per side, and only for the way out:

> *The cat makes only a quarter turn, until it is seen exactly from the side, its nose pointing to the **left** edge of the picture. Then it walks on the spot like on an invisible treadmill, always in this same side view, until the very last image: its two short legs step one after the other. Its face stays visible from the side the whole time. It never turns any further, it never shows its back, it never faces the right.* (then the same fixed part as in section 3)

- "Only a quarter turn" and "until the very last image" matter: otherwise models make it spin, or stop halfway.
- Do not ask it to come back: the return is the turn played backwards.
- Make both sides. A mirrored video also mirrors what the character holds, any text and the light.
- **No legs?** Ask for the same quarter turn, then: "it glides on the spot in this same side view, leaning a little forward, its tail trailing behind and waving". A flowing body never repeats itself exactly, so the search below may find nothing: choose a short passage in full side view, one second at most, and use `swing` (forward then backward) as the last argument of `walk.sh`. Not tried yet on a real gliding video: check it more closely.

Find where the steps repeat. This prints the best loop for each half second, as `start end difference`; the smaller the difference, the cleaner the loop:

```bash
ffmpeg -v error -i walk-left.mp4 -vf "fps=24,scale=34:46,format=gray" -f rawvideo - | od -An -v -tu1 -w1564 | awk '
  { for (k = 1; k <= NF; k++) image[NR - 1, k] = $k; size = NF }
  function gap(a, b,   k, x, sum) { for (k = 1; k <= size; k++) { x = image[a, k] - image[b, k]; sum += x * x } return sum / size }
  END {
    for (s = 40; s <= NR - 17; s += 2) for (e = s + 16; e <= s + 48 && e < NR; e++) {
      g = gap(s, e); half = gap(s, int((s + e) / 2)); b = int(s / 12)
      # Something must move in between, or it is standing still; one line for each half second of start
      if (half > 4 * g && (!(b in best) || g < best[b])) { best[b] = g; line[b] = s " " e " " g }
    }
    for (b in line) print line[b]
  }' | sort -n
```

Look at these images before choosing: it must be in full side view from the first to the last. Prefer an early start, so that the turn stays short. Then save this next to `cut.sh`, as `walk.sh`:

```bash
#!/usr/bin/env bash
# walk.sh <in.mp4> <out folder> <left|right> <loop start> <loop end> [speed] [swing]: the three walking clips of one side
#   swing: the step goes forward then backward, for a body without legs
set -euo pipefail
in=$1 out=$2 side=$3 s=$4 e=$5 speed=${6:-1} swing=${7:-}
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
tmp=$(mktemp -d); trap 'rm -r -- "$tmp"' EXIT
mkdir -p "$out"

part() { # <name> <graph>: one piece of the video, then the same cutting as the other clips
  ffmpeg -v error -y -i "$in" -filter_complex "$2" -map '[v]' -an -c:v libx264 -crf 8 -pix_fmt yuv420p "$tmp/$1.mp4"
  bash "$here/cut.sh" "$tmp/$1.mp4" "$out/$side-$1.webm" plain
}
part turn "[0:v:0]fps=24,trim=end_frame=$s,setpts=PTS/1.3,fps=24[v]"
part back "[0:v:0]fps=24,trim=end_frame=$s,reverse,setpts=PTS/1.3,fps=24[v]"
if [[ $swing == swing ]]; then
  part step "[0:v:0]fps=24,trim=start_frame=$s:end_frame=$e,setpts=PTS-STARTPTS,split[f][b];[b]reverse,trim=start_frame=1,setpts=PTS-STARTPTS[r];[f][r]concat=n=2:v=1:a=0,setpts=PTS/$speed,fps=24[v]"
  exit 0
fi
# The last 4 images of the step melt into the 4 that come before its start: the loop has no jump
at=$(awk -v n="$(( e - s ))" 'BEGIN { printf "%.4f", (n - 4) / 24 }')
part step "[0:v:0]fps=24,split[a][b];[a]trim=start_frame=$s:end_frame=$e,setpts=PTS-STARTPTS,settb=1/24,fps=24[a1];[b]trim=start_frame=$(( s - 4 )):end_frame=$s,setpts=PTS-STARTPTS,settb=1/24,fps=24[b1];[a1][b1]xfade=transition=fade:duration=0.1666:offset=$at,setpts=PTS/$speed,fps=24[v]"
```

**Speed:** the window moves by 60 pixels per second. If the feet seem to slide on the ground, change `speed` (1.5 = faster legs) until they hold.

Try it with `pet.sh start data/pet/<name> --walk`: the human passes the mouse over the character and leaves by one side. Test both.

## 7. What went wrong before

| What you see | Why | What to do |
| --- | --- | --- |
| Holes in the body | The character has the background's color | Another background color, new portrait |
| Colored line around it | Background left on the edge | Right value in `FRINGE`, color measured again |
| White outline around it | The prompt said "sticker" | "Plain flat background", new portrait |
| Dark tint on glass or metal | It mirrors the background | New portrait without reflection |
| Head or tail cut | No margin, or a movement too big | More free space, smaller movement |
| It jumps between two clips | The clip does not end in the starting pose | The other method of section 4; if the jump is too big, redo the video |
| A ghost of the tail in the last images | `mood` melts two poses that are too far apart | Ask for the return to the starting pose, redo the video |
| It grows or shrinks slowly | The model added a camera zoom | `feet` for a standing character, otherwise redo the video |
| It spins or shows its back while turning | The prompt asks for too much | Only a quarter turn, and no return |
| Walks without moving its feet | "Walks" was not enough | Describe the legs: "its two feet step one after the other" |

## 8. Choices already made, and why

They were tried and approved by a human. Start from them, and change one only for a reason:

- **Ready-made clips, not live animation:** the movement is already in the video, the computer only plays it.
- **One portrait for all the clips:** asking for the return to the starting pose was enough, no "last image" option needed.
- **The cheapest 720p model:** for 5 seconds, quotes went from $0.19 to $0.65 the same day, and the character is small on screen.
- **`idle` 5 seconds, emotions 2:** played forward and backward, `idle` lasts 10 seconds; an emotion must stay short to feel like a reaction.
- **310x420, the size on screen:** clips cut at that size instead of a larger one halved the processor use (25 % to 13 % of one core).
- **`cry` only on demand:** a character that cries for no reason is sad to live with.
- **Walking switched on by the human:** a window that moves over someone's work must be their choice.

---

*Part of the [AI Pipeline Skills Library](README.md). Shared under the MIT license.*
