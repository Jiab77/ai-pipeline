# Put a graduated grid on a flat picture (or on a model), to read real measurements instead of guessing them.
#   blender -b --factory-startup -P grid.py -- front.png front_grid.png --height 1.05       (real height, in meters)
#   blender -b --factory-startup -P grid.py -- model.glb model_grid.png --view front        (same grid on your model)
# Values in CENTIMETERS: on the left, the height above the ground; at the top, the distance from the middle of the object.
# Without --height or --width: values in pixels, from the top left corner (useful to choose --box).
# Also prints where the object starts and ends at each height: right only when the object stands out from a plain background.
# The color of the lines follows the object: always one that stands out from it.
# Options: --height 1.05 | --width 0.68   one real measurement of the object, in meters
#          --box 120,40,880,1010          the object in the picture, in pixels (left,top,right,bottom), when it is badly found
#          --step 5                       distance between two lines, in centimeters
#          --view front | side            for a model only (front: seen from +X, side: the front is on the right)
import bpy
import math
import os
import sys
import numpy as np
from mathutils import Vector
from mathutils.bvhtree import BVHTree
sys.dont_write_bytecode = True      # no __pycache__ folder left in the skill
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check import open_model, principled, read_faces

MODELS = (".glb", ".gltf", ".fbx", ".blend")
COLORS = ((.95, .05, .45), (0, .65, .15), (.05, .25, .95), (0, .75, .85), (1, .5, 0), (1, .9, 0))      # the lines take the one that stands out
FONT = {"0": "0e11131519110e", "1": "040c040404040e", "2": "0e11010204081f", "3": "1f02040201110e", "4": "02060a121f0202", "5": "1f101e0101110e",
        "6": "0608101e11110e", "7": "1f010204080808", "8": "0e11110e11110e", "9": "0e11110f01020c", "-": "0000001f000000", ".": "00000000000c0c"}


def load(path):
    """Picture -> array (lines from top to bottom, columns, red green blue alpha)."""
    im = bpy.data.images.load(os.path.abspath(path))
    w, h = im.size
    px = np.empty(w * h * 4, np.float32)
    im.pixels.foreach_get(px)
    return px.reshape(h, w, 4)[::-1].copy()


def save(a, path):
    h, w = a.shape[:2]
    im = bpy.data.images.new("Grid", w, h)
    im.pixels.foreach_set(np.dstack([a[::-1], np.ones((h, w))]).astype(np.float32).ravel())
    im.filepath_raw, im.file_format = os.path.abspath(path), "PNG"
    im.save()


def photo(model, view, size=600):
    """Flat picture of a model, without perspective nor lights: one ray per pixel. Returns (picture, height in meters)."""
    open_model(model)
    faces, _ = read_faces()
    if not faces:
        sys.exit("No mesh in this file")
    pts = [p for f in faces for p in f[0]]
    mn, mx = (Vector([f(p[i] for p in pts) for i in range(3)]) for f in (min, max))
    c, d = (mn + mx) / 2, mx - mn
    look, right = (Vector((-1, 0, 0)), Vector((0, 1, 0))) if view == "front" else (Vector((0, 1, 0)), Vector((1, 0, 0)))
    tree = BVHTree.FromPolygons(pts, [(i, i + 1, i + 2) for i in range(0, len(pts), 3)])
    colors = {}
    for _, _, m, _ in faces:
        p = principled(m)
        colors[m] = np.array(p.inputs["Base Color"].default_value[:3] if p else (.5, .5, .5)) ** (1 / 2.2)
    cell, a = max(d) * 1.08 / size, np.zeros((size, size, 4), np.float32)
    start = c - look * max(d) * 2
    for y in range(size):
        line = start + Vector((0, 0, 1)) * (size / 2 - y - .5) * cell
        for x in range(size):
            _, n, k, _ = tree.ray_cast(line + right * (x + .5 - size / 2) * cell, look)
            if n is not None:
                a[y, x, :3], a[y, x, 3] = colors[faces[k][2]] * (.35 + .65 * abs(n.dot(look))), 1
    return a, d.z


def outline(a):
    """True where the object is: from the transparency, otherwise from the difference with the color of the edges."""
    if a[..., 3].min() < .5:
        return a[..., 3] > .5
    edges = np.concatenate([a[0], a[-1], a[:, 0], a[:, -1]])[:, :3]
    return np.abs(a[..., :3] - np.median(edges, 0)).max(2) > .08


