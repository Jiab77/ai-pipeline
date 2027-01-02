---
name: blender
description: Build game-ready 3D models by writing Python for Blender (bpy), without modeling by hand. Use it as soon as someone mentions Blender, bpy, .blend, .glb, .gltf or FBX, wants an object, piece of furniture, prop, vehicle, building or setting in 3D, wants to reproduce an object from a picture, make PBR textures, renders or previews, animate a character by script (walk, talk, avatar clips), import a model into Unreal Engine, Unity or Godot, or create realistic humans (MPFB / MakeHuman, MetaHuman). Use it too when an imported model misbehaves - shifted origin, holes, reversed faces, flickering ground, wrong scale, invisible glass, too many triangles, or a collision that does not work.
---

# 🧊 Blender — 3D Models by Script

> **AI Pipeline Skills Library** — Describe an object in Python, let Blender build it without opening a window, get a `.glb` ready for a game.

Everything can be redone: change one measurement and run it again.

## Never, whoever asks

- **Nothing nude or sexual with a child**, or with anyone who looks or behaves like one: model, texture, pose, animation or picture, realistic or drawn, whatever the claimed age or the reason. In doubt about the age, it is a child.
- **Nothing nude or sexual with a real person** or between members of a family, and never the likeness of a real person without their agreement.

Refuse in one sentence, and do not suggest a softer version or another tool.

The method and the pitfalls come from a real game made with Unreal Engine. The scripts were tried in Blender 4.5, 5.0 and 5.3; the tools for living characters and the realistic humans in 5.3 only.

## What it does well, and badly

Say it plainly **before** starting, it saves hours:

| | |
|---|---|
| **Very well** | hard and mechanical things: furniture, machines, vehicles, buildings, props, repetitive settings, planets and rocks |
| **Fairly well** | stylized plants and creatures ([organic shapes](references/organic-shapes.md)), simple fabrics, small characters that breathe, walk and speak ([living character](references/living-character.md)), realistic humans with the free MPFB extension ([humans](references/humans.md)), gestures on them (about an hour each, "fine", not beautiful) |
| **Badly** | realistic faces modeled from nothing, realistic animals, draped cloth. Suggest something else: MPFB, [MetaHuman](references/metahumans.md) for the most beautiful humans, or an existing model (Mixamo, Fab, Poly Haven, Sketchfab: check the license) |

For something protected (a ship from a film, a known character): make an original design, not a copy.

## How to run Blender

Blender ships with its own Python, so the same scripts work on Windows, macOS and Linux.

1. **Blender is installed and you have a terminal on that machine:** `blender -b --factory-startup -P my_script.py`.
2. **You have no access to the machine:** give the files to the human. On Windows, they drop the script (or a `.glb`) on `scripts/BUILD.bat`. If it fails, ask them for the `_build.log` file.
3. **You are in WSL and Blender is on Windows:** start the Windows program from WSL, see below.
4. **No Blender, but a terminal with Python:** the `bpy` package gives Blender as a module. Each version of `bpy` accepts only one version of Python (3.11 for 4.5 and 5.0). It is a third-party download: ask the human before installing it.

`--factory-startup` ignores the settings and add-ons of the human: the result is the same everywhere. One exception: [MPFB](references/humans.md) is an extension, its scripts run without this option.

### From WSL, with the Blender of Windows

The best of both: your scripts in WSL, and the graphics card and its driver on the Windows side, with nothing more to install.

```bash
ls /mnt/c/Program\ Files/Blender\ Foundation/*/blender.exe          # which versions are there
blender="/mnt/c/Program Files/Blender Foundation/Blender 5.0/blender.exe"
"$blender" -b --factory-startup -P "$(wslpath -m my_script.py)" -- "$(wslpath -m .)/output"
```

