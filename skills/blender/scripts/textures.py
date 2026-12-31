# Make PBR textures that repeat without a seam on the 4 edges, without any starting image.
#   blender -b --factory-startup -P textures.py -- folder --type paint --name Shell --color C8BFA8 --wear 1.0
#   types: paint (worn painted sheet metal, in panels), metal (brushed), fabric
# Writes <name>_B.png (color), <name>_N.png (relief, OpenGL version) and <name>_ORM.png (occlusion, roughness, metal).
# To be used with textured_material(), then box_uv(). Needs numpy, shipped with Blender.
import argparse
import os
import sys
import numpy as np


def noise(n, beta, seed, ax=1.0, ay=1.0, kmin=0):
    """Repeating noise (made of frequencies, so periodic: the seam is exact).
    beta 0.8 = fine grain, 1.5 = stains, 2.2 = clouds. ax or ay > 1: stretched one way (drips, brushing)."""
    f = np.fft.rfft2(np.random.default_rng(seed).standard_normal((n, n)))
    ky, kx = np.fft.fftfreq(n)[:, None] * n * ay, np.fft.rfftfreq(n)[None, :] * n * ax
    k = np.sqrt(kx * kx + ky * ky)
    k[0, 0] = 1
    f *= k ** (-beta / 2 - .5) * (k >= kmin)
    f[0, 0] = 0
    z = np.fft.irfft2(f, s=(n, n))
    return (z - z.mean()) / z.std()


def blur(a, s):
    ky, kx = np.fft.fftfreq(a.shape[0])[:, None], np.fft.rfftfreq(a.shape[1])[None, :]
    return np.fft.irfft2(np.fft.rfft2(a) * np.exp(-2 * (np.pi * s) ** 2 * (kx * kx + ky * ky)), s=a.shape)


