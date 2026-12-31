# Complete example: a small mushroom with a skeleton, that breathes, turns, walks without slipping, and speaks.
# blender -b --factory-startup -P example_character.py -- output              the model, and a sheet to look at
# blender -b --factory-startup -P example_character.py -- output clips        + every picture of the clips, transparent
# blender -b --factory-startup -P example_character.py -- output voice.wav    + "talk", the mouth follows this voice
import os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from blender_tools import *

ARGV = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
OUT = os.path.abspath(ARGV[0]) if ARGV else os.path.abspath("output")
VOICE = next((a for a in ARGV if a.endswith(".wav")), None)
SIDES = {"L": 1, "R": -1}
clear_scene()

# ---------------- 1. the shape: front = +X, feet on the ground
SKIN, CAP, SPOT, DARK = material("Skin", "E9D9BC", rough=0.7), material("Cap", "B8352B", rough=0.45), material("Spot", "F4EBDD", rough=0.6), material("Dark", "120D0C", rough=0.12)
parts = [limb("Body", [(0, 0, 0.060, 0.040), (0, 0, 0.100, 0.050), (0, 0, 0.150, 0.044), (0, 0, 0.215, 0.040)], SKIN)]
for s in SIDES.values():
    parts += [limb("Leg", [(0, 0.026 * s, 0.080, 0.019), (0, 0.028 * s, 0.045, 0.016), (0, 0.029 * s, 0.018, 0.015)], SKIN),
              limb("Foot", [(-0.006, 0.029 * s, 0.014, 0.014), (0.016, 0.031 * s, 0.013, 0.014), (0.036, 0.033 * s, 0.011, 0.011)], SKIN),
              limb("Arm", [(0, 0.040 * s, 0.148, 0.013), (0.003, 0.066 * s, 0.122, 0.011), (0.008, 0.078 * s, 0.092, 0.012)], SKIN)]
skin = weld("Skin", parts, SKIN, voxel=0.004)
cap = ball("Cap", 0.1, (0, 0, 0.215), CAP, scale=(0.95, 0.95, 0.62), n=40)
for v in cap.data.vertices:                      # flat underneath
    v.co.z = max(v.co.z, -0.012)
spots = [ball("Spot", r, (0.093 * math.cos(a) * math.cos(e), 0.093 * math.sin(a) * math.cos(e), 0.215 + 0.0605 * math.sin(e)), SPOT, scale=(1, 1, 0.45))
         for a, e, r in ((0.1, 0.75, 0.016), (0.9, 0.45, 0.012), (-0.8, 0.5, 0.014), (2.2, 0.7, 0.015), (-2.3, 0.6, 0.013), (3.1, 0.3, 0.012), (0, 1.5, 0.013))]
eyes = {n: ball("Eye", 0.0085, (0.0405, 0.0165 * s, 0.172), DARK) for n, s in SIDES.items()}
mouth = ball("Mouth", 0.009, (0.0445, 0, 0.147), DARK, scale=(0.35, 1.0, 0.75))

# ---------------- 2. the skeleton
BONES = {"root": (None, (0, 0, 0), (0, 0, 0.03)), "body": ("root", (0, 0, 0.075), (0, 0, 0.130)), "head": ("body", (0, 0, 0.130), (0, 0, 0.215)),
         "mouth": ("head", (0.040, 0, 0.147), (0.055, 0, 0.147))}
for n, s in SIDES.items():
    BONES |= {"leg." + n: ("root", (0, 0.027 * s, 0.075), (0, 0.029 * s, 0.018)), "foot." + n: ("leg." + n, (0, 0.029 * s, 0.018), (0.034, 0.033 * s, 0.012)),
              "arm." + n: ("body", (0, 0.040 * s, 0.148), (0.008, 0.078 * s, 0.092)), "eye." + n: ("head", (0.0405, 0.0165 * s, 0.172), (0.0405, 0.030 * s, 0.172))}
