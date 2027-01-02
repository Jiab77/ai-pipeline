# Complete example: a realistic adult, dressed, with a skeleton, one different person per seed. Needs MPFB and its packs: references/humans.md
# blender -b -P example_human.py -- output [seed]      a picture, a .glb for a game, and the credits of what was used
# WITHOUT --factory-startup: that option turns off the extensions of Blender, and MPFB is one.
import bmesh, glob, json, os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from blender_tools import *
try:
    from bl_ext.blender_org.mpfb.services.humanservice import HumanService
    from bl_ext.blender_org.mpfb.services.targetservice import TargetService
    from bl_ext.blender_org.mpfb.services.locationservice import LocationService
    from bl_ext.blender_org.mpfb.services.exportservice import ExportService
except (ImportError, TypeError):                          # TypeError: MPFB is there, but turned off
    sys.exit("DEFECT: MPFB was not found. Install it (references/humans.md), and run without --factory-startup.")

ARGV = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
OUT, SEED = os.path.abspath(ARGV[0] if ARGV else "output"), int(ARGV[1]) if len(ARGV) > 1 else 1
DATA, CREDITS = LocationService.get_user_data(), set()
CARDS = {name: card for f in glob.glob(os.path.join(DATA, "packs", "*.json")) for name, card in json.load(open(f, encoding="utf-8")).items()}
clear_scene()

def asset(kind, name):
    """The file of an asset, and its author written down for the credits."""
    found = [f for f in glob.glob(os.path.join(DATA, kind, name, "*")) if f.endswith(".mhmat" if kind == "skins" else ".mhclo")]
    if not found:
        sys.exit("DEFECT: %s/%s is missing. Which pack was not loaded?" % (kind, name))
    c = CARDS.get(name, {})
    CREDITS.add("%s: %s, by %s, %s" % (name, c.get("license", "license unknown"), c.get("author", "unknown"), c.get("source", "")))
    return sorted(found)[0]

# ---------------- 1. who: adults only (age 0.5 = about 25 years), each gene in its own range
G = genes(SEED, {"woman": [True, False], "age": (0.5, 0.75), "muscle": (0.35, 0.7), "weight": (0.35, 0.65), "height": (0.45, 0.7),
                 "asian": (0.0, 1.0), "caucasian": (0.0, 1.0), "african": (0.0, 1.0),
                 "nose": (0.0, 0.8), "jaw": (0.0, 0.6), "hair_w": ["bob01", "braid01", "long01", "ponytail01"], "hair_m": ["short01", "short02", "short03", "short04"]})
total = G["asian"] + G["caucasian"] + G["african"]
race = {r: G[r] / total for r in ("asian", "caucasian", "african")}
human = HumanService.create_human(macro_detail_dict=dict(gender=0.0 if G["woman"] else 1.0, age=G["age"], muscle=G["muscle"], weight=G["weight"],
                                  proportions=0.6, height=G["height"], cupsize=0.5, firmness=0.5, race=race))
# details of the face: BEFORE the eyes, the hair and the clothes, which are fitted to the shape of the moment
for folder, name, weight in (("nose", "nose-hump-incr", G["nose"]), ("chin", "chin-width-incr", G["jaw"])):
    TargetService.load_target(human, os.path.join(LocationService.get_mpfb_data("targets"), folder, name + ".target.gz"), weight=weight)

# ---------------- 2. the skeleton first, then the parts: each one takes its weights from the body
rig = HumanService.add_builtin_rig(human, "mixamo")
skin = asset("skins", "%s_%s_%s" % ("young" if G["age"] < 0.65 else "middleage", max(race, key=race.get), "female" if G["woman"] else "male"))
# no teeth here: 7,000 triangles that shine between the lips. Add ("Teeth", "teeth_base") for somebody who speaks
WEAR = [("Eyes", "high-poly"), ("Eyebrows", "eyebrow001"), ("Eyelashes", "eyelashes02"), ("Hair", G["hair_w"] if G["woman"] else G["hair_m"]),
        ("Clothes", "female_casualsuit01" if G["woman"] else "male_casualsuit01"), ("Clothes", "shoes02")]
parts = [HumanService.add_mhclo_asset(asset(kind.lower(), name), human, asset_type=kind, subdiv_levels=0, material_type="GAMEENGINE") for kind, name in WEAR]
suit, shoes = parts[-2:]                                   # the socks of these shoes go through the trousers: cut them above the hem
hem, bm = min(v.co.z for v in suit.data.vertices) + 0.03, bmesh.new()
bm.from_mesh(shoes.data); bmesh.ops.delete(bm, geom=[v for v in bm.verts if v.co.z > hem], context="VERTS"); bm.to_mesh(shoes.data); bm.free()
HumanService.set_character_skin(skin, human, skin_type="ENHANCED_SSS")
bpy.ops.object.select_all(action="DESELECT")               # MPFB looks towards -Y, this skill towards +X
rig.rotation_euler.z = math.radians(90)
for o in (rig, human, *parts): o.select_set(True)
bpy.context.view_layer.objects.active = rig
bpy.ops.object.transform_apply(location=False, rotation=True, scale=False)
print("[BONES]", len(rig.data.bones), [b.name for b in rig.data.bones][:12], flush=True)

