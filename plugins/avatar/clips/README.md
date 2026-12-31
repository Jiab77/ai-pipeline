# How these characters were made

Everything here was generated with AI models. This page gives the whole recipe, failures included, so that anyone can check it, redo a character or make another one. The method itself is explained step by step in [`skills/avatar-animation`](../../../skills/avatar-animation/SKILL.md).

The characters come from **text descriptions only**: no photo, no drawing and no existing character was given to the models.

## Who did what

- **The human:** the idea of an AI avatar that comes alive on the desktop, the walking, the cat, the final word on every character, what it may and may not do (walking off by default, a delay before it starts, `cry` only on demand), and the review on a real screen.
- **The AI:** the other four ideas, all the texts below, the scripts, the generation, the cutting and the first check of each clip.

## Models and numbers

| Step | Model (through Venice, December 2026) | Settings | Made | Kept |
| --- | --- | --- | --- | --- |
| Portraits | `nano-banana-3` (Google) | 3:4 | 7 | 5 |
| `idle` | `grok-imagine-1-5-lite-image-to-video` (xAI) | 720p, 5 seconds | 6 | 5 |
| Emotions | same | 720p, 2 seconds | 25 | 20 |
| Walking | same | 720p, 6 seconds, one video per side | 27 | 10 |

At the quoted prices ($0.13, $0.19, $0.08 and $0.23 each), that is about $10.30, of which $5.50 for what is shipped. Nearly half of the money went into learning, mostly how to walk.

Everything after that is `ffmpeg`, on the computer, through [`make.sh`](make.sh): background removed, edge cleaned, slow camera zoom undone, scaled to 310x420, 24 images per second, VP9 with transparency, no sound.

- `idle` is played forward, then backward.
- Walking is cut into three clips per side. The return (`back`) comes from the video for the owl and the robot; for the others it is the turn played backwards.

## Texts shared by all

**Portrait**, after the description of the character:

