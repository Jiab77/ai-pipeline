# Realistic humans with MPFB

[MPFB](https://static.makehumancommunity.org/mpfb/) is MakeHuman inside Blender: a free extension that makes a human body from a few numbers, with skin, eyes, hair, clothes and a skeleton. Less beautiful than [MetaHuman](metahumans.md), but everything happens in Blender: no account, no internet once it is installed, and a `.glb` at the end, for any engine and for a browser.

**Tried by us** on 2027-01-02, MPFB 2.0.18, Blender 5.3.1, Linux, on a small PC without a graphics card. What was not tried is marked.

**Limits:** the rule at the top of [`SKILL.md`](../SKILL.md) comes first. And one more, because these bodies are made **without clothes**:
- **Adults only** in what you make by yourself: `age` from 0.5. If the human needs a child for a game, the child is dressed in the same script, before any picture or export, and the skin under the clothes is deleted (`bake_masks=True`, as in the example): no file may hold the naked body.
- **Always dress the body** before a picture. Some skins of the packs have details that nobody needs to see.
- A portrait of a real person needs their agreement.

## Install: a gesture of the human

1. Blender, *Edit > Preferences > Get Extensions*, search **MPFB**, *Install* (46 MB, Blender 4.2 or later). It asks for access to files, it is normal.
2. The bodies come with it. Skins, eyes, hair and clothes are in **packs** to download from the [official page](https://static.makehumancommunity.org/assets/assetpacks.html). Keep the `.zip` as they are.
3. In the 3D view, press `N`, tab **MPFB**, *Apply assets > Library settings > Load pack from zip file*. **The base pack first.** Start Blender again at the end.

The content is copied into Blender's own folder: the `.zip` can then be deleted. We did not try `dress01`, `dress02` and `hair01`.

| Pack | What is in it | Size | License |
|---|---|---|---|
| `cheek01` | cheeks | 0.3 MB | CC0 |
| `dress01` | dresses | 47 MB | CC0 |
| `dress02` | dresses | 153 MB | CC-BY |
| `eyebrows01` | 14 eyebrows, hair by hair | 11 MB | CC0 |
| `eyelashes01` | 5 eyelashes, hair by hair | 3 MB | CC0 |
| `hair01` | hair | 228 MB | CC0 |
| `hair02` | 21 haircuts | 72 MB | CC-BY |
| `hair03` | 14 haircuts | 40 MB | CC-BY |
| `haireditor` | hair and fur made of curves | 18 MB | CC0 |
| **`makehuman_system_assets`** | **the base: start with this one** | 281 MB | CC0 |
| `nose01` | 15 noses | 1 MB | CC0 |
| `skins01` | 23 skins | 104 MB | CC0 |

**Licenses:** the extension is GPL, but the characters that you make belong to you. CC0 = nothing to do. **CC-BY = the name of the author must appear** in the game or next to the picture. Each pack says who made what in `packs/<name>.json`: `example_human.py` reads it and writes `human-1-credits.txt` by itself.

## Start from the example

```bash
blender -b -P scripts/example_human.py -- output 1        # 1 = the seed: another number, another person
```

**Without `--factory-startup`:** it turns off the extensions, MPFB included. It gives a portrait, a full-length picture, a `.glb` with its skeleton and a breathing animation, and the credits. 15 to 20 seconds, 30,000 to 41,000 triangles, 9 MB.

## The functions that matter

```python
from bl_ext.blender_org.mpfb.services.humanservice import HumanService
from bl_ext.blender_org.mpfb.services.targetservice import TargetService
from bl_ext.blender_org.mpfb.services.locationservice import LocationService
```

| Step | Function |
|---|---|
| 1. The body | `HumanService.create_human(macro_detail_dict=...)`: `gender` (0 woman, 1 man), `age` (0.5 = about 25 years), `muscle`, `weight`, `proportions`, `height`, `cupsize`, `firmness`, all from 0 to 1, and `race` = three shares that add up to 1 |
| 2. The details | `TargetService.load_target(human, file, weight=0.5)`. More than 1,200 files in `LocationService.get_mpfb_data("targets")`: `nose/`, `mouth/`, `eyes/`, `chin/`... Left and right are two files, `l-` and `r-`. Those of the packs: `LocationService.get_user_data()`, folder `targets/` |
| 3. The skeleton | `HumanService.add_builtin_rig(human, "mixamo")`. Also `default`, `game_engine`, `cmu_mb`... (not tried) |
| 4. Eyes, hair, clothes | `HumanService.add_mhclo_asset(file, human, asset_type="Hair", subdiv_levels=0, material_type="GAMEENGINE")` |
| 5. The skin | `HumanService.set_character_skin(file, human, skin_type=...)`: `ENHANCED_SSS` for a picture, `GAMEENGINE` for a game |

**The order matters.** The details of the face come before the parts, which are fitted to the shape of the moment. The skeleton comes before them too: each part then takes its weights from the body, and follows it.

With the `mixamo` skeleton, the bones have the names of Mixamo (`mixamorig:LeftArm`), so its animations should fit: see [`animation.md`](animation.md) (not tried yet).

## Traps, all met for real

| What you see | Cause | Remedy |
|---|---|---|
| `No module named bl_ext...`, or `'NoneType' object is not subscriptable` at the import | MPFB is not installed, or turned off by `--factory-startup` | Remove the option |
| Eyes without pupils, an error about `RadiatingFromCoord` | `PROCEDURAL_EYES` is broken in Blender 5.3 | `MAKESKIN` or `GAMEENGINE` |
| **In the game, the back of the head and the teeth show through the face.** Perfect in Blender | MPFB plugs the alpha of every picture: the whole character is exported "translucent" | `solid()` in the example: no alpha on skin and clothes, cut out for hair, eyebrows and eyelashes |
| Pale spots at the bottom of the trousers | The socks of the shoes go through them | Delete the points of the shoes above the hem, as in the example |
| The shoulders swell like balls, arms down | The arm turns alone | Give about a third of the turn to the `Shoulder` bone |
| White teeth between closed lips | The mouth is slightly open at rest | No teeth, or only for somebody who speaks: 7,000 triangles less |
| The hair looks like a helmet | The simplest haircuts of the base pack | `hair02`, `hair03`, or curves |
| The chest and the neck are as smooth as a balloon | The mesh has no collarbones and no tendons: its points are too far apart | Paint them: see "Bones under the skin" |
| The shoulders have corners on a close picture | The same coarse mesh | A *Subdivision* of one level, added last. For a picture only, not for a game |
| A dress built from the body also takes the wrists or a hand | With `mixamo`, the weights of a point do not always add up to 1, so a fixed limit misses some | Compare shares: weight of the arm divided by the sum of all weights |
| A lamp aimed at the head lights the feet | The place of an object is not up to date just after a move | `bpy.context.view_layer.update()` first |
| A transparent plane is missing from the picture, without an error | Two large pictures computed at the same time: not enough memory | One at a time |
| The character looks to the side in the game | MPFB faces -Y, this skill +X | Turn the skeleton by 90° and apply, as in the example |

**Read the `.glb` again** in an empty Blender, and look at it from the front, from behind and **from below**. The first trap was invisible before the export. The shoes of the base pack have a real sole ([why it matters](clothes.md)).

## A face that looks like a picture

For an original character, from a front or three-quarter picture that the human made or has the right to use. **Never a real person without their agreement.**

**By eye**, with the weights of the details in a small `.json`: it gives the right type of face, not the likeness. Tried, and disappointing.

**By calculation**, tried too, and far better:

1. **The same places on both pictures.** A grid graduated in pixels on the picture, enlarged 4 times, and the same one on a picture of the neutral face, turned roughly the same way. Mark 50 to 60 places: corners of the eyes, points along the lids, wings and holes of the nose, outline of the lips, chin. ([`grid.py`](from-a-picture.md) is for flat views in centimeters: a face is turned and in perspective, so count in pixels.)
2. **The outline apart.** Points along the cheeks and the jaw: only their distance to the edge of the model counts, they slide along it.
3. **Let a calculation turn the knobs.** A target file is a list of points and moves (`index x y z`, in decimeters, Y up, Z forward), so the whole face is linear: a least-squares solver with limits (`scipy.optimize.lsq_linear`, weights from 0 to 1) finds about 200 weights and the camera together. Ours ended 4 pixels away on a face 750 pixels wide, in a few seconds.
4. **The last millimeters** with a soft push between the marks (thin plates), the same on both sides of the face.
5. **The colors:** each point of the skin texture is looked up on the picture with the camera found in 3. Where the picture shows the skin from the side, take the other cheek. First flatten the light of the picture, otherwise the shadows are there twice.
6. **The passage to the rest of the skin.** The picture stops at the top of the forehead, on the cheekbones and on the neck. With a narrow edge and one average tone for the whole body, the face looks like a mask: nearly a photo inside, a doll outside. Look at it from a few meters, in movement and in a low quality, not only on a beautiful picture. What we will do, **not tried yet**: a wide passage along the temples, the cheeks and the whole neck, a body tone that starts from the color of the face at each place, then the same fine grain everywhere.

Two traps in the calculation: make the head turn around the middle of the face, not around the feet, otherwise the calculation does not settle; and ask the skull to stay as it is, otherwise it grows where the picture shows only hair.

It needs Python with `numpy` and `scipy`, outside of Blender. The scripts are not in this skill yet.

## Bones under the skin

Tried on a close portrait. The relief is a picture of heights, placed on the skin with its UVs and plugged into a *Bump* node:

1. Draw each bone as a line on the body at rest, seen from the front: collarbones from the base of the throat to the shoulder, two tendons from the same place up to behind the ears, and as negative lines the hollows above the collarbones and the notch of the throat.
2. For each pixel of the texture, take its point on the body and its distance to the line: the height is a bell curve of that distance. Good values: 5 to 7 mm high, 8 to 10 mm wide for a collarbone, 5 mm for a tendon, 2 to 4 mm deep for the hollows.
3. Keep the heights in floats (`float_buffer=True`, `is_data=True`), with *Distance* equal to the whole range in meters. In 8 bits, steps show in the reflections.

Too narrow or too high gives scars and a look of wet plastic. Two things help: a grain of 0.06 mm in the same picture, which breaks the reflections as real pores do, and round lamps (`shape = 'DISK'`), because square ones leave square reflections on the skin.

## Hair

- **Haircuts of the packs:** textured strips, which is what a game or a browser needs. From 1,000 to 45,000 triangles, and two above 98,000: count before choosing.
- **The edge of the hair** looks like a brush when every hair starts thick on light skin. Make the hairs thinner at the root, and darken the skin under the hair little by little.
- **Curves** (`bpy.data.hair_curves`): much more beautiful, for pictures and films only. 42,000 hairs, 1.25 million points: about 80 seconds for a picture on a small PC. `.glb` does not keep them.
- From one to the other: MPFB can make strips from curves (*Generate hair cards*, pack `haireditor`). Not tried yet.

## For a browser or a phone

30,000 to 40,000 triangles and 9 MB for one character is fine for a hero, too much for a crowd. In this order: textures of 512, no body under the clothes, fewer triangles, no eyelashes from a distance. How, and the traps: [`light-models.md`](light-models.md). The pack also has lighter bodies in `proxymeshes/` (not tried).

## Sources

- [First steps](https://static.makehumancommunity.org/mpfb/docs/getting_started.html), [packs and their licenses](https://static.makehumancommunity.org/assets/assetpacks.html)
- The code of the extension itself, in Blender's folder: `extensions/blender_org/mpfb/services/`. The best documentation for scripts.