# ---------------- 3. arms down, and a picture
for b in rig.pose.bones: b.rotation_mode = "QUATERNION"
def stand(a=0):
    """Arms down; `a` = the breath, -1 to 1. The shoulder takes a part of the turn: with the arm alone, it swells like a ball."""
    M = {"mixamorig:Spine1": ((0, -0.6 * a, 0), (0, 0, 0), 1)}
    for side, k in (("Left", 1), ("Right", -1)):
        M["mixamorig:%sShoulder" % side] = ((-10 * k, 0, 0), (0, 0, 0), 1)
        M["mixamorig:%sArm" % side] = (((-26 - a) * k, 0, 0), (0, 0, 0), 1)
    return M
pose(rig, stand())
bpy.context.view_layer.update()
dg = bpy.context.evaluated_depsgraph_get()
TOP = max((o.matrix_world @ v.co).z for o in (human, *parts) for v in o.evaluated_get(dg).data.vertices)
def lamp(pos, size, power, col):
    o = bpy.data.objects.new("Lamp", bpy.data.lights.new("Lamp", "AREA")); o.data.size, o.data.energy, o.data.color = size, power, col
    bpy.context.scene.collection.objects.link(o); o.location = pos; o.rotation_euler = (Vector((0, 0, TOP * 0.7)) - o.location).to_track_quat("-Z", "Y").to_euler()
lamp((2.6, -1.8, TOP + 0.6), 1.2, 130, (1, 0.95, 0.88)); lamp((2.2, 2.4, TOP), 2, 45, (0.82, 0.9, 1)); lamp((-2, 0.8, TOP + 0.6), 1, 110, (1, 0.93, 0.82))
s = bpy.context.scene; s.world = w = bpy.data.worlds.new("World"); w.use_nodes = True; w.node_tree.nodes["Background"].inputs[0].default_value = (0.10, 0.11, 0.13, 1)
cam = s.camera = bpy.data.objects.new("Camera", bpy.data.cameras.new("Camera")); s.collection.objects.link(cam); cam.data.lens = 85
os.makedirs(OUT, exist_ok=True)
s.render.engine = "BLENDER_EEVEE"; s.eevee.taa_render_samples = 32; s.render.resolution_x, s.render.resolution_y = 480, 720
for name, aim, far in (("face", TOP - 0.16, 1.5), ("body", TOP / 2, 5.0)):
    cam.location = (far, -far * 0.22, aim + 0.03); cam.rotation_euler = (Vector((0, 0, aim)) - cam.location).to_track_quat("-Z", "Y").to_euler()
    s.render.filepath = os.path.join(OUT, "human-%d-%s.png" % (SEED, name)); bpy.ops.render.render(write_still=True)

# ---------------- 4. the model for a game: simple materials, textures of 1024, no helper geometry, rest pose
HumanService.set_character_skin(skin, human, skin_type="GAMEENGINE")
def solid(o, cut):
    """MPFB plugs the alpha of every picture: exported like that, the whole character is "translucent", and a game draws the back of
    the head over the face. Skin and clothes: no alpha at all. Hair, eyebrows, eyelashes: cut out, a point is there or it is not."""
    for m in o.data.materials:
        for n in [n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED"]:
            a = n.inputs["Alpha"]
            if a.is_linked:
                source = a.links[0].from_socket
                m.node_tree.links.remove(a.links[0])
                if cut:
                    step = m.node_tree.nodes.new("ShaderNodeMath"); step.operation = "GREATER_THAN"; step.inputs[1].default_value = 0.35
                    m.node_tree.links.new(source, step.inputs[0]); m.node_tree.links.new(step.outputs[0], a)
            if not a.is_linked: a.default_value = 1
solid(human, False)
for (kind, name), o in zip(WEAR, parts): solid(o, kind in ("Hair", "Eyebrows", "Eyelashes", "Eyes"))
for im in bpy.data.images:
    if max(im.size) > 1024: im.scale(*(max(1, round(v * 1024 / max(im.size))) for v in im.size))
pose(rig, {})
TargetService.bake_targets(human)
ExportService.bake_modifiers_remove_helpers(human, bake_masks=True, bake_subdiv=False, remove_helpers=True)
idle = rig.animation_data_create().action = bpy.data.actions.new("idle")
for k in range(0, 73, 6): pose(rig, stand(math.sin(2 * math.pi * k / 72)), frame=k)
export_animated(os.path.join(OUT, "human-%d.glb" % SEED), rig, ["idle"], fps=24)
tri = sum(len(p.vertices) - 2 for o in (human, *parts) for p in o.data.polygons)
open(os.path.join(OUT, "human-%d-credits.txt" % SEED), "w", encoding="utf-8").write("\n".join(sorted(CREDITS)) + "\n")
print("[OK] %.2f m, %d triangles, %d bones, %.1f MB" % (TOP, tri, len(rig.data.bones), os.path.getsize(os.path.join(OUT, "human-%d.glb" % SEED)) / 1e6), flush=True)
