# Check a model (.glb, .gltf, .fbx, .blend) before importing it into a game. Changes nothing.
#   blender -b --factory-startup -P check.py -- model.glb
# Returns 0 when all is well, 1 when there is a real defect.
import bpy
import math
import os
import sys
from collections import Counter, defaultdict
from mathutils import Vector
from mathutils.bvhtree import BVHTree


def open_model(path):
    path = os.path.abspath(path)
    ext = os.path.splitext(path)[1].lower()
    if ext == ".blend":
        bpy.ops.wm.open_mainfile(filepath=path)
        return
    bpy.ops.wm.read_factory_settings(use_empty=True)
    if ext in (".glb", ".gltf"):
        bpy.ops.import_scene.gltf(filepath=path)
    elif ext == ".fbx":
        bpy.ops.import_scene.fbx(filepath=path)
    else:
        sys.exit("Format not supported: " + ext)


def scene_meshes():
    """The meshes of the model, without the shapes that Blender only uses to draw the bones (added when it imports a skeleton)."""
    bones = {b.custom_shape for o in bpy.context.scene.objects if o.type == "ARMATURE" for b in o.pose.bones if b.custom_shape}
    return [o for o in bpy.context.scene.objects if o.type == "MESH" and o not in bones]


def principled(m):
    return next((n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED"), None) if m and m.node_tree else None


def transparent(m):
    p = principled(m)
    return bool(p) and (p.inputs["Alpha"].is_linked or p.inputs["Alpha"].default_value < 0.99)


def read_faces():
    """Every face of the scene, in meters: (points, normal, material, object)."""
    faces, objs = [], [o for o in scene_meshes() if not o.hide_render]
    dg = bpy.context.evaluated_depsgraph_get()
    for o in objs:
        e = o.evaluated_get(dg)
        me = e.to_mesh()
        me.calc_loop_triangles()
        pts = [o.matrix_world @ v.co for v in me.vertices]
        for t in me.loop_triangles:
            q = [pts[i] for i in t.vertices]
            n = (q[1] - q[0]).cross(q[2] - q[0])
            if n.length > 1e-12:
                m = me.materials[t.material_index] if len(me.materials) > t.material_index else None
                faces.append((q, n.normalized(), m, o.name))
        e.to_mesh_clear()
    return faces, objs


def reversed_faces(faces, mn, mx, side=48):
    """Cast rays from outside, like 26 cameras: which share hits the BACK of a face?
    A game engine does not show the back: what is counted here would be a hole."""
    solid = [f for f in faces if not transparent(f[2])]
    if not solid:
        return 0, 0, Counter()
    V, F = [], []
    for q, *_ in solid:
        F.append((len(V), len(V) + 1, len(V) + 2))
        V += q
    tree = BVHTree.FromPolygons(V, F)
    c, r = (mn + mx) / 2, (mx - mn).length / 2 * 1.02
    hits, backs, who = 0, 0, Counter()
    for d in [Vector((i, j, k)).normalized() for i in (-1, 0, 1) for j in (-1, 0, 1) for k in (-1, 0, 1) if (i, j, k) != (0, 0, 0)]:
        x = d.orthogonal().normalized()
        y = d.cross(x)
        for i in range(side):
            for j in range(side):
                o = c - d * r * 2 + x * r * (2 * (i + .5) / side - 1) + y * r * (2 * (j + .5) / side - 1)
                p, _, k, _ = tree.ray_cast(o, d)
                if p is None:
                    continue
                hits += 1
                if solid[k][1].dot(d) > 0.05:
                    backs += 1
                    who[(solid[k][3], solid[k][2].name if solid[k][2] else "no material")] += 1
    return hits, backs, who


def _shared_area(A, B):
    """Area of the intersection of two 2D triangles."""
    def turn(p):
        return p if (p[1][0] - p[0][0]) * (p[2][1] - p[0][1]) - (p[1][1] - p[0][1]) * (p[2][0] - p[0][0]) > 0 else p[::-1]
    out, B = turn(A), turn(B)
    for i in range(3):
        a, b = B[i], B[(i + 1) % 3]
        src, out = out, []
        for k in range(len(src)):
            p, q = src[k], src[(k + 1) % len(src)]
            dp = (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
            dq = (b[0] - a[0]) * (q[1] - a[1]) - (b[1] - a[1]) * (q[0] - a[0])
            if dp >= 0:
                out.append(p)
            if (dp > 0 > dq) or (dp < 0 < dq):
                t = dp / (dp - dq)
                out.append((p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t))
        if len(out) < 3:
            return 0.0
    return abs(sum(out[i][0] * out[(i + 1) % len(out)][1] - out[(i + 1) % len(out)][0] * out[i][1] for i in range(len(out)))) / 2


def overlapping_faces(faces, size):
    """Two faces of different materials in the same plane, turned the same way: the picture flickers in the game."""
    tol, smallest = max(size * 1e-5, 2e-4), max((size * 0.004) ** 2, 1e-6)
    planes = defaultdict(list)
    for i, (q, n, m, o) in enumerate(faces):
        if not transparent(m):
            planes[tuple(round(a * 100 + .137) for a in n)].append((n.dot(q[0]), i))
    cases, tries = Counter(), 0
    for group in planes.values():
        group.sort()
        n = faces[group[0][1]][1]
        x = n.orthogonal().normalized()
        y = n.cross(x)
        flat = {}
        for a in range(len(group)):
            da, ia = group[a]
            for b in range(a + 1, len(group)):
                db, ib = group[b]
                if db - da > tol:
                    break
                if faces[ia][2] == faces[ib][2]:
                    continue
                tries += 1
                if tries > 3_000_000:
                    return cases, True
                for i in (ia, ib):
                    if i not in flat:
                        flat[i] = [(p.dot(x), p.dot(y)) for p in faces[i][0]]
                A, B = flat[ia], flat[ib]
                if any(min(p[k] for p in A) >= max(p[k] for p in B) or min(p[k] for p in B) >= max(p[k] for p in A) for k in (0, 1)):
                    continue
                if _shared_area(A, B) > smallest:
                    cases[tuple(sorted(faces[i][2].name if faces[i][2] else "no material" for i in (ia, ib)))] += 1
    return cases, False


def check(path, budget=100_000):
    open_model(path)
    faces, objs = read_faces()
    if not faces:
        print("DEFECT  no mesh in this file")
        return 1
    pts = [p for f in faces for p in f[0]]
    mn = Vector([min(p[i] for p in pts) for i in range(3)])
    mx = Vector([max(p[i] for p in pts) for i in range(3)])
    d, defects, notes = mx - mn, [], []
    print("File        %s (%.1f MB)" % (os.path.basename(path), os.path.getsize(path) / 1e6))
    print("Size        %.2f m long (X) x %.2f m wide (Y) x %.2f m high (Z)" % tuple(d))
    print("Origin      bottom of the model at z = %.3f m, center at x = %.2f, y = %.2f" % (mn.z, (mn.x + mx.x) / 2, (mn.y + mx.y) / 2))
    print("Triangles   %d, in %d object(s)" % (len(faces), len(objs)))
    if len(faces) > budget:
        notes.append("%d triangles: a lot for a prop. Lower the smoothing and the bevel segments, or use Nanite without glass." % len(faces))
    if max(d) > 1000 or max(d) < 0.01:
        notes.append("strange size: is the model really in meters?")
    if abs(mn.z) > max(0.02, d.z * 0.05):
        notes.append("the bottom is not at z = 0 (normal for an object held in the hand or hung on a wall, to be fixed otherwise)")

    mats = {f[2] for f in faces}
    panes = sorted(m.name for m in mats if transparent(m))
    print("Materials   %d%s" % (len(mats), ", transparent: " + ", ".join(panes) if panes else ""))
    if None in mats:
        notes.append("some faces have no material (gray in the game)")
    if panes and len(objs) == 1 and len(mats) > 1:
        notes.append("the glass is in the same object as the rest: Nanite cannot be used. Export it separately.")
    for o in objs:
        textured = [m for m in o.data.materials if m and m.node_tree and any(n.type == "TEX_IMAGE" for n in m.node_tree.nodes)]
        if textured and not o.data.uv_layers:
            defects.append("%s has a texture but no UV coordinates: the image will not show" % o.name)
    for i in bpy.data.images:
        if i.users and max(i.size) > 2048:
            notes.append("image %s is %d x %d: 2048 is nearly always enough (video memory)" % (i.name, *i.size))

    hits, backs, who = reversed_faces(faces, mn, mx)
    share = 100 * backs / max(hits, 1)
    print("Reversed    %.2f %% of the visible surface shows the back of a face" % share)
    if share > 0.3:
        defects.append("reversed faces (holes in the game): " + ", ".join("%s / %s" % k for k, _ in who.most_common(5)))
    cases, cut = overlapping_faces(faces, max(d))
    print("Overlapping %d pair(s) of faces in the same plane%s" % (sum(cases.values()), " (check interrupted, very heavy model)" if cut else ""))
    if cases:
        defects.append("overlapping faces (they will flicker): " + ", ".join("%s on %s" % k for k, _ in cases.most_common(5)) + ". Move one of the two forward by 2 mm to 1 cm.")

    for x in notes:
        print("NOTE    " + x)
    for x in defects:
        print("DEFECT  " + x)
    print("RESULT: " + ("%d defect(s) to fix" % len(defects) if defects else "no defect found"), flush=True)
    return 1 if defects else 0


if __name__ == "__main__":
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:]
    if not args:
        sys.exit("Give a file: check.py -- model.glb")
    code = max(check(a) for a in args)
    sys.stdout.flush()
    os._exit(code)