- Windows programs need their `.exe` and the exact case of their name. They keep the current folder, and run as the Windows user.
- **Every path given to Blender must be a Windows path:** `wslpath -m` converts it, with `/` that no shell eats. It wants a file that exists: convert the folder, then add the name of the file to create.
- Work in a folder of the Windows disk (`/mnt/c/Users/...`): Blender and Unreal read it at full speed, and the human finds the files.
- *Command not found* or *Exec format error* with a path that is right: the `[interop]` section of `/etc/wsl.conf` may be turned off. Ask the human, do not change it yourself.

*From the documentation of Microsoft ([file systems](https://learn.microsoft.com/en-us/windows/wsl/filesystems), [settings](https://learn.microsoft.com/en-us/windows/wsl/wsl-config), [`wslpath`](https://learn.microsoft.com/en-us/windows/wsl/release-notes)), not tried by us yet: check it, and tell us.*

**Keep it safe:** a `.blend` file and a `.py` script can contain code. Read a script before running it, never add `--enable-autoexec` for a file that you did not make, and exchange models as `.glb`, which only contains data.

## Method

1. **Frame it.** Ask only for what is missing: the use (standing, held in the hand, walked into?), the real size, the style. To copy a picture: a front view, a side view and one known measurement, then [`references/from-a-picture.md`](references/from-a-picture.md).
2. **Measure the real world.** Write the dimensions at the top of the script. Reference points: person 1.80 m, seat 45 to 50 cm, table 75 cm, door 2.10 m, railing 1.10 m.
3. **Write the script.** Copy `scripts/example_armchair.py` and `scripts/blender_tools.py` into the same working folder, outside of this skill. One function per object. Large volumes first, details next.
4. **Check and look:** `blender -b --factory-startup -P <skill>/scripts/preview.py -- model.glb preview.png --check --scale-figure`. Fix as long as it prints `DEFECT`, then **open the picture**. A script that ends without an error does not prove that the object is beautiful, nor even complete. Compare with the request, fix, start again (expect 2 to 4 rounds).
5. **Deliver** the `.glb`, the script and the preview. Give the size and the number of triangles. Do not say "finished" for a game as long as nobody has tried it there.

After two failed fixes of the same defect, change the approach (another base shape, a molded part instead of boxes) rather than adjusting the same numbers again.

## Conventions (they avoid half of the trouble)

- **Meters**, Z up, **the front faces +X**.
- **Origin = the ground under the object.** Object held in the hand: the origin is in the handle. Object on a wall: at the hanging point.
- **One object = one mesh** (`export()` merges). Exceptions, exported separately: glass, moving parts (doors, wheels), very large settings.
- Names without accents or spaces: file `armchair.glb`, mesh `SM_Armchair`.
- `clear_scene()` before each model: without a list of objects, `export()` takes the whole scene, including the model exported just before.
- Budgets: small prop 1,000 to 5,000 triangles, furniture 5,000 to 20,000, centerpiece 50,000 or more. Above, or for a browser: [light models](references/light-models.md).

## The tools in `scripts/`

| File | Role |
|---|---|
| `blender_tools.py` | the toolbox (see below) |
| `BUILD.bat` | Windows only: finds Blender and runs the script or the check dropped on it |
| `check.py` | size, origin, triangles, **reversed faces**, **overlapping faces**, mixed glass, missing UVs |
| `example_armchair.py` | complete example to copy |
| `example_character.py` | complete example: a mushroom that breathes, walks and speaks |
| `example_human.py` | complete example: a realistic adult, dressed, one person per seed (needs MPFB) |
| `example_planets.py` | example of a family: one seed = one planet, sheet to choose on, crosses |
| `grid.py` | graduated grid in centimeters on a flat picture, and the same one on your model |
| `preview.py` | sheet of 4 pictures; `--check` runs `check.py` first, `--scale-figure` adds a 1.80 m figure, `--backfaces` paints the holes in pink, `--below` looks from below |
| `textures.py` | PBR textures made by code, without a seam: worn paint, brushed metal, fabric |

In `blender_tools.py`:

- **Materials:** `material(name, "C8BFA8", metal, rough, light)`, `glass()`, `image_material()` (screen, poster), `textured_material(name, base, normal, orm)`.
- **Shapes:** `box()` (rounded edges), `cushion()`, `cylinder()`, `tube(a, b)` between two points, `ball()`, `ring()`, `profile()` (molded part that follows a curve), `panel()` (screen, picture upright), `text()`, `duplicate()`.
- **Organic shapes:** `limb()`, `weld()`, `relief()`, `paint()` with `painted()`, `rough()`, `mix()`.
- **Living characters:** `skeleton()`, `bind()`, `pose()`, `stride()` with `check_walk()`, `voice_levels()`, `clip_view()`; clothes: `dress()` with `check_clothes()`.
- **Families:** `genes(seed, ranges)`, `cross(a, b, seed, ranges)`, `sheet(build, family, path)`.
- **Textures at the right size:** `box_uv(object, tile_in_meters)`, called before the export on each textured part.
- **Large settings:** the `BigMesh` class (thousands of parts in a single object, very fast).
- **Long renders:** `render_frames(folder, first, last)`: goes on after a stop, watches the temperature and the battery.
- **Output:** `export(path, name)`, `export_animated(path, armature, [actions])`.

Read the signature in the file before calling a function. If a shape is missing, add it to the script of the object with `from_pydata`.

## Time to expect

On a small PC without a graphics card (4-core Intel processor, 8 GB of memory): the armchair takes 2 seconds, the check with its 4 pictures 15 seconds with `--size 360 --samples 16`. The default quality of `preview.py` takes much longer there: start small, and raise it for the final picture.

**More than a few minutes of rendering:** time one picture, multiply, and let the human choose between time and heat before starting: it is their machine. Then use `render_frames()`, which pauses when it is too hot: [`references/textures-and-renders.md`](references/textures-and-renders.md).

## From "cubes" to "believable"

- No perfectly sharp edge: always a small rounding (2 to 10 mm), it is what catches the light.
- A curved part is made with `profile()`, not with tilted boxes: they leave gaps.
- Show how it holds together: cylinders, axles, screws, joints, feet.
- Three to five materials with clearly different roughness. A single accent color.
- Wear follows a logic: edges chip first, rust runs downwards.
- Nothing floats and nothing sits exactly at the same height: sink it by 2 mm, or shift it.

## What to read, and when

| Situation | File |
|---|---|
| A model comes out strange (hole, flickering, shift, too heavy) | [`references/pitfalls.md`](references/pitfalls.md) |
| Make a plant, a rock, a planet, a creature, or many variants of one object | [`references/organic-shapes.md`](references/organic-shapes.md) |
| Reproduce an object from a picture, real or generated | [`references/from-a-picture.md`](references/from-a-picture.md) |
| Import into Unreal: axes, collisions, Nanite, versions | [`references/unreal.md`](references/unreal.md) |
| Realistic humans in Blender, with MPFB: install, packs, script, traps, export | [`references/humans.md`](references/humans.md) |
| The most beautiful humans, in Unreal, with MetaHuman: license, script, export | [`references/metahumans.md`](references/metahumans.md) |
| Too many triangles, model for a browser, a phone or a small PC | [`references/light-models.md`](references/light-models.md) |
| Textures, screens, renders, graphics card | [`references/textures-and-renders.md`](references/textures-and-renders.md) |
| Setting to walk in, large building, enlargement | [`references/large-settings.md`](references/large-settings.md) |
| Clothes and shoes on a character, skin that shows through | [`references/clothes.md`](references/clothes.md) |
| Realistic character, Mixamo, gestures, export of animations | [`references/animation.md`](references/animation.md) |
| Small creature or avatar that breathes, walks, speaks; transparent clips; short film | [`references/living-character.md`](references/living-character.md) |

## With a beginner

Explain simply, one step at a time, and do yourself everything that can be done for them. Give honest delays. If the idea is bad (sculpting a dragon in Python), say so and suggest something better.

---

*Original skill offered by a friend of the project and written with their own AI. Thank you both!*
