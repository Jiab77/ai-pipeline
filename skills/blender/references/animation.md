# Characters and animations

## Which road?

| Need | Road |
|---|---|
| A realistic human | [MPFB](humans.md) in Blender, [MetaHuman](metahumans.md) in Unreal |
| A human who walks, runs, dances | Mixamo |
| A gesture that nobody has | A script, on a Mixamo character |
| A small stylized character (robot, toy, creature made of simple shapes) | All by script: rigid parts below, one soft skin, walk and voice in [living character](living-character.md) |

## Mixamo first
Free with an Adobe account. Better and faster than anything written by hand.
1. A character: download it as **FBX, T-pose, with skin**.
2. Its animations: **FBX, Without Skin, 30 frames/s**. For walking and running, tick **In Place**.
3. Download the animations **with this character selected**. Old characters (Remy, for example) have another skeleton than the `Ch..` family: with the animations of the others, huge head and squashed body.

Traps:
- 4K textures: reduce them to 1024 or 2048 before the import, otherwise the memory fills up.
- The Mixamo skeleton has **no root bone on the ground**, its first bone is the pelvis. When its animations are transferred in Unreal, the "Root Motion" operation presses the pelvis to the floor (clothes stretched down to the feet): turn it off.
- In the Unreal editor, a character in T-pose is not a bug: it moves in the game.
- The bones are named `LeftHand` at Mixamo, `hand_l` on the Unreal mannequin.

## A small character, all by script
Tried on a character of 1.10 m: 18,700 triangles, 8 bones, 2 animations, built in about 3 seconds.

1. **Build each part with the toolbox and give it to one bone** (head, body, arm...). Merge the parts of a bone, then give all their points to it:
   ```python
   part = merge("P_head", head_objects)
   part.vertex_groups.new(name="head").add(range(len(part.data.vertices)), 1.0, "REPLACE")
   ```
   One part = one bone at 100 %: nothing gets distorted, as long as the joints overlap like balls in sockets.
2. **Join the parts, then create the armature** at (0, 0, 0) with bones of the same names, and add the "Armature" modifier.
3. **Turn the bones in the axes of the world**, not in their own (they depend on the direction of the bone):
   ```python
   def turn(arm, bone, frame, x=0, y=0, z=0):
       pb = arm.pose.bones[bone]
       pb.rotation_mode = "QUATERNION"
       r = arm.data.bones[bone].matrix_local.to_3x3()
       w = Euler([math.radians(a) for a in (x, y, z)]).to_matrix()      # from mathutils import Euler
       pb.rotation_quaternion = (r.inverted() @ w @ r).to_quaternion()
       pb.keyframe_insert("rotation_quaternion", frame=frame)
   ```
4. **Small things bring it to life:** breathing (the body grows by 2 % and comes back), blinking (the eyes flattened for 3 frames), hair or leaves that move a little after the head.

## Write a gesture by script
For what Mixamo does not have (placing a module, tapping on a screen). Expect an hour per gesture, for a fair result and no more. Say it before.

1. **Start from a real pose** (a frame of "Breathing Idle"), never from the T-pose.
2. **Write the path of the hand or of the object**, then let inverse kinematics find the elbow. Feet planted.
3. The chest and the eyes start **a little before** the hand.
4. **One bone for the object.** Add an `Object` bone (child of the pelvis) that follows the written path; the hands land on it and can change their grip. In the game, the object is attached to this bone, not to a hand.
5. Let the handle **turn in the hand**: a rigid grip bends the wrist by 60 to 100°. Aim for less than 35°.
6. First and last frame = the rest pose. For a loop, last frame equal to the first.
7. Seen through the eyes: body without a head, and three added bones (eye, point looked at, top of the head) that the camera follows.

## Check
- A **sheet of frames** (one every 5 to 10 frames, from the front and from the side): it is the only way to see an elbow bent backwards.
- By computing: distance from the skin of the finger to the screen, limbs going through the body.
- Read the exported `.glb` again and compare durations and names. Set `scene.render.fps` before the import.
- Then in the game, from the real camera.

## Export
```python
export_animated("output/worker.glb", armature, ["idle", "take", "place"], fps=30)
```
Each animation goes on its own muted track (NLA). Traps avoided: actions that get mixed up and, since Blender 4.4, the slot (`action_slot`) that must be given.

Before: a single mesh for the character, armature at (0, 0, 0), scale 1, 4 bones at most per point.
