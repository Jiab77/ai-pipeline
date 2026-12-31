# Organic shapes, and whole families of them

For what nature makes: plants, rocks, planets, mushrooms, creatures. For machines and furniture, keep the shapes with rounded edges.

## Four tools, in this order
1. **`limb()`**: tubes that get thinner along a curve, for everything that grows. Add `ball()` for the large volumes. At this step it looks like a balloon animal: normal.
2. **`weld()`**: melts them into a single skin. The parts must be closed and overlap. `voxel` is the size of the details kept.
3. **`relief()`**: folds, bark, bumps, craters. `rough(p, size, seed)` gives the natural irregularity: a large one for the shape, a small one for the skin.
4. **`paint()`** with the material `painted()`: color of each point, without image nor UV. Use the position (belly, back, feet in the earth), the normal (snow on top) and `rough()` (spots).

```python
skin = painted("Bark", rough=0.8)
trunk = limb("Trunk", [(0, 0, 0, .12), (.02, 0, .5, .09), (.10, .03, 1.1, .05)], skin)
branch = limb("Branch", [(.05, .01, .7, .05), (.2, .2, .95, .03), (.25, .4, 1.3, .01)], skin)
tree = weld("Tree", [trunk, branch], skin, voxel=0.012)
relief(tree, lambda p: 0.012 * rough((p.x * 4, p.y * 4, p.z), 0.25))            # stretched upwards: fibers
paint(tree, lambda p, n: mix("4A2C14", "8A6A42", 0.5 + rough(p, 0.1)))
```

- **Thin parts** (leaves, hair, petals) disappear in the weld: add them afterwards.
- **Triangles:** a 40 cm character took 110,000 with voxels of 2.1 mm, 229,000 with 1.3 mm. For a game, start large.
- **One color layer** in a `.glb`: every painted part uses `painted()`.
- **Not for a realistic human:** the skin has no loops around the eyes and the mouth. Start from an existing base: [`metahumans.md`](metahumans.md).

## One script, a whole family
Complete example: `scripts/example_planets.py`.

1. **Genes at the top of the script:** each number that may change, with its limits. Nothing random anywhere else.
2. **One seed = one variant**, always the same: `genes(7, GENES)`.
3. **`sheet()`**: twelve variants on one picture, numbered. The human says "3, 7 and 11".
4. **`cross()`**: the human likes 3 and 7, you make twelve crosses between them, and they choose again. Two or three rounds are worth more than an hour of settings.
5. **Export only the chosen ones.**

Measured on a small laptop: 12 planets of 20,480 triangles built in 4 seconds, their sheet drawn in 25. The same seed gives the same file, byte for byte, with the same version of Blender.

Good for: rocks, trees, planets, debris, crowds of small creatures. Useless for one precise object with measurements.

## Free or coherent? Ask the human
It is their project, so it is their taste. Ask before writing the genes:

- **Free:** a surreal creature, a Picasso, three heads and a snake for a tail. Wide limits, crosses between anything. No remark about what is "realistic".
- **Coherent:** a world where everything seems to belong together, for a game for example. Then **no chimeras**:
  - **Families, not chaos.** A family has its skeleton, its proportions and its palette; only a few genes move, within narrow limits. Another silhouette = another family.
  - **Cross only inside a family**, as nature does.
  - **Genes that depend on each other:** heavy body, thick legs; long neck, long tail to balance it. Compute the second one from the first, do not draw it.
  - **The place decides:** climate, gravity and ground give the colors and the skin. All the families of one place share a palette.
  - **Look at the extremes:** besides the random sheet, make one with every gene at its lowest, then at its highest. If those hold, the family holds.

In both cases, before it goes into the project: `check.py` without a defect, the weight in triangles, and **the human approves**.

## Children and real people
A family of humans, realistic or not, starts at the adult age: it is a limit of the age gene, so neither the draw nor the cross can go under it. Never the likeness of a real person.