arm = skeleton("Mushroom", BONES)
bind(skin, arm, {"body": 0.046, "head": 0.042, "leg.L": 0.017, "leg.R": 0.017, "foot.L": 0.013, "foot.R": 0.013, "arm.L": 0.012, "arm.R": 0.012}, soft=0.014)
for o in [cap, *spots]: bind(o, arm, "head")
for n, o in eyes.items(): bind(o, arm, "eye." + n)
bind(mouth, arm, "mouth")

# ---------------- 3. the movements: every clip starts and ends in calm(0), so any clip can follow any other
FPS, LEG = 24, 0.075 - 0.018                     # from the hip to the ankle
STEP, REACH = 20, 0.014                          # pictures for one step of each foot, half of a step
SPEED = 4 * REACH * FPS / STEP                   # the only speed at which the feet do not slip
soft = lambda q: (lambda t: t * t * (3 - 2 * t))(min(max(q, 0), 1))
def blink(k, *at): return max([0] + [1 - min(abs(k - a) / 3, 1) for a in at])
def calm(k, n=72):
    t = math.tau * k / n; air = (1 - math.cos(t)) / 2; shut = 1 - 0.88 * blink(k, 0.62 * n)
    M = {"body": ((1.0 * math.sin(t), 0, 0), (0, 0, 0), 1 + 0.03 * air), "head": ((1.5 * math.sin(t - 0.7) + 1.5 * math.sin(0.7), 0, 0), (0, 0, 0.002 * air), 1), "mouth": ((0, 0, 0), (0, 0, 0), 0.45)}
    for n_, s in SIDES.items(): M["arm." + n_] = ((4 * air * s, 0, 0), (0, 0, 0), 1); M["eye." + n_] = ((0, 0, 0), (0, 0, 0), shut)
    return M
def walk(k, n=STEP, yaw=0):
    u = k / n; t = math.tau * u; M = calm(0); drop = 0
    for n_, s in SIDES.items():
        turn, foot, lift, d = stride(u + (0 if s > 0 else 0.5), LEG, REACH); drop += d
        M["leg." + n_] = ((0, turn, 0), (0, 0, lift), 1); M["foot." + n_] = ((0, foot, 0), (0, 0, 0), 1)
        M["arm." + n_] = ((3 * s, 26 * math.cos(t + (0 if s > 0 else math.pi)), 0), (0, 0, 0), 1)                 # each arm goes against its leg
    M["root"] = ((0, 0, yaw), (0, 0, drop), 1); M["body"] = ((3 * math.sin(t), 3, 5 * math.cos(t)), (0, 0, 0), 1)
    M["head"] = ((-3 * math.sin(t - 0.5), 2 * math.sin(2 * t - 0.8), -yaw * 0.2 - 4 * math.cos(t)), (0, 0, 0), 1)     # the cap is late, the face stays visible
    return M
def blend(A, B, q):
    rest = ((0, 0, 0), (0, 0, 0), 1); two = lambda a, b: tuple(x + (y - x) * q for x, y in zip(a, b))
    return {b: (two(A.get(b, rest)[0], B.get(b, rest)[0]), two(A.get(b, rest)[1], B.get(b, rest)[1]), A.get(b, rest)[2] + (B.get(b, rest)[2] - A.get(b, rest)[2]) * q) for b in A.keys() | B.keys()}
def turn_to(yaw, n=14):
    def go(k):
        M = blend(calm(0), walk(0, yaw=yaw), soft(k / n))
        for i, n_ in enumerate(("L", "R")):              # one foot after the other, otherwise it turns like a toy on a plate
            up = math.sin(math.pi * min(max((k - i * n / 2) / (n / 2), 0), 1)); a, b, c = M.get("leg." + n_); M["leg." + n_] = (a, (b[0], b[1], b[2] + 0.010 * up), c)
        return M
    return go
def talk(level):
    def go(k):
        a = level[min(k, len(level) - 1)]; M = calm(0); M["mouth"] = ((0, 0, 0), (0, 0, -0.002 * a), 0.45 + 0.95 * a)
        M["head"] = ((2 * math.sin(k * 0.21) * min(k, len(level) - 1 - k, 8) / 8, -4 * a, 0), (0, 0, 0.002 * a), 1); M["body"] = ((0, 0, 0), (0, 0, 0), 1 + 0.02 * a)
        for n_, s in SIDES.items(): M["arm." + n_] = ((16 * a * s, 0, 0), (0, 0, 0), 1)
        return M
    return go
