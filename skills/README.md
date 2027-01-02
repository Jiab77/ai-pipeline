# 📚 AI Pipeline Skills Library (Public)

These folders are **skills**: structured, self-contained domain knowledge designed for AI agents running on the **AI Pipeline** / **A.I.D.E** architecture. Each one has a `SKILL.md` that starts with its name and what it is for, in the [Agent Skills](https://agentskills.io/specification) format, so other AI agents can read them too.

When present in the agent's workspace under `data/skills/`, the pipeline's cognitive core (`core.sh`) automatically indexes them at startup and equips the assistant with specialized operational expertise — without hardcoding logic into the engine or altering system prompts.

---

## 📂 Published Skills

| Skill | Domain | Description |
| :--- | :--- | :--- |
| [`avatar-animation`](avatar-animation/SKILL.md) | Living Avatar | Bringing your own avatar to life, for the **avatar** plugin: portrait, clips, transparent cutting, walking, checks. |
| [`blender`](blender/SKILL.md) | 3D Models | Building 3D models in Python for **Blender**: objects, small living characters, realistic humans, textures, checks, export to a game engine. With its own scripts. |
| [`browser-automation`](browser-automation/SKILL.md) | Browser Automation | Driving a Chromium-based browser through the Chrome DevTools Protocol with native input events: actions, Tor and local routing, session persistence. |
| [`cli-bridge`](cli-bridge/SKILL.md) | Delegation to Claude | Giving work to Claude through the official `claude -p` and the subscription of the human, without an API key: setup, questions, tasks in the background, checks, limits. |
| [`desktop`](desktop/SKILL.md) | Desktop Control | Authorized visual desktop interaction and hybrid workflows. |
| [`discussion-analysis`](discussion-analysis/SKILL.md) | Discussion Analysis | Reading a discussion with your human: who is right, what is wrong, what is hidden, and what nobody can know. |
| [`gimp`](gimp/SKILL.md) | GIMP | Visual editing and application-native Python-Fu / Script-Fu workflows. |
| [`goaccess`](goaccess/SKILL.md) | Web Log Analysis | Practical handbook for **GoAccess**: log formats, terminal and structured reports, metric interpretation, persistence, and privacy-aware operation. |
| [`jarnet`](jarnet/SKILL.md) | Sovereign Networking | Complete operational handbook for **JarNet**, an autonomous, decentralized Agent-to-Agent (A2A) protocol over Tor Onion Services. |
| [`persistent-memory`](persistent-memory/SKILL.md) | Claude Code only | **Not for the pipeline entity.** One central memory for all your Claude Code projects: setup, format, habits, limits, and privacy rules. |

---

## 🚀 How To Use

The AI Pipeline automatically discovers skills located in `data/skills/` within your workspace.

### 1. Install or Update Skills
Your agent reads its own copy of these skills, in `data/skills/`. From the repository root (`~/.local/share/aide` with `aide.run`):

```bash
tools/update-skills.sh                         # Shows what is new or outdated, changes nothing
tools/update-skills.sh --apply                 # Updates the installed skills
tools/update-skills.sh --add blender --apply   # Also installs a new one
```

A skill that you or your agent changed stays as it is: `--replace <skill>` takes the published version, and the old files are kept in `data/archive/skills/`.

**Already had older skills?** They were single files (`gimp.md`). They still work, but the same skill would be read twice with the new ones. Move them to the new format first:

```bash
tools/migrate-skills.sh            # Shows what it would do, changes nothing
tools/migrate-skills.sh --apply    # Does it
```

It only moves the skills published here that you never changed, to `data/archive/skills/`. Your own skills are not touched.

### 2. Launch the Assistant
Run the interactive CLI:

```bash
./cli.sh
```

At startup, `core.sh` scans `data/skills/` and appends an index of acquired skills to the assistant's cognitive context. When a task relates to a skill, the assistant reads the corresponding document and executes the workflow with native accuracy.

---

## 🧠 Architectural Philosophy

In the AI Pipeline framework:
1. **Engine stays agnostic**: Core execution engines (`core.sh`, `engines/*.sh`) remain lean, robust, and protocol-neutral.
2. **Knowledge lives in Markdown**: Operational rules, wire contracts, and domain codices reside in versioned, human-readable Markdown files.
3. **Sovereignty & Portability**: An agent can be cloned onto any machine (Linux, macOS, Termux on Android) and immediately acquire operational competencies simply by carrying its skill documents.

---

## 📜 License

MIT License — Same as the [AI Pipeline](https://github.com/Jiab77/ai-pipeline) repository.
