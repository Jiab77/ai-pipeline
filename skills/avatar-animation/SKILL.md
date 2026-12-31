---
name: avatar-animation
description: Bring the avatar of an AI to life on the desktop with short transparent clips, for the avatar plugin of the AI Pipeline. Covers the portrait, the image-to-video prompts, cutting the background with ffmpeg, walking, speaking, and the checks on screen. Use it when someone wants an animated avatar, a desktop character or mascot, a new emotion or a walk for an existing one, or transparent WebM clips made from generated videos. Use it too when a clip jumps at the end of its loop, has holes or colored edges, or zooms slowly by itself.
---

# 🎭 Avatar Animation — Bringing Your Avatar to Life
> **AI Pipeline Skills Library** — From a portrait to a living avatar on the desktop: portrait, clips, cutting, walking, checks.

---

## 1. Purpose and scope

The `avatar` plugin shows an AI's avatar alive on the desktop: it plays short transparent clips in a small window. It ships a few avatars to start with; this skill explains how to bring your own to life.

You need an image model, an image-to-video model and `ffmpeg` with `libvpx-vp9`. [`plugins/avatar/clips/make.sh`](../../plugins/avatar/clips/make.sh) does all the cutting: it generates nothing and never pays. The plugin's documentation, [`plugins/avatar/avatar.md`](../../plugins/avatar/avatar.md), gives the folder layout and the commands. The exact recipe of each shipped character, failures included, is in [`plugins/avatar/clips/README.md`](../../plugins/avatar/clips/README.md).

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
- **A human character never looks like a minor**, whatever the style and whoever asks: in doubt about the age, change the portrait.
- Work in the workspace, never in `plugins/`: finished clips in `data/avatar/<name>/`, portrait, videos and sheets in `data/avatar/<name>-work/`.
- Keep the prompts and the failed videos until the human is happy: they show what to change.

**Order of work:** portrait → `idle` → try it on screen → the other emotions → walking. Only `idle.webm` is required, so the human can say "yes, that's me" or "no" before you pay for the rest.

## 2. The portrait

Everything comes from this one image: a defect here is in every clip.

- **Portrait format, 3:4**, one character, whole body, facing the viewer, simple neutral pose.
- **Margins:** the character takes about 75 % of the height, with free space on all sides. It will jump, stretch and yawn: without margin, the picture cuts it.
- **One flat background color that the character does not have.** No floor, no shadow, no gradient. Both of these were used for real:

  | Background | For | Words in the prompt | Never on the character |
  | --- | --- | --- | --- |
  | Magenta | most characters, green ones included | "solid pure magenta color (#FF00FF)" | pink, purple, magenta |
  | Green | violet, pink or purple ones | "pure chroma green color (#00FF00)" | green |

  The examples below say **magenta**: with a green background, replace the word everywhere, portrait and clips.
- **Human characters:** any style is fine, realistic included, as long as the character is **fictional and adult**. Write the age in the prompt ("a woman in her forties"), and in the example below replace the words made for a mascot, from "Tiny cute mascot character" to "suitable for young children".
- **Background for a human character:** every skin color and natural lips work on both. Choose green for bright pink lips and for pink or violet hair, magenta for green eyes or green clothes.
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

**Then prepare the starting picture.** The background of a generated portrait is never perfectly flat nor exactly the color you asked for, and the margins are rarely right. This measures the color and writes a 768x1024 picture, one single background color, the character at 78 % of the height. Animate this one, not the portrait:

```bash
bash plugins/avatar/clips/make.sh start portrait.png start.png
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
| **Standing** on its feet (cat, robot...) | The model adds a slow camera zoom: the feet do not end where they started | `plain --feet`: measures the zoom on the feet and undoes it, then plays the clip as it is. Sharp until the last image |
| **Floating**, liquid, no feet | Nothing to measure, the body never comes back exactly | `mood`: the last images melt into the first one |

`idle` is the same for both: played forward, then backward, so the loop cannot jump. For a standing character, add `--feet` to it too.

The background color is measured in a corner of the video. The clips are transparent VP9, 310x420, 24 images per second, without sound:

```bash
make=plugins/avatar/clips/make.sh

# Standing character
bash $make cut idle.mp4 idle.webm idle --feet
bash $make cut joy.mp4 joy.webm plain --feet

# Floating character
bash $make cut idle.mp4 idle.webm idle
bash $make cut joy.mp4 joy.webm mood
```

Unsure? Make both and compare the last image with the first one.

Holes everywhere mean that the character has the background's color: change the portrait. For a few small holes, or some background left around the character, the two thresholds are in `avatar_background`, in `make.sh`: lower the first number against holes, raise it against leftovers. This file belongs to the project, so ask the human first.

### Speaking and listening

Two clips that can last longer than an emotion. The pipeline does not play them by itself yet: `avatar.sh play speak` shows them once.

| Clip | Movement that worked | Command |
| --- | --- | --- |
| `speak` | it talks cheerfully to the viewer from the first moment to the last, its small mouth opens and closes in a natural speaking rhythm, its head nods very slightly, it blinks once | `talk` |
| `listen` | in one slow and calm movement, it lifts one paw and cups it behind its ear, its head tilts gently toward that paw, then it holds this pose, attentive, its mouth closed in a small smile | `hold` |

```bash
make=plugins/avatar/clips/make.sh

