# Pitfalls met for real, and their remedy

## Shapes and origin

| Symptom | Cause | Remedy |
|---|---|---|
| The object arrives shifted in the game | When merging, Blender keeps the origin of the first part | `export()` bakes positions and rotations: origin = (0, 0, 0) |
| A tool floats above the hand | Origin on the ground instead of the handle | Build the tool around its handle, at (0, 0, 0) |
| Seat in pieces, gaps between the back and the seat | Tilted boxes do not touch | `profile()`: a single shell that follows the curve |
| Rings oval or too large | Scale applied to a ring already turned: wrong axis | Compute the right radius directly in `ring()` |
| 200,000 triangles for an armchair | Smoothing 2 + bevels with 4 segments on each cushion | Smoothing 1, bevel with 2 segments: 4 or 5 times less, no visible difference. For a model already made: [light models](light-models.md) |
| Plant with tiny scattered leaves | Leaves too small | Fewer leaves, larger, in bunches at the end of the branches |

## Faces

| Symptom | Cause | Remedy |
|---|---|---|
| Holes in the game, while everything is solid in Blender | Reversed faces: Blender shows both sides, a game engine only one | `check.py` counts them, `preview.py --backfaces` shows them in pink. Reverse the order of the points of the face, or `mesh.flip_normals()` |
| A band flickers in saw teeth, at times, with a still camera | Two surfaces exactly in the same plane. The light always gets the blame, it is nearly always this | Move one of the two forward by 2 mm (small object) to 1 cm (setting). `check.py` lists them |
| Facets visible on a cylinder | No smoothing, or too few sides | `export()` smooths and keeps the edges above 35° sharp; raise `n` |
| The bare foot shows under the shoe when the character walks | No sole, or a sole turned the wrong way | [Clothes and shoes](clothes.md) |
| Mirrored part turned inside out | Negative scale | `export()` fixes it; otherwise avoid negative scales |

## Materials

| Symptom | Cause | Remedy |
|---|---|---|
| Screen all white | Light too strong, or no image | A real picture of an interface, light between 1 and 1.6 |
| Washed out colors | Hexadecimal color given without conversion to linear | Pass it as text (`"C8BFA8"`): `color()` converts it |
| Marble that looks like a hiking map | Too many regular veins | A few large veins of varying width, a soft halo, then small veins |
| "Glittering" ground with a scan | The highlights of the scan are 3 to 4 times brighter than its average | Limit the shade (minimum and maximum) before multiplying it by the tint |
| Planet or hologram washed out like a bubble | Transparent or additive material in front of a light background | Opaque glowing material; the effect comes from the lines and the rim |
| Texture stretched or gigantic | UV coordinates unrelated to the size | `box_uv(object, tile_in_meters)` |

## Scripts

| Symptom | Cause | Remedy |
|---|---|---|
| Old materials come back in the next model | Scene badly emptied | `clear_scene()` at the start of each function |
| The previous model is in the new file | `export()` without a list takes the whole scene | `clear_scene()`, or `export(..., objects=[...])` |
| A setting has no effect | The function changed is an old one that nobody calls any more | Check the call before looking for a bug |
| Two scripts step on each other | Two constants with the same name in the same space | One prefix per module |
| It crashes on another version | Names changed (EEVEE, emission, export settings) | Test that the setting exists before using it; `material.use_nodes` disappears in 6.0 |
| Animations too fast or too slow after an import | The glTF importer converts seconds with the frame rate of the scene (24 by default) | `scene.render.fps = 30` **before** the import |
| Wrong size for a model with bones, a sphere that nobody made | The glTF importer adds a shape to draw the bones | `check.py` and `preview.py` ignore it; do the same in your scripts (`scene_meshes()`) |
| One failed object stops the whole production | No safety net | `try / except` around each object, with `traceback.print_exc()`, and go on |
| File emptied after an error | Opened for writing before computing its content | Compute, check, and only then write |
