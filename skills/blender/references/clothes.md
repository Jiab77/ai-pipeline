# Clothes and shoes on a character

For garments made in Blender and worn by a character that moves: a small creature, a Mixamo character, a MetaHuman. A garment that looks perfect on a character **standing still** says nothing about the same one running.

## The bare foot under the shoe

A real case: standing, everything is fine. The character walks, lifts a foot, and the whole bottom of the foot shows, like the paw of a cat. The shoe was designed as it is seen from above.

**Find out in 30 seconds, in Unreal:** tick *Two Sided* on the material of the shoe.
- **The sole appears:** it was turned the wrong way. Turn its faces over in Blender, export again, and untick the box.
- **Nothing changes:** there is no sole, or it sits inside the foot, too high. Look at the shoe alone from below: missing, close it; too high, move it under the skin. Then raise the character by the thickness added.

**In this order:** first a closed shoe, then the weights, and the hidden skin last. Hiding the foot of a shoe without a sole only shows an empty shoe.

| What you see | Cause | Remedy |
|---|---|---|
| The **whole** underside of the foot | The shoe has **no sole**: a shell laid on top of the foot | Close it underneath, 5 to 10 mm below the skin |
| The same, but the sole exists in Blender | The faces of the sole are **turned the wrong way**: Blender shows both sides, a game engine only one | `mesh.flip_normals()` on these faces, or recompute them outward |
| Toes or heel come through, only while moving | The shoe does not bend like the foot: attached to the wrong bone, or weights painted apart | `dress()`: the garment takes the weights of the skin under it |
| The skin comes through here and there, even standing | Too tight | 3 to 5 mm between the skin and the garment, more where it bends |
| The shoe goes into the ground | The sole was added under feet that already touch the ground | Raise the character by the thickness of the sole |

## Method

1. **Body at rest**, garment in place around it, **closed everywhere except the openings** (ankle, neck, wrists, waist).
2. `dress(garment, body, armature)`: copies the weights of the closest skin and attaches the garment to the same skeleton.
3. `check_clothes(armature, body, garment, bones, move, n)` with **the walk and the run**, not the rest pose. `bones` = the ones that the garment covers entirely: foot and toes for a shoe. It looks from 26 sides, from below too, sees like a game engine, and says which cause it is:
   ```
   DEFECT  SM_Shoe: 53 % of the skin under it shows, mostly from below: a face turned the wrong way: invisible in a game
   ```
4. **Look from below:** `preview.py -- shoe.glb shoe.png --check --below`. The usual four pictures never show a sole. On a garment alone, `check.py` always counts some reversed faces, because it sees the inside through the opening: the picture tells which is which.
5. In the game: run, and put the camera on the ground.

Tried on the mushroom of `example_character.py`: one good shoe, and four bad ones, all found with the right cause.

## Then, and only then, hide the skin

A foot that nobody can see does not need to exist: the skin under a closed garment can be removed, so it can never come through, and the game draws less. **Not before the garment is closed:** a missing sole would then show an empty shoe.

- **Your own character:** delete the faces of the skin under the garment, but keep a band of 2 to 3 cm inside each opening.
- **MetaHuman:** the body is not yours to cut, Epic has a mask for that, the **Body Hidden Face Map**. Export the UV layout of the body, paint in **white what stays** and in **black what disappears**. It is given to the *Wardrobe Item*: details, *Editor Pipeline > Outfit > Body Hidden Face Map Texture*. The faces are removed when the character is assembled. It works on the body, not on the head. Drag the *Wardrobe Item* into the outfits, not the *Outfit Asset*, which would overwrite the first one.
- Some users report a mask that works in the editor and no longer after the assembly: check on the assembled character.

For loose clothes in Unreal, the transfer of weights has an *Inpaint Weights* method, made for what does not stick to the skin.

*The MetaHuman part comes from Epic's pages ([outfit test and setup](https://dev.epicgames.com/documentation/unreal-engine/testing-and-setup-in-metahuman-creator), [weight transfer](https://dev.epicgames.com/documentation/unreal-engine/create-an-action-utility-for-transferring-skin-weights-in-unreal-engine)) and [a report on the forum](https://forums.unrealengine.com/t/fully-hidden-metahuman-body-becomes-visible-after-assembly/2833124), read through a search engine on 2026-12-30. Not tried by us: open them before you start.*
