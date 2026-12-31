# Sheet of 4 pictures of a model (3/4 front, front, side, 3/4 back) to check it without opening Blender.
#   blender -b --factory-startup -P preview.py -- model.glb preview.png
# Options: --scale-figure   adds a 1.80 m figure beside it (to judge the size)
#          --backfaces      paints the back of the faces in pink (what would be a hole in a game)
#          --below          the 4 pictures from below, without the ground: soles, undersides, what shows when a foot is lifted
#          --check          runs check.py first, in the same start of Blender (returns 1 when there is a defect)
#          --size 700       width of one picture          --samples 48   quality
import bpy
import math
import os
import shutil
import sys
import tempfile
import numpy as np
from mathutils import Vector
sys.dont_write_bytecode = True      # no __pycache__ folder left in the skill
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from blender_tools import graphics_card
from check import check, open_model, scene_meshes, transparent


def new_material(name, col, rough=0.9):
    m = bpy.data.materials.new(name)
    if not m.node_tree:
        m.use_nodes = True
    p = m.node_tree.nodes["Principled BSDF"]
    p.inputs["Base Color"].default_value = (*col, 1)
    p.inputs["Roughness"].default_value = rough
    return m


def figure(x, y, z):
    m = new_material("Figure", (.9, .35, .1))
    for r, h, zc in ((.17, .95, .475), (.21, .62, 1.24), (.11, .25, 1.675)):
        bpy.ops.mesh.primitive_cylinder_add(radius=r, depth=h, location=(x, y, z + zc))
        bpy.context.object.data.materials.append(m)


def paint_backfaces():
    for m in bpy.data.materials:
        p = next((n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED"), None) if m.node_tree else None
        if not p or transparent(m):
            continue
        nt = m.node_tree
        out = next(n for n in nt.nodes if n.type == "OUTPUT_MATERIAL")
        g, e, x = (nt.nodes.new(t) for t in ("ShaderNodeNewGeometry", "ShaderNodeEmission", "ShaderNodeMixShader"))
        e.inputs[0].default_value, e.inputs[1].default_value = (1, 0, .8, 1), 2
        nt.links.new(g.outputs["Backfacing"], x.inputs[0])
        nt.links.new(p.outputs[0], x.inputs[1])
        nt.links.new(e.outputs[0], x.inputs[2])
        nt.links.new(x.outputs[0], out.inputs["Surface"])


def preview(model, output, scale_figure=False, backfaces=False, below=False, size=700, samples=48):
    open_model(model)
    sc = bpy.context.scene
    corners = [o.matrix_world @ v.co for o in scene_meshes() for v in o.data.vertices]
    if not corners:
        sys.exit("Nothing to show: no mesh in this file")
    mn = Vector([min(p[i] for p in corners) for i in range(3)])
    mx = Vector([max(p[i] for p in corners) for i in range(3)])
    if backfaces:
        paint_backfaces()
    if scale_figure:
        figure((mn.x + mx.x) / 2, mx.y + .45, mn.z)
        mx.y += .75
        mx.z = max(mx.z, mn.z + 1.8)
    c, r = (mn + mx) / 2, (mx - mn).length / 2

    if not below:
        bpy.ops.mesh.primitive_plane_add(size=r * 60, location=(c.x, c.y, mn.z - r * .002))
        bpy.context.object.data.materials.append(new_material("Ground", (.22, .23, .25)))
    w = bpy.data.worlds.new("Studio")
    sc.world = w
    if not w.node_tree:
        w.use_nodes = True
    w.node_tree.nodes["Background"].inputs[0].default_value = (.55, .62, .72, 1)
    w.node_tree.nodes["Background"].inputs[1].default_value = .55
    for d, power, width in (((2, -2.2, 3), 95, 1.6), ((1.5, 3, 1.6), 30, 2.5), ((-3, .5, 2.5), 60, 1.5)):
        l = bpy.data.lights.new("Lamp", "AREA")
        l.energy, l.size = power * r * r, width * r
        o = bpy.data.objects.new("Lamp", l)
        sc.collection.objects.link(o)
        o.location = c + Vector(d) * r
        o.rotation_euler = (o.location - c).to_track_quat("Z", "Y").to_euler()

    cam = bpy.data.objects.new("Camera", bpy.data.cameras.new("Camera"))
    sc.collection.objects.link(cam)
    sc.camera = cam
    cam.data.lens = 60
    cam.data.clip_start, cam.data.clip_end = r * .01, r * 200
    height = int(size * .75)
    dist = r / math.sin(math.atan(18 * .75 / 60)) * 1.02

    sc.render.engine = "CYCLES"
    kind = graphics_card()
    sc.cycles.device = "GPU" if kind else "CPU"
    sc.cycles.samples, sc.cycles.use_denoising, sc.cycles.max_bounces = samples, True, 5
    sc.render.resolution_x, sc.render.resolution_y, sc.render.resolution_percentage = size, height, 100
    sc.render.image_settings.file_format = "PNG"
    sc.view_settings.view_transform = "Standard" if backfaces else "AgX"

    tmp = tempfile.mkdtemp()
    views = []
    try:
        sides = ((1, -.85, -.6), (1, 0, -.5), (.01, 0, -1), (-1, .85, -.6)) if below else ((1, -.85, .6), (1, 0, .12), (0, -1, .12), (-1, .85, .6))
        for i, d in enumerate(sides):       # +X = the front
            cam.location = c + Vector(d).normalized() * dist
            cam.rotation_euler = (cam.location - c).to_track_quat("Z", "Y").to_euler()
            sc.render.filepath = os.path.join(tmp, "%d.png" % i)
            bpy.ops.render.render(write_still=True)
            im = bpy.data.images.load(sc.render.filepath)
            px = np.empty(size * height * 4, np.float32)
            im.pixels.foreach_get(px)
            views.append(px.reshape(height, size, 4))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    sheet = np.concatenate([np.concatenate(views[2:], 1), np.concatenate(views[:2], 1)], 0)     # Blender counts the lines from bottom to top
    im = bpy.data.images.new("Sheet", size * 2, height * 2)
    im.pixels.foreach_set(sheet.ravel())
    im.filepath_raw, im.file_format = os.path.abspath(output), "PNG"
    im.save()
    print("[OK] %s | %s | computed on: %s" % (output, "from below: 3/4 front, front | straight up, 3/4 back" if below else "top: 3/4 front, front | bottom: side, 3/4 back", kind or "processor"), flush=True)


if __name__ == "__main__":
    a = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:]
    opt = {"size": 700, "samples": 48}
    for flag, name in (("--size", "size"), ("--samples", "samples")):
        if flag in a:
            i = a.index(flag)
            opt[name] = int(a[i + 1])
            del a[i:i + 2]
    flags = [x for x in a if x.startswith("--")]
    a = [x for x in a if not x.startswith("--")]
    unknown = set(flags) - {"--scale-figure", "--backfaces", "--below", "--check"}
    if unknown:
        sys.exit("Unknown option: " + ", ".join(sorted(unknown)))
    if not a:
        sys.exit("Give a file: preview.py -- model.glb [preview.png]")
    code = check(a[0]) if "--check" in flags else 0
    preview(a[0], a[1] if len(a) > 1 else os.path.splitext(a[0])[0] + "_preview.png", "--scale-figure" in flags, "--backfaces" in flags, "--below" in flags, **opt)
    sys.stdout.flush()
    os._exit(code)