bash $make look speak.mp4 sheet.png 1                       # Every image, 8 per row, counted from 0
bash $make talk speak.mp4 speak.webm 24 18 --feet
bash $make hold listen.mp4 listen.webm 26
```

- **`talk`** plays 1.7 times slower, because models talk too fast. They also blink too often: give an image where the mouth is closed and the eyes open (`24`), then the image just before where the eyes are fully closed (`18`). The loop turns back there, which makes a single blink and no visible joint. Without these two numbers, the whole video is played forward, then backward.
- **`hold`** needs the first image where the pose is reached (`26`). Models repeat images in the middle of a movement, and the gesture looks jerky: `hold` drops them and spreads the others evenly. It prints the part to repeat while the pose is held.
- Each of them takes about one minute on a small computer.
- "Its ears perk up and its head tilts" was too discreet for `listen`: nobody could see it. Choose a gesture that is clear from far away.

## 5. Checking

Never say that a clip is good before having looked at it. Dark, white and grey backgrounds hide half-transparent eyes and reflections: `look` lays the images of a finished clip on a bright color far from those of the character, orange or turquoise. Look at the sheet:

```bash
bash plugins/avatar/clips/make.sh look clip.webm sheet.png
```

It also prints one line for each side where the picture cuts the character, and nothing when all is well. A few images on a jump can be accepted. More than that, redo the video and ask for "free space around it".

On the sheet, look for: the bright color showing through the eyes or the reflections, a colored line around the body, holes, a reflection of the background, an extra object, a face that changes, a skin that turned red or pink, a first and a last image that differ.

Finally the real test, with the human watching:

```bash
bash plugins/avatar/avatar.sh start data/avatar/<name>
bash plugins/avatar/avatar.sh play joy
```

## 6. Walking (optional)

`avatar.sh start --walk` needs three clips per side in `data/avatar/<name>/walk/`: `<side>-turn`, `<side>-step` and `<side>-back`. The window moves by itself during `step`, so the character must walk **on the spot**.

This is the hard part. Ask for one 6-second video per side, and only for the way out:

> *The cat makes only a quarter turn, until it is seen exactly from the side, its nose pointing to the **left** edge of the picture. Then it walks on the spot like on an invisible treadmill, always in this same side view, until the very last image: its two short legs step one after the other. Its face stays visible from the side the whole time. It never turns any further, it never shows its back, it never faces the right.* (then the same fixed part as in section 3)

- "Only a quarter turn" and "until the very last image" matter: otherwise models make it spin, or stop halfway.
- Do not ask it to come back: the return is the turn played backwards.
- Make both sides. A mirrored video also mirrors what the character holds, any text and the light.
- **No legs?** Ask for the same quarter turn, then: "it glides on the spot in this same side view, leaning a little forward, its tail trailing behind and waving". A flowing body never repeats itself exactly, so the search below may find nothing: choose a short passage in full side view, one second at most, and add `--swing` (forward, then backward) to `walk`. It worked on both sides for one floating character.

Find where the steps repeat. This prints the best loop for each half second, as `start end difference`; the smaller the difference, the cleaner the loop:

```bash
bash plugins/avatar/clips/make.sh steps walk-left.mp4
```

Look at these images before choosing (`look walk-left.mp4 sheet.png 2`): it must be in full side view from the first to the last. Prefer an early start, so that the turn stays short. Then make the three clips of this side, here with a loop from image 66 to image 91:

```bash
bash plugins/avatar/clips/make.sh walk walk-left.mp4 data/avatar/<name>/walk left 66 91
```

**Speed:** the window moves by 60 pixels per second. If the feet seem to slide on the ground, add a speed at the end of the command (`1.5` = faster legs) until they hold.

Try it with `avatar.sh start data/avatar/<name> --walk`: the human passes the mouse over the character and leaves by one side. Test both.

## 7. What went wrong before

| What you see | Why | What to do |
| --- | --- | --- |
| Holes in the body | The character has the background's color | Another background color, new portrait |
| Colored line around it | Background left on the edge | The thresholds of section 4, or a new portrait |
| White outline around it | The prompt said "sticker" | "Plain flat background", new portrait |
| Dark tint on glass or metal | It mirrors the background | New portrait without reflection |
| Head or tail cut | No margin, or a movement too big | More free space, smaller movement |
| It jumps between two clips | The clip does not end in the starting pose | The other method of section 4; if the jump is too big, redo the video |
| A ghost of the tail in the last images | `mood` melts two poses that are too far apart | Ask for the return to the starting pose, redo the video |
| It grows or shrinks slowly | The model added a camera zoom | `--feet` for a standing character, otherwise redo the video |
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

*Part of the [AI Pipeline Skills Library](../README.md). Shared under the MIT license.*
