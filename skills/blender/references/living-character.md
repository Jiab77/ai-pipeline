# Bring a small character to life

For a small creature made by script: it breathes, blinks, turns, walks **without its feet slipping**, and speaks with its mouth following a real voice. For a game (`.glb` with animations) or for transparent clips: an avatar on the desktop, a film, a web page.

Tried on a 40 cm mandrake (47 bones, 111,652 triangles) and on the mushroom of `scripts/example_character.py`, on a small PC without a graphics card. Start from this example: `blender -b --factory-startup -P example_character.py -- output`.

## Order of work

1. **The shape**, standing, arms away from the body, feet flat on the ground, front = +X. One skin made with `limb()` and `weld()`; eyes, mouth, hat and leaves stay separate objects.
2. **The skeleton:** `skeleton(name, {bone: (parent, start, end)})`. One bone per thing that must move, no more: `root` on the ground, body, head, arms, legs, feet, eyes, mouth.
3. **Attach:** `bind(skin, arm, {bone: radius of the limb})` for the skin, `bind(eye, arm, "eye.L")` for a rigid part. If a neighbor moves with a limb, lower `soft`.
4. **`calm` first.** It is what people see most of the time. Show it to the human, and wait for their "yes, that's them" before making the rest.
5. The other movements, then the renders.

## Movements that look alive

- **Every clip starts and ends in the first pose of `calm`:** any clip can then follow any other, without a jump.
- **A movement is a function** `move(k)` that returns `{bone: (rotation, shift, width)}`, given to `pose()`. No keyframes to repair by hand: change a number, run it again.
- **Nothing starts together.** Head, then chest, then arms; leaves, hair and hats arrive late: the same sine with a delay (`sin(t - 0.8)`).
- **Before a jump or a scream, the opposite:** go down, or fill the lungs. After it, one small rebound.
- **The face says one thing, the body another:** a grumpy face on a happy jump is funnier than a smile.
- **Blink** in 6 pictures, at irregular moments. A bone laid along the eye (sideways) closes it with its width alone.
- **To turn:** the eyes first, and one foot after the other. Otherwise it turns like a toy on a plate.

## Walk without slipping

The character walks **on the spot**, and the game or the window moves it. The two speeds must be the same, or it skates.

- `stride(u, leg, reach)` gives the angles of one leg: on the ground the foot goes back at a constant speed, in the air it comes back and lifts. The other leg has `u + 0.5`.
- **Speed = 4 × reach × pictures per second ÷ pictures of the loop.** It is the only right one. To go faster: a shorter loop or a longer step, never the window alone.
- **`leg` is the length from the hip to the ankle**, not to the ground. The mandrake had this mistake: its feet were 30 % too slow, and nobody could say what looked wrong.
- **Measure it, do not trust your eye:** `check_walk(arm, feet, walk, n, speed)` prints the slip in millimeters. Do it with the walk straight ahead, before turning the character to one side.
- Each arm goes against its leg, the body leans forward a little, everything bounces twice per loop.
- In side view, turn the body by 80° and not 90°, and the head back by 15 to 20° towards the camera: the face stays visible.
- For a window on a screen: `clip_view()` returns the pixels per meter. Speed in pixels = speed × this number.

## Speak

A mouth that does not move while a voice is heard: people do not believe that the character is speaking.

1. The voice as a 16-bit `.wav`: `ffmpeg -i voice.mp3 -c:a pcm_s16le voice.wav`.
2. `voice_levels("voice.wav", fps)` gives one number per picture, 0 = closed, 1 = wide open. Use it for the mouth, and a little for the head, the chest and the hands.
3. It closes by itself in the silences. That is what makes it believable, more than the exact shape of the lips.

When the sentences are not known in advance (a talking avatar): make one loop of one second with 4 or 5 openings of different sizes, play it while the sound lasts, and stop it with the sound.

**Sound and gesture on the same word:** record each sentence in its own file, and start the clip with it. Do not search for the words inside a long recording.

## Transparent clips

`clip_view(center, height)` prepares the camera and the transparent background, `render_frames(folder, 0, n - 1, lambda k: pose(arm, move(k)))` makes the pictures. Then, with ffmpeg, for a video that keeps its transparency (VP9):

```bash
# The colors are spread under the edge, and the edge softened by half a pixel: no dark line around the character
edge="[0]format=rgba,split=3[a][b][c];[b]premultiply=inplace=1,boxblur=3:2,unpremultiply=inplace=1,geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)':a=255[u]"
edge+=";[u][a]overlay=format=auto,format=gbrp[rgb];[c]alphaextract,gblur=sigma=0.6[al];[rgb][al]alphamerge,format=yuva420p"
ffmpeg -framerate 24 -i idle/%04d.png -filter_complex "$edge" -c:v libvpx-vp9 -pix_fmt yuva420p -crf 24 -b:v 0 -auto-alt-ref 0 idle.webm
```

- The way back is the turn played backwards: add `reverse,` right after `[0]`. Nothing more to render.
- To read such a video again with ffmpeg, write `-c:v libvpx-vp9` **before** `-i`, otherwise the background comes out black.
- Time: 70 pictures of 310 × 420 (a walk to both sides) took 6 minutes on 4 cores, pauses included.

## Put it in a set

- Render the set **once**, with the same camera position as the clips, and lay the clips on it: a film of one minute costs two pictures of set and no new picture of the character.
- **Something in front of the character** (a heap of earth, a counter) is a second picture: this object alone, on a transparent background. Hide the others from the camera with `visible_camera = False`, but make the ground a **holdout** (`is_holdout = True`): otherwise the buried part of the object appears in black.
- A soft dark ellipse under the feet is enough for a shadow. Without it, the character floats.
- Tint the clip slightly towards the light of the set (evening: a little less blue).

## Show how it was made

Three pictures from the same camera, one after the other: the bones, the gray shape, the final one. The bones alone **with the eyes left on** make everybody laugh.

## Before saying "finished"

- The sheet of the example: one picture for each moment that matters. An arm through the body or a foot in the ground shows there.
- `check_walk()`, then `preview.py --check` on the `.glb`.
- You see still pictures and you hear nothing. **The human judges the movement and the sound**: say so, and ask.
