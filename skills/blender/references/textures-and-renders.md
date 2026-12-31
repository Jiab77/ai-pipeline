# Textures and renders

## Make a texture by code
```
blender -b --factory-startup -P textures.py -- tex --type paint  --name Shell  --color C8BFA8 --wear 1.0
blender -b --factory-startup -P textures.py -- tex --type metal  --name Steel  --color B9BDC2
blender -b --factory-startup -P textures.py -- tex --type fabric --name Canvas --color 3A5068
```
They repeat without a seam on the 4 edges. `--wear`: 0 new, 1 worn, 2 wreck. `--size 1024` for a small object. Blender already has everything needed.

To use one:
```python
m = textured_material("Shell", "tex/Shell_B.png", "tex/Shell_N.png", "tex/Shell_ORM.png")
box_uv(box("Crate", (1.2, 1.6, 1.0), (0, 0, 0.5), m), tile=1.5)     # one image covers 1.5 m
```
Keep the **same tile in meters** for a material on every object: otherwise the grain changes size from one piece of furniture to the next.

To create another one, reuse `noise()`, `drip()`, `panels()`, `normal()`: a believable texture stacks a large noise (clouds), a medium one (stains) and a fine one (grain).

## Textures found elsewhere
Poly Haven and ambientCG are CC0. Other sources: read the license and note the author right away, not six months later. In Blender, take the **OpenGL** relief (`nor_gl`, `NormalGL`), and set relief and ORM to "Non-Color" (`textured_material` does it).

**Keep your own color and take only the grain of a scan:** shade = scan ÷ its average color, limited, then × the tint you want.

## Screens
1. Draw the interface as a picture (dark background, little text, large).
2. `panel(name, center, width, height, image_material("Screen", "ui.png", light=1.3))`: the picture is complete and upright.
3. Screen on an arm, seen from both sides: a second panel on the back, one millimeter apart.
4. Screen in front of a seat: compute its place from the eyes (60 to 65 cm in front), not by guesswork.

## Text
`text()` accepts a font. Check that it is free for a game that is sold (OFL license: yes).

## Renders
- Quick check: `preview.py`. It takes the graphics card when it finds one, otherwise the processor. Without a card, start with `--size 360 --samples 16`.
- RTX card in Blender: *Edit → Preferences → System → OptiX*, tick the card; then the **Cycles** engine, **GPU Compute** device.
- Beautiful picture: Cycles, 128 to 256 samples with denoising, **AgX** color rendering, a low warm sun, a cold light on the opposite side, focal length of 50 to 85 mm.
- The game will not have this lighting. A beautiful Blender picture proves nothing about the picture in the engine.

## Render an animation
Two engines, very different costs. Measured on a small PC without a graphics card (4-core Intel processor and its built-in graphics):

| Engine | One picture | 8 seconds of video (240 pictures) |
|---|---|---|
| EEVEE, 480 px | about 2 s | about 8 minutes |
| Cycles (ray tracing), 600 px, 40 samples | 75 s | about 5 hours |

- Render **one** picture first, multiply by the number of pictures, and give the total to the human before starting.
- Write pictures, not a video: a render that stops can then resume where it was. Assemble them with `ffmpeg` afterwards.
- **Use `render_frames(folder, first, last)`** from `blender_tools.py`: it does both, and protects the machine (next section).
- `--factory-startup -b` also works with EEVEE, as long as the machine has a graphics chip.
- Heavy render: make the model on any machine, and compute the pictures on the one that has the card. Send a `.glb` rather than a `.blend`: it contains no code.

## Do not cook the machine
A short render can use everything. A render of several hours on a laptop cannot: measured on a small laptop (4-core Intel processor, limit 105 °C), same scene, pictures counted for 90 seconds (the first two were measured on 70 seconds):

| Setting | Pictures | Average temperature |
|---|---|---|
| all the cores, nothing watched | 35 | 92 °C, up to 98 °C |
| 2 cores out of 4 | 19 | 87 °C |
| all the cores, pause at 90 °C, go on at 75 °C | 21 | 82 °C |
| all the cores, pause at 85 °C, go on at 70 °C | 15 | 75 °C |
| all the cores, pause at 85 °C, go on at 60 °C | 5 | 59 °C |
| all the cores, pause at 85 °C, go on at 55 °C (default) | about 3 | not measured |

Fewer cores cost a lot and cool little: the processor speeds up the remaining ones. Watching the temperature does better, so `render_frames()`:

- **pauses between two pictures** when it is too hot (`hot=85`), and lets the machine breathe until it is cool again (`cool=55`), or until it has stopped cooling down: while its battery charges, a laptop may stay at 60;
- **waits as long as needed** when another program keeps the machine hot, then goes on by itself. No limit on the length of a render;
- **the human decides.** It is their machine: before a long render, time one picture, then give them the choice between heat and time, with real numbers. For example: "200 pictures: about 20 minutes around 75 °C, or 2 hours around 60 °C. Which one?" Then pass their answer: `render_frames(folder, hot=85, cool=70)`. Without an answer, keep the default, the coolest. "I don't care, go for it" is an answer too: `hot=999`, no pause at all, only the battery is still watched;
- **stops on battery** under `low=20` percent. Plug the machine in, run it again, it goes on where it was;
- **without a usable sensor**, takes half of the cores and says so.

| System | Temperature | Battery |
|---|---|---|
| Android (Termux) | the battery, with `termux-battery-status` | yes |
| Linux | processor, AMD and NVIDIA cards | yes |
| macOS | level given by the system, not degrees | yes |
| Windows, WSL | thermal zones, NVIDIA card | yes |

Only Linux with an Intel processor was tried for real. The other systems follow their documentation, and were tested with imitated answers.

- A picture is never cut: a **single** picture that takes hours is not protected. Cut it into tiles, or lower the samples.
- To limit the cores of any script by hand: `blender -t 2 -b ...`

## Keep a .blend to give away
```python
bpy.ops.file.pack_all()                                            # textures included in the file
bpy.ops.wm.save_as_mainfile(filepath="object.blend", compress=True)
```
For a model larger than 1 km, remember to raise `clip_end` (view and cameras), otherwise it disappears in the distance.