def find_box(m):
    """Left, top, right, bottom of the object. A few isolated pixels do not count."""
    few = max(2, m.shape[0] // 400)
    x, y = np.flatnonzero(m.sum(0) >= few), np.flatnonzero(m.sum(1) >= few)
    if not len(x) or not len(y):
        sys.exit("Object not found in the picture: give its place with --box left,top,right,bottom")
    return x[0], y[0], x[-1] + 1, y[-1] + 1


def line_colors(pixels):
    """The two colors farthest from those of the object: one for the lines, one for the two zero lines."""
    p = pixels[::max(1, len(pixels) // 5000)]
    far = [np.percentile(np.linalg.norm(p - c, axis=1), 20) for c in np.array(COLORS)]       # 80 % of the object is farther than this
    line = int(np.argmax(far))
    zero = max((i for i in range(len(COLORS)) if i != line), key=lambda i: far[i] + np.linalg.norm(np.subtract(COLORS[i], COLORS[line])) / 2)
    return np.array(COLORS[line]), np.array(COLORS[zero])


def write_text(a, x, y, s, k):
    """Digits drawn point by point: no font file, no other library needed."""
    for ch in s:
        for j in range(7):
            row = int(FONT[ch][2 * j:2 * j + 2], 16)
            for i in range(5):
                if row >> (4 - i) & 1:
                    a[max(y + j * k, 0):max(y + (j + 1) * k, 0), max(x + i * k, 0):max(x + (i + 1) * k, 0)] = 0
        x += 6 * k


def ticks(first, last, step):
    return [round(i * step, 6) for i in range(math.ceil(first / step - 1e-6), math.floor(last / step + 1e-6) + 1)]


def runs(row, smallest):
    """Pieces of the object met along a line of the picture: [(start, end), ...]"""
    e = np.flatnonzero(np.diff(np.concatenate([[0], row.astype(int), [0]])))
    out = []
    for a, b in zip(e[::2], e[1::2]):
        if out and a - out[-1][1] < smallest:
            out[-1][1] = b
        elif b - a >= smallest:
            out.append([a, b])
    return out


def grid(source, output, height=None, width=None, box=None, step=None, view="front"):
    if os.path.splitext(source)[1].lower() in MODELS:
        a, height = photo(source, view)
        width = None
    else:
        a = load(source)
    m = outline(a)
    x0, y0, x1, y1 = box or find_box(m)
    a = a[..., :3] * a[..., 3:] + (1 - a[..., 3:])        # transparent -> white
    inside = m[y0:y1, x0:x1]
    line, zero = line_colors(a[y0:y1, x0:x1][inside] if inside.any() else a[y0:y1, x0:x1].reshape(-1, 3))
    real = bool(height or width)
    cm = 100 * (height / (y1 - y0) if height else width / (x1 - x0)) if real else 1.0       # centimeters in one pixel
    mid = (x0 + x1) / 2 if real else 0
    H, W = a.shape[:2]
    if not step:
        longest = max(y1 - y0, x1 - x0) * cm if real else max(H, W)
        step = next(s * 10.0 ** e for e in range(-2, 6) for s in (1, 2, 5) if s * 10.0 ** e * 14 >= longest)

    z = max(1, round(1000 / max(H, W)))         # small pictures are enlarged, so that the values stay readable
    a = np.repeat(np.repeat(a, z, 0), z, 1)
    k = max(2, round(max(H, W) * z / 700))
    left, top = 6 * k * 6, 11 * k
    out = np.ones((H * z + top, W * z + left, 3))
    out[top:, left:] = a
    columns = [(v, (v / cm + mid) * z) for v in ticks(-mid * cm, (W - mid) * cm, step)]
    lines = [(v, (y1 - v / cm) * z) for v in ticks((y1 - H) * cm, y1 * cm, step)] if real else [(v, v * z) for v in ticks(0, H, step)]
    free = 0
    for v, x in columns:
        x, s = min(int(x), W * z - 1) + left, "%g" % v
        out[top - 3 * k // 2:, x:x + max(1, k // 2)] = out[top - 3 * k // 2:, x:x + max(1, k // 2)] * .2 + (zero if v == 0 else line) * .8
        if x - len(s) * 3 * k > free:
            write_text(out, x - len(s) * 3 * k, k, s, k)
            free = x + (len(s) + 1) * 3 * k
    for v, y in lines:
        y, s = min(int(y), H * z - 1) + top, "%g" % v
        out[y:y + max(1, k // 2), left - 3 * k // 2:] = out[y:y + max(1, k // 2), left - 3 * k // 2:] * .2 + (zero if v == 0 else line) * .8
        write_text(out, left - 2 * k - len(s) * 6 * k, y - 3 * k, s, k)
    save(out, output)

    unit = "cm" if real else "pixels"
    print("OBJECT  %g x %g %s, box in the picture: %d,%d,%d,%d" % (round((x1 - x0) * cm, 1), round((y1 - y0) * cm, 1), unit, x0, y0, x1, y1))
    if real:
        for v, y in sorted(lines, reverse=True):
            y = int(y / z)
            if y0 <= y < y1:
                found = runs(m[y, x0:x1], max(2, (x1 - x0) // 200))
                print("height %6g cm: %s" % (v, ", ".join("%.1f to %.1f" % ((x0 + s - mid) * cm, (x0 + e - mid) * cm) for s, e in found) or "nothing"))
    print("[OK] %s | one line every %g %s" % (output, step, unit), flush=True)


if __name__ == "__main__":
    a = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:]
    kinds = {"--height": float, "--width": float, "--step": float, "--view": str, "--box": lambda s: tuple(int(v) for v in s.split(","))}
    opt = {}
    for flag, kind in kinds.items():
        if flag in a:
            i = a.index(flag)
            opt[flag[2:]] = kind(a[i + 1])
            del a[i:i + 2]
    if any(x.startswith("--") for x in a):
        sys.exit("Unknown option: " + next(x for x in a if x.startswith("--")))
    if not a or len(opt.get("box", (0,) * 4)) != 4 or opt.get("view", "front") not in ("front", "side"):
        sys.exit("Usage: grid.py -- picture.png [grid.png] --height 1.05   or   grid.py -- model.glb [grid.png] --view front|side")
    grid(a[0], a[1] if len(a) > 1 else os.path.splitext(a[0])[0] + "_grid.png", **opt)
