# Large settings: buildings, vehicles to walk in, whole places

## Build
- **One large mesh per piece** with the `BigMesh` class, not thousands of objects: it is much faster.
- **Named measurements at the top of the script**, shared with the code of the game when both must match. Write a small `.json` of reference points next to the `.glb` (doors, seats, lamps, arrival points): the game reads it instead of copying numbers.
- **A single random seed** (`random.Random(42)`): the model is the same at each build.
- **Draw surfaces in meters:** a function `f(u, v, offset)` that returns a point of the shell. Plates, pipes and markings then sit on it and stay on the curve.
- Layer the details: silhouette, then large plates, then small technical modules. From far away, only the silhouette counts.

## Cut for the engine
A single block of 300,000 triangles is badly lit (Lumen wants simple pieces) and cannot be hidden in parts.
- Separate floors, ceilings, walls, furniture, and **always the panes**.
- Room to visit: three models, `_shell`, `_inside`, `_glass`.
- Many identical pieces: place them as instances in the engine, not merged in Blender.

## Collisions
Visible pieces **without** collision, plus a simple invisible mesh that carries all of it ("complex as simple" in Unreal). Include the pillars and the blocks at the back: they are always forgotten, and the player walks into them.

## Check without playing
1. **Is what you see solid?** From points where people walk, cast horizontal rays at 0.25 m, 0.90 m and 1.70 m, once on the visible mesh, once on the collision (`mathutils.bvhtree.BVHTree.ray_cast`). Solid farther than visible by more than 50 cm = a wall to walk through. Ignore grazing rays (false alarms).
2. **Can you go everywhere?** Map of the places where the character can stand (capsule with a radius of 35 cm, 1.80 m high, step of 45 cm): everything must be connected.
3. **Headroom:** 2 m everywhere. Stairs under a ceiling at 1.50 m do happen.
4. `check.py` on each piece.

These checks find in a minute what an hour of play misses. They do not replace a real try in the game.

## Enlarge an existing setting
- Multiply the structure, **not the furniture**: for a bench or a pot, only move the point where it stands, and add more of them.
- Check everything again: a post that stuck out by 8 cm now sticks out by 60, two faces that shared 1 m now flicker over 7.
- Light: a place 3 times larger needs lamps about 9 times stronger, with a radius 3 times longer.

## Useful figure
A 45 m vehicle to visit on two levels fits in 70,000 triangles, a whole place in 300,000.