check_walk(arm, ["foot.L", "foot.R"], walk, STEP, SPEED, FPS)
CLIPS = {"idle": (calm, 72), "left-turn": (turn_to(-80), 14), "left-step": (lambda k: walk(k, yaw=-80), STEP), "right-turn": (turn_to(80), 14), "right-step": (lambda k: walk(k, yaw=80), STEP)}
if VOICE:
    level = voice_levels(VOICE, FPS); CLIPS["talk"] = (talk(level), len(level))

# ---------------- 4. the light, then what was asked
def lamp(pos, size, power, col):
    o = bpy.data.objects.new("Lamp", bpy.data.lights.new("Lamp", "AREA")); o.data.shape, o.data.size, o.data.energy, o.data.color = "DISK", size, power, col
    bpy.context.scene.collection.objects.link(o); o.location = pos; o.rotation_euler = (Vector((0, 0, 0.14)) - o.location).to_track_quat("-Z", "Y").to_euler()
lamp((0.6, -0.35, 0.5), 0.2, 5, (1, 0.94, 0.85)); lamp((0.5, 0.6, 0.25), 0.5, 2.4, (0.78, 0.88, 1)); lamp((-0.45, 0.4, 0.5), 0.3, 4, (1, 0.86, 0.66))
w = bpy.data.worlds.new("World"); bpy.context.scene.world = w; w.use_nodes = True; w.node_tree.nodes["Background"].inputs[0].default_value = (0.16, 0.17, 0.19, 1)
scale = clip_view((0, 0, 0.140), 0.34)
print("[CLIPS] %.0f pixels per meter: move the window or the character by %.0f pixels per second" % (scale, SPEED * scale), flush=True)
if "clips" in ARGV:
    for name, (move, n) in CLIPS.items():
        render_frames(os.path.join(OUT, name), 0, n - 1, lambda k: pose(arm, move(k)))
else:                                            # one look at each moment that matters, on one sheet
    LOOK = [("idle", 0), ("idle", 45), ("left-turn", 7), *(("left-step", k) for k in (0, 5, 10, 15)), ("right-step", 5)] + ([("talk", max(range(len(level)), key=level.__getitem__))] if VOICE else [])
    r = bpy.context.scene.render; r.resolution_x, r.resolution_y = 186, 252; os.makedirs(OUT, exist_ok=True); use_card(); W = []
    for i, (name, k) in enumerate(LOOK):
        pose(arm, CLIPS[name][0](k)); r.filepath = os.path.join(OUT, "_look.png"); bpy.ops.render.render(write_still=True)
        im = bpy.data.images.load(r.filepath, check_existing=False); W.append(list(im.pixels)); bpy.data.images.remove(im)
    os.remove(r.filepath); a, b = 186, 252; sheet_ = bpy.data.images.new("sheet", a * len(W), b)
    px = []
    for y in range(b):
        for q in W: px += [v for x in range(a) for v in (lambda c: (*(c[j] * c[3] + (0.30, 0.34, 0.40)[j] * (1 - c[3]) for j in range(3)), 1.0))(q[(y * a + x) * 4:(y * a + x) * 4 + 4])]
    sheet_.pixels = px; sheet_.filepath_raw = os.path.join(OUT, "sheet.png"); sheet_.file_format = "PNG"; sheet_.save(); print("[OK] %s" % sheet_.filepath_raw, flush=True)

# ---------------- 5. the model for a game: one animation per clip, walking straight ahead (the game turns it)
body = merge("SM_Mushroom", [skin, cap, *spots, *eyes.values(), mouth])
GAME = {"idle": (calm, 72), "walk": (walk, STEP)} | ({"talk": CLIPS["talk"]} if VOICE else {})
for name, (move, n) in GAME.items():
    arm.animation_data_create().action = bpy.data.actions.new(name)
    for k in range(n + 1): pose(arm, move(k), frame=k)
export_animated(os.path.join(OUT, "mushroom.glb"), arm, list(GAME), fps=FPS)
