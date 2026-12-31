# From Blender to Unreal

Seen with Unreal 5.8. Menus can change names from one version to the next.

## Import
1. Drop the `.glb` in the Content Browser, then **Import**. Mesh, materials and textures are created.
2. The scale converts by itself: 1 m in Blender = 100 units (cm) in Unreal.
3. Put the object next to a character (1.80 m) to judge its size.

`.glb` by default: a single file, with the materials and the textures. FBX only when the `UCX_` collision hulls are needed, or when a tool requires it.

## Axes: the trap of Y
- The front (+X) stays +X.
- **Y changes sign:** the point (x, y, z) in Blender arrives at (100x, -100y, 100z). The object does not look mirrored, but **its coordinates and angles are**: a door built at 135° ends up at -135°. To have it at 135° in Unreal, build it at 225° (or -135°).
- Apply this to every position copied from Blender (lamps, seats, spawn points).
- Model turned by 90°: fix it once and for all in the import script, not object by object. Assets from other sources (Poly Haven, Mixamo) often do not face +X.

## Glass and Nanite
- **Nanite does not show glass.** Export the panes in a separate object and leave Nanite off on it.
- Nanite is useful on large opaque models, useless on a small prop.

## Collisions
- The collision created on import is a rough **hull**: an arch ends up blocked, the camera gets stuck "inside" the object.
- Small solid object: keep the hull, or a box.
- Setting to walk in: in the Static Mesh, *Collision Complexity* = **Use Complex Collision As Simple**. For a large one, better: visible pieces without collision, plus a simple invisible mesh that carries the collision (see [`large-settings.md`](large-settings.md)).
- `UCX_` hulls in FBX: they work on the model that they surround. Attached to a tiny carrier object, they do not stop the player.

## Import a new version
- Classic symptom: the model is redone, the old one still shows, because the new import went to another folder.
- By script: import each version into its own folder (`Models/<name>/v<date>/`) and always take the last one.
- The old FBX importer adds the name of the file in front of each mesh: look for a name that **contains** yours, not for the exact name.
- Merging actors adds `SM_` by itself: give the name without the prefix, otherwise you get `SM_SM_...`.

## Textures imported by hand
- ORM (`arm` at Poly Haven): red = occlusion, green = roughness, blue = metal. **Untick sRGB**, otherwise the values are wrong.
- Relief: Unreal wants the **DirectX** version (`NormalDX`, `nor_dx`); Blender and glTF want the **OpenGL** version (`NormalGL`, `nor_gl`). In a `.glb`, the import converts it. Wrong version = bumps that become hollows.
- 2K is nearly always enough, even in 1440p. Ten 4K textures compressed at once crashed the import for lack of memory.

## Memory
With ray tracing on a 12 GB card, large rebuilds followed by tests in the game end with "Out of video memory". Save, then restart Unreal between the two.

## Measure a downloaded asset before choosing it
A name says nothing: a "small table" was 53 cm high, a chair 2.27 m. `check.py -- model.gltf` gives its size; or read `min` and `max` of the `POSITION` accessor in the `.gltf` (meters, **Y = height**).

## Realistic characters
See [`metahumans.md`](metahumans.md).

## Unity, Godot
Not tried here. Godot reads `.glb` directly; Unity needs a glTF extension, or an FBX. Check which axis is the front for the engine.
