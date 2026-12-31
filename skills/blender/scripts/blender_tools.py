# Toolbox to build 3D models by script in Blender (tried with 4.5, 5.0 and 5.3).
# Conventions: meters, Z up, the FRONT of the object = +X, origin = the ground under the object (0, 0, 0).
#
#   from blender_tools import *
#   clear_scene()
#   box("Seat", (0.5, 0.5, 0.08), (0, 0, 0.45), material("Wood", "8A5A33"))
#   export("output/stool.glb", "SM_Stool")
import bpy
import glob
import json
import math
import os
import random
import shutil
import subprocess
import time
import wave
from functools import lru_cache
from mathutils import Euler, Matrix, Vector, noise


# ---------------------------------------------------------------- scene
def clear_scene():
    """Start from scratch: no object, and no material left over from a previous model."""
    for o in list(bpy.data.objects):
        bpy.data.objects.remove(o, do_unlink=True)
    for block in (bpy.data.meshes, bpy.data.materials, bpy.data.curves):
        for x in list(block):
            if x.users == 0:
                block.remove(x)


def _link(name, me, mat):
    o = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(o)
    if mat is not None:
        me.materials.append(mat)
    return o


def _face_outward(me):
    """Turn the faces of a CLOSED shape outward (negative volume = everything is reversed)."""
    v = 0.0
    for f in me.polygons:
        q = [me.vertices[i].co for i in f.vertices]
        v += sum(q[0].dot(q[k].cross(q[k + 1])) for k in range(1, len(q) - 1))
    if v < 0:
        me.flip_normals()


def _rad(rot):
    return [math.radians(a) for a in rot]