> Full body, standing, front view, facing the viewer, centered with a wide margin on every side, nothing cut off. Tiny cute mascot character, soft sculpted 3D look, warm light, big glossy black eyes, small gentle smile, suitable for young children. The background is one perfectly flat, uniform, solid pure magenta color (#FF00FF): no floor, no shadow, no gradient, no reflection of magenta on the character, crisp clean edges. No text, no letters, no logo. No pink, purple or magenta on the character.

**Emotions**, after the movement:

> The camera is completely fixed: no zoom, no pan, no cut, constant framing, the character keeps exactly the same size on screen. It stays at the same place, full body always visible, same shape, colors and materials. The background stays one perfectly flat solid magenta color for the whole clip: no shadow, no light on it, no particles, no new object, no text. Silent.

**Walking**, after the movement:

> The camera is completely fixed: no zoom, no pan, no cut, constant framing, the character keeps exactly the same size and stays in the middle of the picture. Full body always visible, same shape, colors and materials. The background stays one perfectly flat solid magenta color: no floor, no shadow, no particles, no new object, no text. Silent.

## `shell`, the hermit crab

The default character. A hermit crab lives in a *shell*, and this project is written in Bash. Its shell is an old monitor with a terminal cursor.

> A little hermit crab, warm orange-red clay body, two small rounded claws, short sturdy legs. Instead of a sea shell it carries on its back a small rounded vintage computer monitor made of cream-colored ceramic, clearly visible above and behind its head, whose dark screen shows only one single glowing green square, like a terminal cursor.

| Clip | Text given to the model |
| --- | --- |
| `idle` | Calm idle: the hermit crab breathes gently, its claws move a little, its antennae sway, it blinks twice, the small green square on the dark screen slowly turns off and on again, nothing else ever appears on the screen. |
| `joy` | Joy: the hermit crab smiles wide, raises both claws and claps them, bounces once on the spot, the green square blinks fast, then it returns exactly to the starting pose. |
| `think` | Thinking: the hermit crab looks up to the side, taps its chin once with a claw, one antenna bends, then it returns exactly to the starting pose. |
| `yawn` | Sleepy: the hermit crab gives a small cute yawn, its eyes close, its antennae droop, the green square dims, it opens its eyes again, then it returns exactly to the starting pose. |
| `cry` | Sad: the hermit crab lowers its head, its antennae droop, its eyes get shiny and one small clear tear rolls down its cheek, the green square turns dim, then it returns exactly to the starting pose. |

**Walking**, same text for the right side with the sides swapped:

> The hermit crab turns towards the left edge of the picture, then walks on the spot like on an invisible treadmill, in full profile, its face and its eyes looking at the LEFT edge of the picture, never at the right: its small legs step quickly one after the other, the old monitor on its back wobbles a little at each step, then it stops and turns back to face the viewer in exactly the starting pose.

**Redone:** `idle`, once. The first text said "blinks slowly like a terminal cursor", and a mouse arrow appeared on the monitor.

## `owl`, the felt owl

The night companion, with its own light.

> A little round owl, deep blue-grey and cream felt feathers, short wings, holding a tiny warm brass lantern with a soft golden light under one wing, tiny feet.

| Clip | Text given to the model |
| --- | --- |
| `idle` | Calm idle: the owl breathes gently, its chest feathers rise and fall, it blinks twice, the lantern swings a little and its light flickers softly. |
| `joy` | Joy: the owl squints with happiness, both wings stay folded against its body the whole time, its body sways left and right, then one very small hop, the lantern glows brighter, then it returns exactly to the starting pose. |
| `think` | Thinking: the owl tilts its head to the side, looks up, curious, blinks once, then it returns exactly to the starting pose. |
| `yawn` | Sleepy: the owl opens its beak in a small cute yawn, its eyes close, its feathers puff up, it opens its eyes again, then it returns exactly to the starting pose. |
| `cry` | Sad: the owl lowers its head, its wings hang down, its eyes get shiny and one small clear tear rolls down its face, the lantern light gets weaker, then it returns exactly to the starting pose. |

**Walking**, left:

> The felt owl turns towards the left edge of the picture, then walks on the spot like on an invisible treadmill, in full profile, its face and its eyes looking at the LEFT edge of the picture, never at the right: its two small feet step one after the other with a cute waddle, its wings stay folded, the lantern swings gently, then it stops and turns back to face the viewer in exactly the starting pose.

**Walking**, right, with the legs described better:

> The felt owl turns towards the right edge of the picture, then walks on the spot like on an invisible treadmill, in full profile, its face and its eyes looking at the RIGHT edge of the picture, never at the left: its two orange feet really step, each foot is lifted high off the ground one after the other without ever stopping, its round body waddles from side to side at each step, its wings stay folded, the lantern swings, then it stops and turns back to face the viewer in exactly the starting pose.

**Redone:** `joy`, twice. "Flaps its short wings" gave long wings that left the picture; "lifts its short wings only a little" was not enough either. Walking to the right: the first video turned well, but the feet did not move.

**Known defect:** in `joy`, the tip of one wing touches the side of the picture on 8 images out of 49.

## `fox`, the origami fox

The most graphic one: folds and flat colors.

> A little fox made of folded origami paper, orange and cream paper with visible crisp folds, large pointed ears, a folded paper tail visible on one side, a small teal scarf.

| Clip | Text given to the model |
| --- | --- |
| `idle` | Calm idle: the origami fox breathes gently, its paper folds move slightly, its tail sways, one ear twitches, it blinks twice. |
| `joy` | Joy: the origami fox smiles wide, squints with happiness, makes one very small hop, its tail moves slowly from side to side, its ears stay upright, then it returns exactly to the starting pose. |
| `think` | Thinking: the origami fox tilts its head slightly and looks up to the side, curious, both ears stay upright and keep their shape, then it returns exactly to the starting pose. |
| `yawn` | Sleepy: the origami fox gives a small cute yawn, its eyes close, its ears droop, it opens its eyes again, then it returns exactly to the starting pose. |
| `cry` | Sad: the origami fox lowers its head and its ears, its eyes get shiny and one small clear tear rolls down its cheek, then it returns exactly to the starting pose. |

**Walking**, left. The fox drops onto its four paws:

> The origami fox turns towards the left edge of the picture, gently drops onto its four paws, then walks on the spot like on an invisible treadmill, in full profile, its face and its eyes looking at the LEFT edge of the picture, never at the right: it trots like a real little fox, its four legs step one after the other without ever stopping, each paw is clearly lifted, its body is short and compact, its tail is raised straight up against its back like a happy cat, the whole fox including the tail always stays well inside the picture with empty space on both sides, then it stops and turns back to face the viewer in exactly the starting pose.

**Walking**, right:

> The origami fox turns towards the right edge of the picture, gently drops onto its four paws, then walks on the spot like on an invisible treadmill, in full profile, its face and its eyes looking at the RIGHT edge of the picture, never at the left: it trots like a real little fox, its four legs step one after the other without ever stopping, each paw is clearly lifted, its tail is raised straight up right behind its back like a happy cat, the whole fox including the tail always stays well inside the picture with empty space on both sides, then it stops and turns back to face the viewer in exactly the starting pose.

**Redone:** the most difficult one.

- `joy`: "hops once" made it jump to the very top of the picture.
- `think`: "one ear folds down" broke the ear, like torn paper.
- Walking: 11 videos for 2 kept. On two legs its feet stayed still. On four paws it trotted well, but its tail left the picture, hence the raised tail and the short body.

**Known defect:** walking to the left, the tip of the tail still touches the side of the picture, on 6 images out of 16 in the step and 2 out of 46 in the turn.

## `robot`, the tin robot

An old toy, warm and a little clumsy.

> A little tin robot, rounded sky-blue enamel body with small scratches and brass rivets, short arms, small antenna with a warm yellow light bulb on top of its head, a round glass window on its chest with a soft golden glow inside.

| Clip | Text given to the model |
| --- | --- |
| `idle` | Calm idle: the tin robot moves very slightly as if breathing, its light bulb and the glow in its chest pulse softly, it blinks twice, its fingers move a little. |
| `joy` | Joy: the tin robot smiles wide, lifts both forearms a little while its elbows stay against its body, makes one very small hop, the glow in its chest gets brighter, then it returns exactly to the starting pose. |
| `think` | Thinking: the tin robot tilts its head, looks up to the side, its light bulb flickers, then it returns exactly to the starting pose. |
| `yawn` | Sleepy: the tin robot gives a small cute yawn, its eyes close, its head drops a little, its light bulb dims, it opens its eyes again, then it returns exactly to the starting pose. |
| `cry` | Sad: the tin robot lowers its head, its shoulders drop, its eyes get shiny and one small drop of oil rolls down its cheek, its light bulb turns dim, then it returns exactly to the starting pose. |

**Walking**, same text for the right side with the sides swapped:

> The tin robot turns towards the left edge of the picture, then walks on the spot like on an invisible treadmill, in full profile, its face and its eyes looking at the LEFT edge of the picture, never at the right: its two short legs step one after the other with a stiff funny walk, its light bulb wobbles, its arms swing a little, then it stops and turns back to face the viewer in exactly the starting pose.

**Redone:** `joy`, once. "Raises both arms, hops once" sent its light bulb out of the picture. Walking worked at the first try on both sides.

## `cat`, the crocheted cat

Asked for by the human: there had to be a cat. The AI made three portraits and kept the grey one; the black one and the ginger one are not shipped.

> A little crocheted cat, amigurumi style, chunky soft grey and white yarn with clearly visible crochet stitches, small pointed ears, short yarn whiskers, an upright tail visible behind it, holding a small ball of green yarn against its belly with both front paws.

| Clip | Text given to the model |
| --- | --- |
| `idle` | Calm idle: the crocheted cat breathes gently, its tail sways slowly behind it, one ear twitches, it blinks twice, both paws keep holding the ball of yarn. |
| `joy` | Joy: the crocheted cat squints with happiness, hugs its ball of yarn tight against its belly, makes one very small hop, its tail wags once, then it returns exactly to the starting pose. |
| `think` | Thinking: the crocheted cat tilts its head to the side and looks up, curious, it pats its ball of yarn once with one paw, then it returns exactly to the starting pose. |
| `yawn` | Sleepy: the crocheted cat gives a small cute yawn, its eyes close, its ears droop a little, it opens its eyes again, both paws keep holding the ball of yarn, then it returns exactly to the starting pose. |
| `cry` | Sad: the crocheted cat lowers its head and its ears, its eyes get shiny and one small clear tear rolls down its cheek, it hugs its ball of yarn, then it returns exactly to the starting pose. |

**Walking**, same text for the right side with the sides swapped:

> The crocheted cat makes only a quarter turn, until it is seen exactly from the side, its nose pointing to the left edge of the picture. Then it walks on the spot like on an invisible treadmill, always in this same side view, until the very last image: its two short legs step one after the other with a cute waddle, its tail sways behind it, both paws keep holding the ball of yarn against its belly. Its face stays visible from the side the whole time. It never turns any further, it never shows its back, it never faces the right.

**Redone:** walking. With the text of the other characters, it made a full turn and showed its back, on both sides. The text above replaced it, and it is now the recommended one: three videos per side, one kept for each. The five emotions worked at the first try.
