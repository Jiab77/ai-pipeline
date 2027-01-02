# Realistic humans with MetaHuman

This skill is bad at faces, and MetaHuman is made for them: characters made in Unreal Engine, objects and settings made in Blender, everything assembled in Unreal.

**Source:** the official pages of Epic Games, read on 2026-12-30 (links at the end). Nothing on this page was tried by the authors of the skill: check it against your version.

**Limits:** realistic humans are where the rule at the top of [`SKILL.md`](../SKILL.md) matters most. Fictional people only, never the face of a real person without their agreement, and nothing nude or sexual with a child or a real person, ever.

## License, in short

- MetaHuman is part of the Unreal Engine license: **free under 1 million USD of revenue**.
- The characters and their animations can be used **in any engine or creative software**, without royalties outside of Unreal Engine.
- Above 1 million USD of yearly revenue, rendering them outside of Unreal requires a paid Unreal seat.
- The characters can be sold as assets.
- **AI:** they can be used in a workflow that includes AI. They **cannot** be used to build a database, nor to train or test an AI. This includes rendered pictures, when they are made to reproduce what MetaHuman does.

Read the license itself before selling anything: this summary does not replace it.

**Clothes:** few exist, so they are often made in Blender. Read [clothes and shoes](clothes.md) first.

## What is needed

- Unreal Engine 5.8 or later for the scripts, with the **MetaHuman Character** plugin and Python scripting enabled in the editor.
- An Epic account signed in to the editor, and an internet connection: the high-resolution textures and the automatic rig are computed by the **MetaHuman Cloud** services. Tell the human before starting.

## Create a character by script

Ready-made examples ship with the plugin, in `Engine/Plugins/MetaHuman/MetaHumanCharacter/Content/Python/examples/`. **Start from them**, the names of the functions change between versions (several were renamed in 5.8).

| Step | Example to read | Main function |
|---|---|---|
| Create the asset | `example_create_asset.py` | |
| Face | `example_sculpt_face.py` | `translate_face_landmarks`, then `commit_face_state` |
| Body | `example_sculpt_body.py` | `set_body_constraints`, then `commit_body_state` |
| Hair, clothes | `example_add_grooms.py`, `example_add_clothing.py` | `try_add_item_from_wardrobe_item` |
| Rig (cloud) | `example_auto_rig.py` | `request_auto_rigging` |
| Textures (cloud) | `example_download_textures.py` | `request_texture_sources` |
| Assemble | `example_assembly.py` | `build_meta_human` |
| Export | `example_export_tools.py` | `export_dcc`, `export_dna`, `export_geometry`, `export_materials` |

The common frame, for a character that is not open in the editor:

```python
import unreal

character = unreal.load_asset("/Game/Characters/Guard/Guard.Guard")
subsystem = unreal.get_editor_subsystem(unreal.MetaHumanCharacterEditorSubsystem)
if not subsystem.try_add_object_to_edit(character):
    raise RuntimeError("Cannot edit this character: is it already open?")
try:
    pass        # the changes, each one followed by its commit function
finally:
    subsystem.remove_object_to_edit(character)
```

- **A change is only a preview until its commit function is called.** `commit_face_state` and `commit_body_state` take the character alone. `commit_eyes_settings`, `commit_makeup_settings`, `commit_skin_settings` and `commit_head_model_settings` also take the settings.
- Eyes and makeup can also be written directly on the asset, without the subsystem. It is the right way for a script that opens no window.
- For both cloud requests, set `blocking = True` and `report_progress = False`: the call returns once the work is done or has failed.

## Assemble for the game

`build_meta_human(character, params)`, with `params.pipeline_type`:

- **UE Optimized:** characters of a game, in real time. `pipeline_quality`: low, medium or high.
- **UE Cine:** films and pictures, always at the highest quality. Too heavy for a game.
- **UEFN Export:** for Fortnite.

## Export to other software

- The character needs its rig **and** its high-resolution textures first.
- `export_dcc` gives a folder or a `.zip` with `.dna`, `.png` and `.json` files. Epic provides ready-made tools for **Maya** and **Houdini**.
- Blender is named by Epic as a possible target, but without an official tool: an add-on made by someone else is needed. Read it before installing it.
- No `.glb` export is described on these pages. For a world in a browser, take [MPFB](humans.md): less beautiful, but it ends with a `.glb`.

## Next to objects made in Blender

- A MetaHuman is life-size: use it instead of the 1.80 m figure to judge a door or a seat.
- Axes and collisions: see [`unreal.md`](unreal.md).

## Sources

- License and questions: <https://www.metahuman.com/license>
- Python scripting: <https://dev.epicgames.com/documentation/metahuman/metahuman-creator-python-scripting-in-unreal-engine>
- Export: <https://dev.epicgames.com/documentation/metahuman/metahuman-creator-export-tool-in-unreal-engine>