# ---------------------------------------------------------------- materials
def color(c):
    """'8A5A33' (hexadecimal, as in a drawing program) or (r, g, b) already linear -> linear (r, g, b).
    Blender computes in linear: a hexadecimal color given without conversion looks washed out."""
    if not isinstance(c, str):
        return tuple(c[:3])
    c = c.lstrip("#")
    v = [int(c[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    return tuple(x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in v)


def _principled(m):
    if not m.node_tree or not m.node_tree.nodes.get("Principled BSDF"):
        m.use_nodes = True      # useless from Blender 5 (already on), needed before
    return m.node_tree.nodes["Principled BSDF"]


def material(name, col, metal=0.0, rough=0.5, light=0.0):
    """Plain material. light > 0: it glows (1 to 1.6 for a screen, 5 to 12 for an LED)."""
    m = bpy.data.materials.get(name)
    if m:
        return m
    m = bpy.data.materials.new(name)
    p = _principled(m)
    c = (*color(col), 1.0)
    p.inputs["Base Color"].default_value = c
    p.inputs["Metallic"].default_value = metal
    p.inputs["Roughness"].default_value = rough
    if light > 0:
        p.inputs["Emission Color"].default_value = c
        p.inputs["Emission Strength"].default_value = light
    m.diffuse_color = c
    m.use_backface_culling = True       # only one side shown, as in a game (otherwise the .glb is "double sided", heavier)
    return m


def glass(name="Glass", tint="C8DDE8", alpha=0.18, rough=0.05):
    """Transparent material. Keep it in a separate object: Nanite (Unreal) does not show glass."""
    m = material(name, tint, rough=rough)
    _principled(m).inputs["Alpha"].default_value = alpha
    m.surface_render_method = "BLENDED"
    m.use_backface_culling = False
    return m


def _image(nt, path, data):
    t = nt.nodes.new("ShaderNodeTexImage")
    t.image = bpy.data.images.load(os.path.abspath(path), check_existing=True)
    t.image.colorspace_settings.name = "Non-Color" if data else "sRGB"
    return t.outputs["Color"]


def image_material(name, image, light=0.0, rough=0.4):
    """A picture on a surface (screen, poster, label). For a screen: light between 1 and 1.6."""
    m = material(name, (1, 1, 1), rough=rough)
    p, nt = _principled(m), m.node_tree
    s = _image(nt, image, False)
    nt.links.new(s, p.inputs["Base Color"])
    if light > 0:
        nt.links.new(s, p.inputs["Emission Color"])
        p.inputs["Emission Strength"].default_value = light
    return m


def textured_material(name, base, normal=None, orm=None, emission=None, light=1.0):
    """PBR material made from images. orm: red = occlusion, green = roughness, blue = metal (glTF / Unreal layout).
    normal: OpenGL version ('NormalGL' or 'nor_gl' files), the one Blender and glTF expect."""
    m = material(name, (1, 1, 1))
    p, nt = _principled(m), m.node_tree
    L = nt.links
    L.new(_image(nt, base, False), p.inputs["Base Color"])
    if orm:
        s = nt.nodes.new("ShaderNodeSeparateColor")
        L.new(_image(nt, orm, True), s.inputs[0])
        L.new(s.outputs[1], p.inputs["Roughness"])
        L.new(s.outputs[2], p.inputs["Metallic"])
        g = bpy.data.node_groups.get("glTF Material Output")        # this exact name: the exporter reads the occlusion there
        if not g:
            g = bpy.data.node_groups.new("glTF Material Output", "ShaderNodeTree")
            g.interface.new_socket("Occlusion", socket_type="NodeSocketFloat")
        o = nt.nodes.new("ShaderNodeGroup")
        o.node_tree = g
        L.new(s.outputs[0], o.inputs[0])
    if normal:
        k = nt.nodes.new("ShaderNodeNormalMap")
        L.new(_image(nt, normal, True), k.inputs["Color"])
        L.new(k.outputs[0], p.inputs["Normal"])
    if emission:
        L.new(_image(nt, emission, False), p.inputs["Emission Color"])
        p.inputs["Emission Strength"].default_value = light
    return m


# ---------------------------------------------------------------- shapes (one Blender object per part)
def box(name, size, pos, mat, rot=(0, 0, 0), bevel=0.01, seg=2):
    """Box with rounded edges. bevel = radius in meters: nothing has a perfect edge in real life."""
    x, y, z = (t / 2 for t in size)
    me = bpy.data.meshes.new(name)
    me.from_pydata([(i * x, j * y, k * z) for k in (-1, 1) for j in (-1, 1) for i in (-1, 1)], [],
                   [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)])
    o = _link(name, me, mat)
    o.location, o.rotation_euler = pos, _rad(rot)
    if bevel:
        b = o.modifiers.new("Bevel", "BEVEL")
        b.width, b.segments = min(bevel, min(size) * 0.45), seg
    return o


def cushion(name, size, pos, mat, rot=(0, 0, 0)):
    """Padded shape. Smoothing 1 and bevel 2: above that, a single seat quickly exceeds 200,000 triangles."""
    o = box(name, size, pos, mat, rot, bevel=min(size) * 0.42, seg=2)
    s = o.modifiers.new("Smooth", "SUBSURF")
    s.levels = s.render_levels = 1
    return o


def _lathe(name, circles, mat, n, caps=True):
    """circles = [(radius, z), ...] from bottom to top."""
    V = [(r * math.cos(math.tau * k / n), r * math.sin(math.tau * k / n), z) for r, z in circles for k in range(n)]
    F = [(i * n + k, i * n + (k + 1) % n, (i + 1) * n + (k + 1) % n, (i + 1) * n + k)
         for i in range(len(circles) - 1) for k in range(n)]
    if caps:
        F += [tuple(reversed(range(n))), tuple(range(len(V) - n, len(V)))]
    me = bpy.data.meshes.new(name)
    me.from_pydata(V, [], F)
    return _link(name, me, mat)


def _lay(o, axis):
    o.rotation_euler = {"X": (0, math.pi / 2, 0), "Y": (-math.pi / 2, 0, 0), "Z": (0, 0, 0)}[axis]


def cylinder(name, radius, length, pos, mat, axis="Z", n=32, radius2=None, bevel=0.0):
    """Cylinder centered on pos (a cone with radius2). axis = 'X', 'Y' or 'Z'."""
    o = _lathe(name, [(radius, -length / 2), (radius if radius2 is None else radius2, length / 2)], mat, n)
    o.location = pos
    _lay(o, axis)
    if bevel:
        b = o.modifiers.new("Bevel", "BEVEL")
        b.width, b.segments, b.limit_method = bevel, 2, "ANGLE"
    return o


def tube(name, a, b, radius, mat, n=16):
    """Straight tube from point a to point b: the simplest way to make legs, arms and bars."""
    a, b = Vector(a), Vector(b)
    o = _lathe(name, [(radius, -(b - a).length / 2), (radius, (b - a).length / 2)], mat, n)
    o.location = (a + b) / 2
    o.rotation_euler = (b - a).to_track_quat("Z", "Y").to_euler()
    return o


def ball(name, radius, pos, mat, scale=(1, 1, 1), n=24):
    m = n // 2
    o = _lathe(name, [(radius * math.sin(math.pi * i / m), -radius * math.cos(math.pi * i / m)) for i in range(1, m)], mat, n)
    o.location, o.scale = pos, scale
    return o


def ring(name, radius, thickness, pos, mat, axis="Z", n=48, m=10):
    """Torus. Give the right radius directly: a scale applied to a ring already turned distorts the wrong axis."""
    V = [((radius + thickness * math.cos(math.tau * j / m)) * math.cos(math.tau * i / n),
          (radius + thickness * math.cos(math.tau * j / m)) * math.sin(math.tau * i / n),
          thickness * math.sin(math.tau * j / m)) for i in range(n) for j in range(m)]
    F = [(i * m + j, ((i + 1) % n) * m + j, ((i + 1) % n) * m + (j + 1) % m, i * m + (j + 1) % m) for i in range(n) for j in range(m)]
    me = bpy.data.meshes.new(name)
    me.from_pydata(V, [], F)
    o = _link(name, me, mat)
    o.location = pos
    _lay(o, axis)
    return o


def curve(pts, n=5):
    """Smooth a line of (x, z) points: the curve goes through every point (Catmull-Rom)."""
    P, out = [pts[0], *pts, pts[-1]], []
    for i in range(1, len(P) - 2):
        p0, p1, p2, p3 = P[i - 1:i + 3]
        for k in range(n):
            t = k / n
            out.append(tuple(0.5 * (2 * p1[j] + (p2[j] - p0[j]) * t + (2 * p0[j] - 5 * p1[j] + 4 * p2[j] - p3[j]) * t * t
                                    + (3 * p1[j] - p0[j] - 3 * p2[j] + p3[j]) * t ** 3) for j in (0, 1)))
    return out + [pts[-1]]


def profile(name, pts, width, thickness, mat, y=0.0, smooth=1):
    """MOLDED part: a shell that follows a profile (x, z) seen from the side, over a width along Y (seat, hood, fairing).
    thickness > 0 or < 0: on which side of the line the matter is added.
    Better than tilted boxes placed end to end, which always leave gaps at the joints."""
    L = curve(pts)
    N = []
    for i in range(len(L)):
        (x0, z0), (x1, z1) = L[max(i - 1, 0)], L[min(i + 1, len(L) - 1)]
        d = math.hypot(x1 - x0, z1 - z0) or 1
        N.append((-(z1 - z0) / d, (x1 - x0) / d))
    V = [(x + nx * e, y + s * width / 2, z + nz * e) for (x, z), (nx, nz) in zip(L, N)
         for e in (0, thickness) for s in (-1, 1)]
    F = []
    for i in range(len(L) - 1):
        a, b = 4 * i, 4 * i + 4
        F += [(a, a + 1, b + 1, b), (a + 2, b + 2, b + 3, a + 3), (a, b, b + 2, a + 2), (a + 1, a + 3, b + 3, b + 1)]
    F += [(0, 2, 3, 1), (len(V) - 4, len(V) - 3, len(V) - 1, len(V) - 2)]
    me = bpy.data.meshes.new(name)
    me.from_pydata(V, [], F)
    _face_outward(me)
    o = _link(name, me, mat)
    b = o.modifiers.new("Bevel", "BEVEL")
    b.width, b.segments, b.limit_method = min(abs(thickness) * 0.4, width * 0.2), 2, "ANGLE"
    if smooth:
        s = o.modifiers.new("Smooth", "SUBSURF")
        s.levels = s.render_levels = smooth
    return o


def panel(name, center, width, height, mat, yaw=0.0, tilt=0.0):
    """Screen or poster: flat surface facing +X, picture upright and complete. tilt = leans backwards (degrees)."""
    w, h = width / 2, height / 2
    me = bpy.data.meshes.new(name)
    me.from_pydata([(0, -w, -h), (0, w, -h), (0, w, h), (0, -w, h)], [], [(0, 1, 2, 3)])
    uv = me.uv_layers.new(name="UVMap")
    for i, c in enumerate(((0, 0), (1, 0), (1, 1), (0, 1))):
        uv.data[i].uv = c
    o = _link(name, me, mat)
    o.location, o.rotation_euler = center, (0, math.radians(-tilt), math.radians(yaw))
    return o


def text(name, words, height, pos, mat, thickness=0.002, yaw=0.0, font=None):
    """Raised text, readable when looking at the front (+X) of the object. height = height of the capitals, in meters."""
    cu = bpy.data.curves.new(name, "FONT")
    cu.body, cu.align_x, cu.align_y, cu.resolution_u = words, "CENTER", "CENTER", 3
    if font:
        cu.font = bpy.data.fonts.load(os.path.abspath(font), check_existing=True)
    tmp = bpy.data.objects.new(name, cu)
    bpy.context.scene.collection.objects.link(tmp)
    bpy.context.view_layer.update()
    k = height / (tmp.dimensions.y or 1)
    cu.extrude = thickness / k / 2
    bpy.context.view_layer.update()
    me = bpy.data.meshes.new_from_object(tmp.evaluated_get(bpy.context.evaluated_depsgraph_get()))
    bpy.data.objects.remove(tmp)
    me.transform(Matrix(((0, 0, 1, 0), (1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 0, 1))) @ Matrix.Scale(k, 4))
    me.materials.clear()
    o = _link(name, me, mat)
    o.location, o.rotation_euler = pos, (0, 0, math.radians(yaw))
    return o


def duplicate(o, name, pos=None, rot=None):
    """Copy a part (a wheel, a bar) without computing it again."""
    c = o.copy()
    c.data = o.data.copy()
    c.name = name
    bpy.context.scene.collection.objects.link(c)
    if pos is not None:
        c.location = pos
    if rot is not None:
        c.rotation_euler = _rad(rot)
    return c


# ---------------------------------------------------------------- textures laid flat
def box_uv(o, tile=1.0):
    """Texture coordinates in METERS: one image covers `tile` meters, on every face, without stretching.
    Call it on a part BEFORE export() when its material comes from textured_material()."""
    dg = bpy.context.evaluated_depsgraph_get()
    me = bpy.data.meshes.new_from_object(o.evaluated_get(dg))
    o.modifiers.clear()
    o.data = me
    uv = me.uv_layers.get("UVMap") or me.uv_layers.new(name="UVMap")
    for f in me.polygons:
        n = f.normal
        ax = max(range(3), key=lambda i: abs(n[i]))
        i, j = ((1, 2), (0, 2), (0, 1))[ax]
        s = (1 if n[ax] >= 0 else -1) * (-1 if ax == 1 else 1)
        for li in f.loop_indices:
            p = me.vertices[me.loops[li].vertex_index].co
            uv.data[li].uv = (s * p[i] / tile, p[j] / tile)
    return o


# ---------------------------------------------------------------- big models: a single mesh
class BigMesh:
    """For a setting made of hundreds of parts: everything goes into a list, a single object at the end.
    Much faster than merging thousands of Blender objects."""

    def __init__(self, name):
        self.name, self.V, self.F, self.I, self.mats = name, [], [], [], []

    def add(self, pts, faces, mat, T=None):
        if mat not in self.mats:
            self.mats.append(mat)
        b = len(self.V)
        self.V += [tuple(T @ Vector(p)) if T else tuple(p) for p in pts]
        self.F += [tuple(b + i for i in f) for f in faces]
        self.I += [self.mats.index(mat)] * len(faces)

    def box(self, size, pos, mat, yaw=0.0):
        x, y, z = (t / 2 for t in size)
        self.add([(i * x, j * y, k * z) for k in (-1, 1) for j in (-1, 1) for i in (-1, 1)],
                 [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)],
                 mat, Matrix.Translation(pos) @ Matrix.Rotation(math.radians(yaw), 4, "Z"))

    def tube(self, a, b, r, mat, n=8, r2=None):
        a, b = Vector(a), Vector(b)
        h, r2 = (b - a).length, r if r2 is None else r2
        cs = [(math.cos(math.tau * k / n), math.sin(math.tau * k / n)) for k in range(n)]
        self.add([(r * c, r * s, 0) for c, s in cs] + [(r2 * c, r2 * s, h) for c, s in cs],
                 [(k, (k + 1) % n, n + (k + 1) % n, n + k) for k in range(n)] + [tuple(reversed(range(n))), tuple(range(n, 2 * n))],
                 mat, Matrix.Translation(a) @ (b - a).to_track_quat("Z", "Y").to_matrix().to_4x4())

    def done(self):
        me = bpy.data.meshes.new(self.name)
        me.from_pydata(self.V, [], self.F)
        for m in self.mats:
            me.materials.append(m)
        me.polygons.foreach_set("material_index", self.I)
        me.update()
        return _link(self.name, me, None)


# ---------------------------------------------------------------- organic shapes (plants, rocks, creatures, planets)
def mix(a, b, t):
    """Between two colors: 0 = a, 1 = b."""
    t = min(max(t, 0), 1)
    return tuple(x + (y - x) * t for x, y in zip(color(a), color(b)))


@lru_cache(maxsize=None)
def _shift(seed):
    r = random.Random("place %s" % seed)
    return Vector([r.uniform(-100, 100) for _ in range(3)])


def rough(p, size, seed=0, detail=4):
    """Natural irregularity at point p, about -1 to 1. size = size of the largest bumps in meters, detail = how many smaller ones are stacked.
    The same seed always gives the same result."""
    return noise.fractal(Vector(p) / size + _shift(seed), 1.0, 2.0, detail)


def limb(name, pts, mat, n=14, steps=6):
    """Tapered tube along a curve, rounded at both ends: pts = [(x, y, z, radius), ...]. Roots, branches, arms, fingers."""
    P, line = [pts[0], *pts, pts[-1]], []
    for i in range(1, len(P) - 2):
        a, b, c, d = P[i - 1:i + 3]
        for t in (k / steps for k in range(steps)):
            line.append([0.5 * (2 * q + (r - p) * t + (2 * p - 5 * q + 4 * r - s) * t * t + (3 * q - p - 3 * r + s) * t ** 3) for p, q, r, s in zip(a, b, c, d)])
    line.append(pts[-1])
    small = max(q[3] for q in pts) * 0.02
    rows = []
    for i, q in enumerate(line):
        d = (Vector(line[min(i + 1, len(line) - 1)][:3]) - Vector(line[max(i - 1, 0)][:3])).normalized()
        rows.append((Vector(q[:3]), d, max(q[3], small)))
    (c0, d0, r0), (c1, d1, r1) = rows[0], rows[-1]
    ends = (0.45, 0.9, 1.35)
    rows = [(c0 - d0 * r0 * math.sin(a), d0, r0 * math.cos(a)) for a in reversed(ends)] + rows + [(c1 + d1 * r1 * math.sin(a), d1, r1 * math.cos(a)) for a in ends]
    V, u = [], d0.orthogonal()
    for c, d, r in rows:
        u = (u - d * u.dot(d)).normalized()         # carried along the curve: no twist
        w = d.cross(u)
        V += [c + (u * math.cos(math.tau * k / n) + w * math.sin(math.tau * k / n)) * r for k in range(n)]
    m = len(rows)
    F = [(i * n + k, i * n + (k + 1) % n, (i + 1) * n + (k + 1) % n, (i + 1) * n + k) for i in range(m - 1) for k in range(n)]
    F += [tuple(reversed(range(n))), tuple(range((m - 1) * n, m * n))]
    me = bpy.data.meshes.new(name)
    me.from_pydata(V, [], F)
    return _link(name, me, mat)


def weld(name, objects, mat, voxel=0.005, smooth=5):
    """Melt CLOSED shapes that overlap into a single skin, without a seam. voxel = size of the details kept, in meters:
    half of it = about 4 times more triangles. Thin parts (leaves, hair) disappear in it: keep them apart, and add them after."""
    o = merge(name, objects)
    r = o.modifiers.new("Remesh", "REMESH")
    r.mode, r.voxel_size = "VOXEL", voxel
    s = o.modifiers.new("Smooth", "SMOOTH")
    s.factor, s.iterations = 0.5, smooth
    bpy.context.view_layer.update()
    me = bpy.data.meshes.new_from_object(o.evaluated_get(bpy.context.evaluated_depsgraph_get()))
    old, o.data = o.data, me
    o.modifiers.clear()
    bpy.data.meshes.remove(old)
    me.name = name
    me.materials.clear()
    me.materials.append(mat)
    me.shade_smooth()
    return o


def relief(o, fn):
    """Push every point along its normal: fn(position) -> meters, negative = hollow. Call it on a dense mesh (after weld)."""
    me = o.data
    N = [v.normal.copy() for v in me.vertices]
    for v, n in zip(me.vertices, N):
        v.co += n * fn(v.co.copy())
    me.update()


def paint(o, fn):
    """Color every point: fn(position, normal) -> color. Needs the material painted(). No image, no UV, and it survives the .glb."""
    me = o.data
    a = me.color_attributes.get("Color") or me.color_attributes.new("Color", "FLOAT_COLOR", "POINT")
    P = [(v.co.copy(), v.normal.copy()) for v in me.vertices]        # read everything, then write: mixed, Blender computes all the normals again at each point
    a.data.foreach_set("color", [x for p, n in P for x in (*color(fn(p, n)), 1.0)])
    me.color_attributes.active_color = a


def painted(name, rough=0.8, metal=0.0):
    """Material that shows the colors of paint(). Every painted part uses the same layer: a .glb only takes one."""
    m = bpy.data.materials.get(name)
    if m:
        return m
    m = material(name, (1, 1, 1), metal, rough)
    n = m.node_tree.nodes.new("ShaderNodeVertexColor")
    n.layer_name = "Color"
    m.node_tree.links.new(n.outputs["Color"], _principled(m).inputs["Base Color"])
    return m


# ---------------------------------------------------------------- pictures
def graphics_card():
    """Cycles on the graphics card when possible (OptiX first for RTX cards), otherwise on the processor."""
    try:
        pr = bpy.context.preferences.addons["cycles"].preferences
        for kind in ("OPTIX", "CUDA", "HIP", "METAL", "ONEAPI"):
            try:
                pr.compute_device_type = kind
            except TypeError:
                continue
            pr.refresh_devices()
            cards = [d for d in pr.devices if d.type == kind]
            if cards:
                for d in pr.devices:
                    d.use = d.type == kind
                return kind
    except Exception:
        pass
    return None


def use_card():
    """Cycles: give the pictures to the graphics card when there is one. Returns its kind, or None (processor)."""
    kind = graphics_card() if bpy.context.scene.render.engine == "CYCLES" else None
    if kind:
        bpy.context.scene.cycles.device = "GPU"
    return kind


# ---------------------------------------------------------------- one script, a whole family
def genes(seed, ranges):
    """The numbers of variant `seed`. ranges = {"height": (0.8, 1.4), "leaves": (5, 9), "bark": ["6E4722", "4A2C14"]}:
    decimals = any value between the two, integers = a whole number, list = one of them.
    Each gene has its own draw: adding one later does not change the others."""
    out = {"seed": seed}
    for name, r in ranges.items():
        d = random.Random("%s %s" % (seed, name))
        out[name] = d.choice(r) if isinstance(r, list) else d.randint(*r) if all(isinstance(x, int) for x in r) else d.uniform(*r)
    return out


def cross(a, b, seed, ranges, change=0.15):
    """Cross two variants, like a gardener: each gene comes from one parent, and one time out of `change` it is drawn again (mutation)."""
    out, new = {"seed": "%s+%s.%s" % (a["seed"], b["seed"], seed)}, genes("%s+%s.%s" % (a["seed"], b["seed"], seed), ranges)
    for name in ranges:
        d = random.Random("%s from %s" % (out["seed"], name))
        out[name] = new[name] if d.random() < change else d.choice((a, b))[name]
    return out


def sheet(build, family, path, columns=4, width=1200, samples=16):
    """One picture with every variant side by side and numbered, seen from the front: the human chooses on it.
    family = list of genes. build(genes) makes ONE variant and returns its object, or the list of its objects."""
    start = time.time()
    clear_scene()
    made = [o if isinstance(o, (list, tuple)) else [o] for o in (build(g) for g in family)]
    bpy.context.view_layer.update()
    size = []
    for objects in made:
        C = [o.matrix_world @ Vector(c) for o in objects for c in o.bound_box]
        size.append([(min(c[i] for c in C), max(c[i] for c in C)) for i in range(3)])
    cell = max(hi - lo for s in size for lo, hi in s[1:]) * 1.2
    rows, high = math.ceil(len(made) / columns), cell * 1.12
    label = material("Label", "E8ECF0", light=1.0)
    for i, (objects, s) in enumerate(zip(made, size)):
        y, z = (i % columns - (columns - 1) / 2) * cell, ((rows - 1) / 2 - i // columns) * high
        for o in objects:
            o.location += Vector((0, y - sum(s[1]) / 2, z + cell * 0.04 - sum(s[2]) / 2))
        n = text("Label", str(family[i]["seed"]), cell * 0.05, (max(q[0][1] for q in size), y, z - high * 0.46), label)
        n.visible_shadow = False
    sc = bpy.context.scene
    r = sc.render
    r.engine, sc.cycles.samples, sc.cycles.use_denoising = "CYCLES", samples, True
    r.resolution_x, r.resolution_y, r.filepath = width, round(width * rows * high / (columns * cell)), os.path.abspath(path)
    for turn, power in (((0, 50, 35), 3.5), ((0, 65, -60), 0.7)):
        sun = bpy.data.objects.new("Sun", bpy.data.lights.new("Sun", "SUN"))
        sun.data.energy, sun.rotation_euler = power, _rad(turn)
        sc.collection.objects.link(sun)
    w = bpy.data.worlds.new("Sheet")
    w.use_nodes = True
    w.node_tree.nodes["Background"].inputs[0].default_value = (0.03, 0.035, 0.045, 1)
    sc.world = w
    cam = bpy.data.objects.new("Camera", bpy.data.cameras.new("Camera"))
    cam.data.type, cam.data.ortho_scale = "ORTHO", max(columns * cell, rows * high)
    far = max(s[0][1] - s[0][0] for s in size) * 3 + cell
    cam.data.clip_end = far * 4
    cam.location, cam.rotation_euler = (far, 0, 0), (math.pi / 2, 0, math.pi / 2)
    sc.collection.objects.link(cam)
    sc.camera = cam
    kind, built = use_card(), time.time()
    bpy.ops.render.render(write_still=True)
    print("[SHEET] %s: %d variants, built in %d s, picture in %d s (%s)" % (path, len(made), built - start, time.time() - built, kind or "processor"), flush=True)


# ---------------------------------------------------------------- long renders
def _read(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return ""


def _run(*command):
    """Output of a system command, empty when it does not exist or fails."""
    if not shutil.which(command[0]):
        return ""
    try:
        return subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def _powershell(command):
    """Windows, and WSL which can start the programs of Windows."""
    return _run("powershell.exe", "-NoProfile", "-Command", command)


def _termux():
    """Android: what termux-battery-status says (temperature of the battery in degrees, percentage, plugged)."""
    try:
        return json.loads(_run("termux-battery-status") or "{}")
    except ValueError:
        return {}


def temperature():
    """Hottest sensor in degrees Celsius, None when there is none. No special rights needed:
    Linux: files of the kernel. NVIDIA card: nvidia-smi. Windows and WSL: thermal zones, in kelvins.
    macOS gives a level, not degrees: 0 nominal -> 50, 1 moderate -> 75, 2 and more (slowed down by the heat) -> 100.
    Android (Termux) gives the battery, much cooler than a processor: 30 -> 55, 40 -> 85, to keep the same thresholds."""
    milli = [_read(f) for d in glob.glob("/sys/class/hwmon/hwmon*") if _read(d + "/name") in ("coretemp", "k10temp", "zenpower", "cpu_thermal", "amdgpu")
             for f in glob.glob(d + "/temp*_input")]
    milli += [_read(z + "/temp") for z in glob.glob("/sys/class/thermal/thermal_zone*") if any(k in _read(z + "/type").lower() for k in ("pkg", "cpu", "soc"))]
    heat = [int(v) / 1000 for v in milli if v.lstrip("-").isdigit()]
    heat += [int(v) for v in _run("nvidia-smi", "--query-gpu=temperature.gpu", "--format=csv,noheader,nounits").split() if v.isdigit()]
    heat += [int(v) - 273 for v in _powershell("(Get-CimInstance Win32_PerfFormattedData_Counters_ThermalZoneInformation).Temperature").split() if v.isdigit()]
    level = _run("notifyutil", "-g", "com.apple.system.thermalpressurelevel").split()
    if level and level[-1].isdigit():
        heat.append({0: 50, 1: 75}.get(int(level[-1]), 100))
    phone = _termux().get("temperature")
    if phone:
        heat.append(max(50, 55 + (phone - 30) * 3))
    heat = [v for v in heat if 10 < v < 130]        # a sensor that is asleep or broken gives 0, -274...
    return max(heat) if heat else None


def battery():
    """Level in percent when the machine runs on its battery. None when it is plugged in, or has no battery."""
    for d in glob.glob("/sys/class/power_supply/*"):        # Linux. "Device": the battery of a mouse or a headset
        if _read(d + "/type") == "Battery" and _read(d + "/scope") != "Device" and _read(d + "/status") == "Discharging" and _read(d + "/capacity").isdigit():
            return int(_read(d + "/capacity"))
    v = _powershell("Get-CimInstance Win32_Battery | ForEach-Object { $_.BatteryStatus; $_.EstimatedChargeRemaining }").split()
    if len(v) >= 2 and v[0] == "1" and v[1].isdigit():      # 1: discharging
        return int(v[1])
    phone = _termux()
    if phone.get("plugged") == "UNPLUGGED":
        return phone.get("percentage")
    mac = _run("pmset", "-g", "batt")
    if "'Battery Power'" in mac and "%" in mac:
        level = mac.split("%")[0].split()[-1]
        return int(level) if level.isdigit() else None
    return None


def cool_down(hot=85, cool=55):
    """Too hot: let the machine breathe until it is cool again. Two thresholds, otherwise it would stop and start all the time.
    A warm room or a battery that charges can keep it above `cool`: it goes on when the temperature has stopped going down.
    Still close to `hot`, because another program is working for example: it waits as long as needed.
    Only the pauses of more than 30 seconds are printed. Returns the length of the pause in seconds."""
    t = temperature()
    if t is None or t < hot:
        return 0
    start = lowest_at = time.time()
    said, first = False, t
    lowest = t
    while t > cool:
        time.sleep(2)
        t = temperature() or 0
        if t < lowest:
            lowest, lowest_at = t, time.time()
        if not said and time.time() - start > 30:
            said = True
            print("[HOT] %d C, now %d C: pause until %d C" % (first, t, cool), flush=True)
        if time.time() - lowest_at > 60 and t < hot - 15:
            break
    if said:
        print("[COOL] %d C after %d s: going on" % (t, time.time() - start), flush=True)
    return time.time() - start


def _half_of_the_cores(why):
    sc = bpy.context.scene
    sc.render.threads_mode, sc.render.threads = "FIXED", max(1, (os.cpu_count() or 2) // 2)
    print("[NOTE] %s: only %d cores from now on" % (why, sc.render.threads), flush=True)


def render_frames(folder, first=None, last=None, pose=None, hot=85, cool=55, low=20):
    """Render an animation picture by picture: 0001.png, 0002.png... Run it again after a stop, it goes on where it was.
    It uses every core, says how long the rest takes, and pauses between two pictures when the machine is too hot (cool_down).
    On battery and under `low` percent, it stops: better than a machine that dies in the middle.
    Without a usable sensor, half of the cores. pose(k): moves the scene for picture k, when there are no keyframes."""
    sc = bpy.context.scene
    first, last = sc.frame_start if first is None else first, sc.frame_end if last is None else last
    path = lambda k: os.path.join(os.path.abspath(folder), "%04d.png" % k)
    todo = [k for k in range(first, last + 1) if not os.path.exists(path(k))]
    os.makedirs(folder, exist_ok=True)
    print("[RENDER] %s" % (use_card() or "processor"), flush=True)
    start, power, before, paused = time.time(), 0, temperature(), 0
    watched = before is not None
    if not watched:
        _half_of_the_cores("no temperature sensor")
    for i, k in enumerate(todo):
        if time.time() - power > 60:
            power, level = time.time(), battery()
            if level is not None and level < low:
                raise RuntimeError("Battery at %d %% and not plugged in: stopped before picture %d. Plug it in and run it again to go on." % (level, k))
        if watched:
            paused += cool_down(hot, cool)
        t = time.time()
        sc.frame_set(k)
        if pose:
            pose(k)
        sc.render.filepath = path(k)[:-4] + "_part.png"        # renamed when complete: a cut picture is never kept
        bpy.ops.render.render(write_still=True)
        os.replace(sc.render.filepath, path(k))
        if i == 0:
            print("[TIME] %d pictures left, about %d min without the pauses" % (len(todo) - 1, math.ceil((time.time() - t) * (len(todo) - 1) / 60)), flush=True)
        elif i * 10 // len(todo) > (i - 1) * 10 // len(todo):
            print("[TIME] %d of %d pictures, %d min of pauses so far" % (i + 1, len(todo), paused // 60), flush=True)
        if watched and start and time.time() - start > 20:      # some sensors measure the case, or never move
            start, heat = 0, temperature()
            if heat is None or heat < 45 and abs(heat - before) < 3:      # a processor in a cool room is cold too, but it moves
                watched = False
                _half_of_the_cores("the sensor says %s C in the middle of a render and did not move, it is not the processor" % heat)
    print("[OK] %s: %d pictures" % (folder, last - first + 1), flush=True)


# ---------------------------------------------------------------- living characters (references/living-character.md)
def skeleton(name, bones):
    """Armature from {bone: (parent or None, start, end)}, positions in meters, in the axes of the world."""
    arm = bpy.data.objects.new(name, bpy.data.armatures.new(name))
    bpy.context.scene.collection.objects.link(arm)
    bpy.ops.object.select_all(action="DESELECT")
    bpy.context.view_layer.objects.active = arm
    arm.select_set(True)
    bpy.ops.object.mode_set(mode="EDIT")
    for b, (up, start, end) in bones.items():
        e = arm.data.edit_bones.new(b)
        e.head, e.tail = start, end
        e.inherit_scale = "NONE"            # a chest that breathes does not blow up the head
        if up:
            e.parent = arm.data.edit_bones[up]
    bpy.ops.object.mode_set(mode="OBJECT")
    for b in arm.pose.bones:
        b.rotation_mode = "QUATERNION"
    return arm


def bind(o, armature, bones, soft=0.02):
    """Attach a mesh to the skeleton. bones = one name: the whole object follows it (eyes, hat).
    bones = {name: radius of the limb}: each point follows the nearest limbs, mixed over `soft` meters at the joints."""
    bpy.context.view_layer.update()
    o.data.transform(o.matrix_world)
    o.matrix_world = Matrix.Identity(4)
    o.data.shade_smooth()
    o.data.set_sharp_from_angle(angle=math.radians(35))
    if isinstance(bones, str):
        o.vertex_groups.new(name=bones).add(range(len(o.data.vertices)), 1.0, "REPLACE")
    else:
        B = [(n, armature.data.bones[n].head_local, armature.data.bones[n].tail_local, r) for n, r in bones.items()]
        groups = {n: o.vertex_groups.new(name=n) for n in bones}
        for v in o.data.vertices:
            near = []
            for n, a, b, r in B:
                d = b - a
                s = min(max((v.co - a).dot(d) / d.length_squared, 0), 1)
                near.append(((v.co - a - d * s).length - r, n))
            near.sort()
            W = [(math.exp(-((q - near[0][0]) / soft) ** 2 * 3), n) for q, n in near[:4]]       # 4 bones per point at most: the limit of glTF
            for w, n in W:
                if w > 0.01:
                    groups[n].add((v.index,), w / sum(x for x, _ in W), "REPLACE")
    o.parent = armature
    m = o.modifiers.new("Armature", "ARMATURE")
    m.object = armature
    return o


def pose(armature, moves, frame=None):
    """Put the skeleton in a pose: {bone: ((rx, ry, rz) in degrees, (x, y, z) in meters, width)}, everything in the axes of the
    world and added to the parent. A bone that is not given goes back to rest. frame: also writes a keyframe there."""
    for b in armature.pose.bones:
        rot, shift, width = moves.get(b.name, ((0, 0, 0), (0, 0, 0), 1))
        r = b.bone.matrix_local.to_3x3()
        b.rotation_quaternion = (r.inverted() @ Euler([math.radians(a) for a in rot]).to_matrix() @ r).to_quaternion()
        b.location, b.scale = r.inverted() @ Vector(shift), (width, 1, width)
        if frame is not None:
            for what in ("rotation_quaternion", "location", "scale"):
                b.keyframe_insert(what, frame=frame)


def stride(u, leg, reach):
    """One leg of a walk on the spot, front = +X. u = place in the loop, 0 to 1 (add 0.5 for the other leg), leg = length from the
    hip to the ANKLE (not to the ground: the foot stays flat), reach = half of a step. Returns (leg angle, foot angle, lift of the leg, drop of the body): angles around Y.
    On the ground, the foot goes back at a constant speed: 4 * reach per loop. The body must move forward by exactly that."""
    u %= 1
    q = max(0.0, u * 2 - 1)                                   # 0 -> 1 while the foot is in the air
    x = reach * (1 - 4 * u) if u < 0.5 else reach * (2 * q * q * (3 - 2 * q) - 1)
    up = math.sin(math.pi * q)
    turn = -math.degrees(math.asin(x / leg))
    drop = leg * (math.cos(math.radians(turn)) - 1) if u < 0.5 else 0.0      # only the leg on the ground carries the body
    return turn, -turn + 28 * up * math.cos(math.pi * q), up * reach * 0.8, drop


def check_walk(armature, feet, moves, n, speed, fps=24):
    """Measure a walk on the spot, front = +X: do the feet hold on the ground while the body moves at `speed` (m/s)?
    moves(k) = the pose of picture k. Prints the slip in millimeters: under 2 for a small character, nobody sees it."""
    sole, slip, low, high = {f: [] for f in feet}, 0.0, 9.0, -9.0
    for k in range(n * 2):
        pose(armature, moves(k % n))
        bpy.context.view_layer.update()
        for f in feet:
            b = armature.data.bones[f]
            p = armature.pose.bones[f].matrix @ b.matrix_local.inverted() @ Vector((b.head_local.x, b.head_local.y, 0))
            sole[f].append((p.x + speed * k / fps, p.z))
    for f, S in sole.items():
        start = None
        for i in range(n // 2, n * 2):
            down = min(S[i][1], S[i - n][1] if i >= n else 9) <= min(z for _, z in S) + 0.001
            start = (S[i][0] if start is None else start) if down else None
            if down:
                slip, low, high = max(slip, abs(S[i][0] - start)), min(low, S[i][1]), max(high, S[i][1])
    print("[WALK] %.3f m/s: the feet slip by %.1f mm at most, their soles are between %.1f and %.1f mm" % (speed, slip * 1000, low * 1000, high * 1000), flush=True)
    return slip


def dress(garment, body, armature):
    """Attach a garment (shoe, shirt, trousers) to the skeleton of the body that wears it: each point takes the weights of the
    closest point of the skin, so both bend together. Put it in place on the body AT REST first."""
    bpy.context.view_layer.update()
    garment.data.transform(garment.matrix_world)
    garment.matrix_world = Matrix.Identity(4)
    garment.vertex_groups.clear()
    for g in body.vertex_groups:
        garment.vertex_groups.new(name=g.name)
    hidden = [m for m in body.modifiers if m.type == "ARMATURE" and m.show_viewport]
    for m in hidden:
        m.show_viewport = False                 # the skin at rest, not in the pose of the moment
    d = garment.modifiers.new("Weights", "DATA_TRANSFER")
    d.object, d.use_vert_data, d.data_types_verts, d.vert_mapping = body, True, {"VGROUP_WEIGHTS"}, "POLYINTERP_NEAREST"
    d.layers_vgroup_select_src, d.layers_vgroup_select_dst = "ALL", "NAME"
    with bpy.context.temp_override(object=garment, active_object=garment, selected_objects=[garment]):
        bpy.ops.object.modifier_apply(modifier=d.name)
    for m in hidden:
        m.show_viewport = True
    garment.parent = armature
    garment.modifiers.new("Armature", "ARMATURE").object = armature
    return garment


def check_clothes(armature, body, garment, bones, moves, n, step=1):
    """Does the skin show where the garment should cover it? bones = the ones it covers entirely (a shoe: foot and toes).
    Looks from 26 sides, from below too, at pictures 0, step, 2 * step... of the movement, like a game engine: only the front of
    a face is visible. Says why when it shows. Returns the share of the points that show, 0 to 1."""
    from mathutils.bvhtree import BVHTree
    index = {body.vertex_groups[b].index for b in bones}
    todo = [v.index for v in body.data.vertices if sum(g.weight for g in v.groups if g.group in index) > 0.95]
    todo = todo[::max(1, len(todo) // 400)]
    if not todo:
        raise ValueError("No point of %s belongs to %s" % (body.name, ", ".join(bones)))
    sides = [Vector((x, y, z)).normalized() for x in (-1, 0, 1) for y in (-1, 0, 1) for z in (-1, 0, 1) if x or y or z]
    seen, why, places = set(), {"nothing in front (hole, no sole, or the skin goes through)": 0, "a face turned the wrong way: invisible in a game": 0}, {}
    for k in range(0, n, step):
        pose(armature, moves(k))
        bpy.context.view_layer.update()
        dg = bpy.context.evaluated_depsgraph_get()
        skin = body.evaluated_get(dg).to_mesh()
        cloth, hide = BVHTree.FromObject(garment, dg), BVHTree.FromObject(body, dg)
        for i in todo:
            p, normal = skin.vertices[i].co, skin.vertices[i].normal
            for d in sides:
                if normal.dot(d) < 0.25 or hide.ray_cast(p + d * 0.0005, d, 9)[0]:
                    continue                    # this side of the skin is not visible from there anyway
                q, wrong, covered = p.copy(), False, False
                for _ in range(8):
                    hit, face, _i, _d = cloth.ray_cast(q + d * 0.00005, d, 9)
                    if hit is None:
                        break
                    covered, wrong, q = face.dot(d) > 0, True, hit
                    if covered:
                        break
                if not covered:
                    seen.add(i)
                    why["a face turned the wrong way: invisible in a game" if wrong else "nothing in front (hole, no sole, or the skin goes through)"] += 1
                    side = "below" if d.z < -0.5 else "above" if d.z > 0.5 else "the side"
                    places[side] = places.get(side, 0) + 1
        body.evaluated_get(dg).to_mesh_clear()
    part = len(seen) / len(todo)
    if part > 0.03:
        print("DEFECT  %s: %.0f %% of the skin under it shows, mostly from %s: %s" % (garment.name, part * 100, max(places, key=places.get), max(why, key=why.get)), flush=True)
    else:
        print("[CLOTHES] %s: no skin shows under it%s, %d points seen from 26 sides" % (garment.name, ", except %.0f %% at the edge of the opening" % (part * 100) if seen else "", len(todo)), flush=True)
    return part


def voice_levels(path, fps=24):
    """How open the mouth is at each picture, 0 to 1, from a recorded voice (.wav, 16 bits: ffmpeg -i voice.mp3 voice.wav)."""
    import numpy as np                       # comes with Blender
    with wave.open(path, "rb") as f:
        if f.getsampwidth() != 2:
            raise ValueError("%s: 16-bit .wav expected" % path)
        a = np.frombuffer(f.readframes(f.getnframes()), np.int16).reshape(-1, f.getnchannels()).mean(axis=1) / 32768
        n = f.getframerate() / fps
    e = [float(np.sqrt(np.mean(a[int(i * n):max(int((i + 1) * n), int(i * n) + 1)] ** 2))) for i in range(math.ceil(len(a) / n))]
    top = float(np.percentile(e, 90)) or 1.0
    e = [min(1.0, max(0.0, (v / top - 0.12) / 0.88)) ** 0.7 for v in e]
    return [e[i] * 0.7 + 0.3 * (e[i - 1] if i else 0) for i in range(len(e))] + [0.0]       # softened a little, closed at the end


def clip_view(center, height, width=310, pixels=420, samples=12):
    """Camera in front (+X) and transparent background, for the clips of a character. `height` = meters seen from top to bottom.
    Returns the pixels per meter: a walk must move by speed (m/s) * this number."""
    sc = bpy.context.scene
    c = bpy.data.objects.new("ClipCamera", bpy.data.cameras.new("ClipCamera"))
    sc.collection.objects.link(c)
    c.data.lens, c.data.sensor_fit, c.data.sensor_height = 85, "VERTICAL", 24
    far = height * 85 / 24
    c.location = Vector(center) + Vector((far, 0, height * 0.1))
    c.rotation_euler = (Vector(center) - c.location).to_track_quat("-Z", "Y").to_euler()
    sc.camera, r = c, sc.render
    r.engine, sc.cycles.samples, sc.cycles.use_denoising, sc.cycles.max_bounces = "CYCLES", samples, True, 3
    r.resolution_x, r.resolution_y, r.resolution_percentage, r.film_transparent = width, pixels, 100, True
    r.image_settings.file_format, r.image_settings.color_mode, r.use_persistent_data = "PNG", "RGBA", True
    return pixels / height


# ---------------------------------------------------------------- export
def merge(name, objects=None, angle=35):
    """Apply modifiers, position, rotation and scale, and merge into ONE object whose origin is (0, 0, 0).
    Without this, Blender keeps the origin of the first part and the object lands in the wrong place in the game.
    Parts attached to a skeleton stay attached to it, whatever its pose."""
    objects = [o for o in (objects or bpy.context.scene.objects) if o.type == "MESH"]
    if not objects:
        raise RuntimeError("Nothing to export: the scene contains no mesh.")
    arms = {m.object for o in objects for m in o.modifiers if m.type == "ARMATURE" and m.object}
    for o in objects:
        for m in o.modifiers:
            if m.type == "ARMATURE":
                m.show_viewport = False             # the shape at rest, not the pose of the moment
    bpy.context.view_layer.update()
    dg = bpy.context.evaluated_depsgraph_get()
    done = []
    for o in objects:
        me = bpy.data.meshes.new_from_object(o.evaluated_get(dg), preserve_all_data_layers=True, depsgraph=dg)
        me.transform(o.matrix_world)
        if o.matrix_world.determinant() < 0:        # negative scale (mirror): the faces get reversed
            me.flip_normals()
        n = bpy.data.objects.new(o.name + "_done", me)
        bpy.context.scene.collection.objects.link(n)
        for g in o.vertex_groups:                   # the weights follow the mesh, not the names of their bones
            n.vertex_groups.new(name=g.name)
        done.append(n)
    for o in objects:
        bpy.data.objects.remove(o, do_unlink=True)
    bpy.ops.object.select_all(action="DESELECT")
    for n in done:
        n.select_set(True)
    bpy.context.view_layer.objects.active = done[0]
    if len(done) > 1:
        bpy.ops.object.join()
    obj = bpy.context.view_layer.objects.active
    obj.name = obj.data.name = name
    obj.data.polygons.foreach_set("use_smooth", [True] * len(obj.data.polygons))
    obj.data.set_sharp_from_angle(angle=math.radians(angle))
    if len(arms) == 1:
        obj.parent = arms.pop()
        obj.modifiers.new("Armature", "ARMATURE").object = obj.parent
    return obj


def export(path, name=None, objects=None, join=True):
    """Write a .glb. join=False: keep the objects separate (shell, glass, doors...).
    Without `objects`, the WHOLE scene goes into the file, including a model exported just before:
    call clear_scene() between two models, or give the list."""
    path = os.path.abspath(path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if join:
        objects = [merge(name or os.path.splitext(os.path.basename(path))[0], objects)]
    objects = [o for o in (objects or bpy.context.scene.objects) if o.type == "MESH"]
    bpy.ops.object.select_all(action="DESELECT")
    for o in objects:
        o.select_set(True)
    bpy.context.view_layer.objects.active = objects[0]
    bpy.ops.export_scene.gltf(filepath=path, export_format="GLB", use_selection=True, export_apply=True, export_yup=True,
                              export_animations=False, export_cameras=False, export_lights=False)
    tri = sum(len(p.vertices) - 2 for o in objects for p in o.data.polygons)
    print("[OK] %s: %d triangles, %.2f MB" % (path, tri, os.path.getsize(path) / 1e6), flush=True)
    return path


def export_animated(path, armature, actions, fps=30):
    """Character or object with a skeleton: one .glb with the mesh, the bones and several named animations.
    Each action goes on its own muted track: without this, they get mixed up or only one is exported."""
    path = os.path.abspath(path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    sc, ad = bpy.context.scene, armature.animation_data_create()
    ad.action = None
    for t in list(ad.nla_tracks):
        ad.nla_tracks.remove(t)
    for n in actions:
        act = bpy.data.actions[n]
        t = ad.nla_tracks.new()
        t.name = n
        b = t.strips.new(n, int(act.frame_range[0]), act)
        if getattr(act, "slots", None) and hasattr(b, "action_slot"):       # Blender 4.4 and later
            b.action_slot = act.slots[0]
        t.mute = True
    for a in [a for a in bpy.data.actions if a.name not in actions]:
        bpy.data.actions.remove(a)
    sc.render.fps = fps
    bpy.ops.object.select_all(action="DESELECT")
    armature.select_set(True)
    for o in sc.objects:
        if o.type == "MESH" and o.find_armature() == armature:
            o.select_set(True)
    bpy.context.view_layer.objects.active = armature
    kw = dict(filepath=path, export_format="GLB", use_selection=True, export_apply=False, export_yup=True, export_skins=True,
              export_animations=True, export_animation_mode="ACTIONS", export_force_sampling=True, export_anim_slide_to_zero=True,
              export_optimize_animation_size=False, export_rest_position_armature=True, export_reset_pose_bones=True,
              export_anim_single_armature=True, export_influence_nb=4, export_cameras=False, export_lights=False)
    known = {p.identifier for p in bpy.ops.export_scene.gltf.get_rna_type().properties}
    bpy.ops.export_scene.gltf(**{k: v for k, v in kw.items() if k in known})       # the settings change from one version to the next
    print("[OK] %s: animations %s" % (path, ", ".join(actions)), flush=True)
    return path
