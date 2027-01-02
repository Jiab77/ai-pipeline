# Light models, for a browser, a phone or a small PC

A model made by script is often ten times too fine for what the screen shows. This page is about taking triangles away without anybody noticing.

**Tried by us** on 2027-01-02, Blender 5.3.1, with a creature and a human drawn live in a WebGL page, on a small PC with only the graphics built into its processor.

## Three lines are enough

```python
less = body.modifiers.new("Less", "DECIMATE")
less.ratio = 4000 / sum(len(p.vertices) - 2 for p in body.data.polygons)        # 4000 = the triangles you want
export("output/light.glb", "SM_Body")                                           # applies it
```

Painted colors and bone weights follow. Measured:

| Model | Before | After | What one sees |
|---|---|---|---|
| Creature of 40 cm, skin full of wrinkles | 75,736 triangles | 8,000 | Same outline and same face, the finest wrinkles are gone |
| Small tree with bark | 61,440 triangles, 1.48 MB | 3,998 triangles, 0.10 MB | Same tree, softer bark; no defect found by `check.py` |

Copying the shading of the fine model onto the light one (*Data Transfer*, custom normals) changed nearly nothing in our test: do not bother.

**Look at both, side by side**, at the size they have on the screen. A number of triangles does not say whether the face is still right.

**Strips of hair hold too**, up to a point: 400 flat locks kept their whole surface with 4 times fewer triangles. With 8 times fewer, they became straight and lost a sixth of it.

## How many?

Where we start from, not limits that we measured:

| Use | Triangles |
|---|---|
| The character that one looks at closely | 40,000 to 80,000 |
| The same one, 15 meters away | 2,000 to 5,000: make a second model, and change it with the distance |
| A crowd, or objects of the setting | 500 to 5,000 |

- On that small PC, a dressed human of 82,839 triangles adds about 4 ms to an image of 1366 x 768. Sitting, standing or walking costs the same.
- **Under 65,536 points** a model keeps short indices, half the size. Count the points, not the triangles: each sharp edge and each seam of a texture counts twice.
- **Colors in the points** (`paint()`) instead of a picture: a creature of 43,500 triangles in less than 0.8 MB, with no texture to load.
- Keep the triangles where the eye goes: the face and the hands. What the clothes hide can be deleted, and the skin cannot show through any more.

## Traps, all met for real

| What you see | Cause | Remedy |
|---|---|---|
| Toes come through the shoes of the light model | The shoe was built with fewer slices, but smoothed as much as the fine one: it shrank | Always build fine, then lighten at the end. Never lighten by changing the numbers of the build |
| The hair looks messy, every lock with its own shine | Each strip has its own light | Normals that start from the middle of the head: the hair is lit as one mass |
| Roots, hairs or threads stretch like rubber when an arm moves | Small separate parts took the weights of the nearest limb, point by point | One separate part = one bone for all its points |
| The face is sharp, the arms look like plastic | To save space, the face kept all its pixels and the arms one fifth of them | Keep the face large, but give the same fine grain to the whole skin, drawn by the material (remedy not tried yet) |
| Too pale in your own page, right in Blender | Colors of the points read by script (`bmesh`, `BYTE_COLOR`) are in sRGB, and a shader computes in linear | `c / 12.92` under 0.04045, otherwise `((c + 0.055) / 1.055) ** 2.4`. A `.glb` already does it |

## For your own page, without a library

A `.glb` is the right choice nearly everywhere. If the page has its own small engine, positions, normals and colors fit in 16-bit whole numbers, with one scale per column: 24 bytes for a point with its bones, and no difference that we could see. A dressed human took 2.0 MB and its picture 0.5 MB.

Not tried: the compressions of glTF (Draco, meshopt), which need their own decoder in the page.
