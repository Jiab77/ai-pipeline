# Complete example of a family: planets. One seed = one planet, always the same.
#   blender -b --factory-startup -P example_planets.py -- sheet planets.png            the seeds 1 to 12
#   blender -b --factory-startup -P example_planets.py -- sheet crossed.png 3 7        twelve crosses between the planets 3 and 7
#   blender -b --factory-startup -P example_planets.py -- export 3 7 3+7.4            only the ones the human has chosen
import math
import os
import random
import sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True      # no __pycache__ folder left beside the script
sys.path.insert(0, HERE)
from blender_tools import *

# ---- the genes: everything that changes from one planet to another is here, never in the middle of the code
#         deep     shore    plain    mountain  top
KINDS = {"desert": ("8A4B26", "B87340", "D19A5E", "9A5A34", "F0D9B0"),
         "ice":    ("5F88A8", "9CC0D6", "D6E6EE", "A9BCC9", "FFFFFF"),
         "ocean":  ("0E3554", "2F7F96", "4F7F3A", "7A6A4C", "F2F5F6"),
         "rock":   ("3E3A38", "5A5450", "7B746D", "968E86", "B9B2AA"),
         "toxic":  ("3B2A5E", "6A4A9A", "8FA83A", "5E6E2A", "D9E08A")}
GENES = {"kind": list(KINDS), "radius": (0.7, 1.0), "sea": (-0.25, 0.25), "relief": (0.02, 0.06), "continent": (0.5, 1.3), "cap": (0.70, 1.05), "craters": (0, 24)}
OUTPUT = os.path.join(os.getcwd(), "output")


def planet(g, detail=6):
    """Center = (0, 0, 0). detail 6 = 20,480 triangles, 7 = four times more."""
    bpy.ops.mesh.primitive_ico_sphere_add(subdivisions=detail, radius=1)
    o = bpy.context.object
    o.name = o.data.name = "Planet"
    deep, shore, plain, mountain, top = KINDS[g["kind"]]
    dry = g["kind"] in ("desert", "rock")       # craters stay where there is neither water nor weather
    d = random.Random("craters %s" % g["seed"])
    holes = []
    for _ in range(g["craters"] if dry else 0):
        c = Vector([d.gauss(0, 1) for _ in range(3)]).normalized()
        holes.append((c, 0.08 + 0.26 * d.random() ** 3))

    def crater(p):
        """-1 at the bottom, a raised rim, 0 outside. Returns the depth and the mark it leaves on the color."""
        depth = mark = 0
        for c, size in holes:
            q = (p - c).length / size
            if q < 1.5:
                k = q * q * 1.3 - 1 if q < 1 else 0.3 * (1.5 - q) / 0.5
                depth, mark = depth + k * size * 0.16, k
        return depth, mark

    at = []
    for v in o.data.vertices:
        p = v.co.copy()
        h, (hole, mark) = rough(p, g["continent"], g["seed"], 6) - g["sea"], crater(p)
        v.co = p * g["radius"] * (1 + g["relief"] * (h if dry else max(h, 0)) + hole)        # the sea is flat
        at.append((p, h, mark))
    o.data.update()
    points = iter(at)

    def tint(*_):
        p, h, mark = next(points)
        c = mix(deep, shore, 1 + h * 4) if h < 0 else mix(shore, plain, h * 12) if h < 0.12 else mix(plain, mountain, (h - 0.12) * 4)
        c = mix(c, top, (h - 0.5) * 5)
        c = mix(c, deep, -0.7 * mark) if mark < 0 else mix(c, top, 1.5 * mark)
        return mix(c, top, (abs(p.z) + 0.10 * rough(p, 0.3, g["seed"], 3) - g["cap"]) * 14)       # polar caps
    paint(o, tint)
    o.data.materials.clear()
    o.data.materials.append(painted("Ground", rough=0.75))
    o.data.shade_smooth()
    return o


def named(name):
    """The genes behind a number of the sheet: "7", or "3+7.4" for the fourth cross between 3 and 7."""
    if "+" not in name:
        return genes(int(name), GENES)
    a, rest = name.split("+")
    b, k = rest.split(".")
    return cross(genes(int(a), GENES), genes(int(b), GENES), int(k), GENES)


if __name__ == "__main__":
    todo, *rest = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else ["sheet", "planets.png"]
    if todo == "sheet":
        path, *parents = rest
        if parents:
            family = [named("%s+%s.%d" % (*parents, k)) for k in range(1, 13)]
        else:
            family = [genes(k, GENES) for k in range(1, 13)]
        for g in family:
            print("[GENES]", g["seed"], {k: round(v, 2) if isinstance(v, float) else v for k, v in g.items() if k != "seed"})
        sheet(planet, family, path)
    else:
        for s in rest:
            clear_scene()
            planet(named(s))
            s = s.replace("+", "x").replace(".", "_")
            export(os.path.join(OUTPUT, "planet_%s.glb" % s), "SM_Planet_%s" % s)