def ramp(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def mix(a, b, m):
    return a * (1 - m[..., None]) + np.asarray(b) * m[..., None]


def drip(m, length):
    """Spread a mask downwards: the rust running under a chip."""
    a, o, acc = np.exp(-1.0 / length), np.zeros_like(m), np.zeros(m.shape[1])
    for _ in range(2):                      # two rounds: the bottom meets the top without a seam
        for y in range(m.shape[0]):
            acc = np.maximum(acc * a, m[y])
            o[y] = acc
    return o


def normal(h, strength):
    """OpenGL relief map (green upwards) from a height."""
    dx = (np.roll(h, -1, 1) - np.roll(h, 1, 1)) * strength
    dy = (np.roll(h, -1, 0) - np.roll(h, 1, 0)) * strength
    v = np.dstack([-dx, dy, np.ones_like(h)])
    return v / np.linalg.norm(v, axis=2, keepdims=True) * .5 + .5


def panels(n, seed, depth=4, smallest=.14):
    """Irregular grid of metal sheets: (number of the panel, distance to the joint in pixels)."""
    r, ids, d, k = np.random.default_rng(seed), np.zeros((n, n), int), np.zeros((n, n)), [0]
    smallest = int(smallest * n)

    def cut(x0, y0, x1, y1, p):
        w, h = x1 - x0, y1 - y0
        if p == 0 or max(w, h) < 2 * smallest or (p < depth - 2 and r.random() < .22):
            k[0] += 1
            ids[y0:y1, x0:x1] = k[0]
            d[y0:y1, x0:x1] = np.minimum(np.minimum(np.arange(w), np.arange(w)[::-1])[None, :], np.minimum(np.arange(h), np.arange(h)[::-1])[:, None])
        elif w * r.uniform(.7, 1.3) > h:
            c = int(x0 + w * r.choice([.33, .5, .5, .66]))
            cut(x0, y0, c, y1, p - 1), cut(c, y0, x1, y1, p - 1)
        else:
            c = int(y0 + h * r.choice([.33, .5, .5, .66]))
            cut(x0, y0, x1, c, p - 1), cut(x0, c, x1, y1, p - 1)
    cut(0, 0, n, n, depth)
    return ids, d


def linear(hexa):
    v = np.array([int(hexa.lstrip("#")[i:i + 2], 16) / 255 for i in (0, 2, 4)])
    return np.where(v <= .04045, v / 12.92, ((v + .055) / 1.055) ** 2.4)


def paint(n, col, wear, g):
    """Painted sheet metal: joints, chips down to the metal on the edges, halo of rust, drips. Wear follows a logic: edges first."""
    e = n / 2048
    ids, d = panels(n, g)
    shade = np.random.default_rng(g + 50).normal(0, 1, ids.max() + 1)[ids]
    joint, edge = 1 - ramp(1.5 * e, 5 * e, d), np.exp(-d / (26 * e))
    cloud, medium, fine = noise(n, 2.2, g + 1), noise(n, 1.5, g + 2, kmin=6), noise(n, .8, g + 3, kmin=30)
    field = medium * .75 + fine * .33 + cloud * .45 + edge * 1.25 + (wear - 1) * .8
    chip, halo = ramp(2.30, 2.48, field), ramp(1.75, 2.4, field)
    drips = blur(drip(np.clip(chip * ramp(-.2, 1.2, fine) + joint * ramp(.9, 1.8, medium) * .7 * min(wear, 1), 0, 1), 210 * e), 1.2)
    c = np.ones((n, n, 3)) * col * (1 + .055 * shade + .05 * cloud + .02 * fine)[..., None]
    c = mix(c, c * [.62, .53, .42], ramp(-.3, 2.4, cloud + .5 * medium) * .38 * min(wear, 1))
    c = mix(c, [.115, .058, .026], np.clip(drips * .48, 0, 1))
    c = mix(c, [.20, .078, .024], halo * .60)
    c = mix(c, [.030, .022, .017], chip * .95)
    c = mix(c, [.020, .016, .013], joint * .72)
    return c, blur(shade * .35 - joint * 3 - chip * 1.1 + fine * .05, .7), 1.1, 1 - .6 * joint - .3 * np.exp(-d / (9 * e)), .52 + .07 * cloud + .22 * halo - .05 * shade, chip * .55


def metal(n, col, wear, g):
    lines, cloud, fine = noise(n, .7, g, ax=.02, ay=1.0, kmin=8), noise(n, 2.2, g + 1), noise(n, .8, g + 2, kmin=30)
    c = np.ones((n, n, 3)) * col * (1 + .06 * lines + .05 * cloud)[..., None]
    dirt = ramp(.8, 2.4, cloud + .3 * fine + (wear - 1))
    c = mix(c, c * [.45, .38, .32], dirt * .6)
    return c, lines * .25, .6, 1 - .15 * dirt, .30 + .06 * lines + .05 * cloud + .25 * dirt, 1 - .5 * dirt


def fabric(n, col, wear, g):
    y, x = np.mgrid[0:n, 0:n] * (2 * np.pi * 128 / n)            # 128 threads per tile: whole number = exact seam
    even = np.sign(np.sin(x / 2) * np.sin(y / 2))
    thread = np.where(even > 0, np.abs(np.sin(x / 2)), np.abs(np.sin(y / 2)))
    cloud, fine = noise(n, 2.0, g), noise(n, .8, g + 1, kmin=30)
    c = np.ones((n, n, 3)) * col * (.72 + .36 * thread + .05 * cloud * wear + .05 * fine)[..., None]
    return c, thread * 1.6 + fine * .08, .8, .55 + .45 * thread, .93 + .03 * cloud, np.zeros((n, n))


def write(a, path):
    a = np.clip(a, 0, 1)
    try:
        from PIL import Image
        Image.fromarray((a * 255 + .5).astype(np.uint8)).save(path)
    except ImportError:
        import bpy
        h, w = a.shape[:2]
        im = bpy.data.images.new("t", w, h)
        im.colorspace_settings.name = "Non-Color"
        im.pixels.foreach_set(np.dstack([a[::-1], np.ones((h, w))]).astype(np.float32).ravel())
        im.filepath_raw, im.file_format = os.path.abspath(path), "PNG"
        im.save()
        bpy.data.images.remove(im)


def make(folder, name, kind="paint", hexa="C8BFA8", wear=1.0, n=2048, seed=1):
    os.makedirs(folder, exist_ok=True)
    c, h, strength, ao, rough, met = {"paint": paint, "metal": metal, "fabric": fabric}[kind](n, linear(hexa), wear, seed)
    base = os.path.join(folder, name)
    write(np.clip(c, 0, 1) ** (1 / 2.2), base + "_B.png")      # the colors are computed in linear, the image is in sRGB
    write(normal(h, strength * n / 2048), base + "_N.png")
    write(np.dstack([np.clip(ao, 0, 1), np.clip(rough, .05, .98), np.clip(met, 0, 1)]), base + "_ORM.png")
    print("[OK] textures", base, flush=True)
    return base


if __name__ == "__main__":
    p = argparse.ArgumentParser(prog="textures.py")
    p.add_argument("folder")
    p.add_argument("--type", default="paint", choices=("paint", "metal", "fabric"))
    p.add_argument("--name")
    p.add_argument("--color", default="C8BFA8")
    p.add_argument("--wear", type=float, default=1.0, help="0 = new, 1 = worn, 2 = wreck")
    p.add_argument("--size", type=int, default=2048)
    p.add_argument("--seed", type=int, default=1)
    a = p.parse_args(sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else None)
    make(a.folder, a.name or a.type.capitalize(), a.type, a.color, a.wear, a.size, a.seed)
