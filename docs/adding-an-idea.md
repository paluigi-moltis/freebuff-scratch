# Adding an idea

An idea is one folder under `ideas/`. It owns its code, its dependencies and its environment.

## Checklist

1. **Pick a slug.** `kebab-case`, short, no spaces: `ideas/weather-cli`, `ideas/tiny-game`.
2. **Copy the template.**

   ```sh
   cp -r ideas/_template ideas/<slug>
   ```

3. **Fill `ideas/<slug>/README.md`.** Replace every `<placeholder>`. Write the one-liner, the scope and the planned stack before you write code.
4. **Fill `ideas/<slug>/AGENTS.md`.** Say what the stack is, the exact commands, and the constraints an agent could get wrong.
5. **Write the environment.** List every variable the idea needs in `.env.example`, with a comment per variable. Copy it to `.env` for local runs (`.env` is ignored by git).
6. **Add the toolchain.** Add the idea's own manifest and lockfile inside the folder. Never at the root.
7. **Record the commands** in the `## Commands` section of the idea README: install, run, test, lint.
8. **Add ignore rules** to `ideas/<slug>/.gitignore` if the language needs more than the root file covers.
9. **Add the row** to the index table in the root `README.md`:

   ```md
   | [`weather-cli`](ideas/weather-cli) | exploring | Python 3.12 + uv | Hourly forecast in the terminal |
   ```

10. **Check it.** Run the idea's install and its first check. Look at `git status` and confirm that only the new folder and the root `README.md` changed.

## Status values

Use one of these in the idea README and in the index:

| Status | Meaning |
| --- | --- |
| `exploring` | Notes and experiments only. Code may not build. |
| `active` | Work in progress. The idea should build and its tests should pass. |
| `paused` | Left alone for now. Keep it buildable if possible. |
| `done` | Finished. Keep the README commands working. |
| `archived` | Kept for reference. No more work. |

## Removing an idea

Delete the folder and its row in the index. If the idea used a service, say in the commit message which service and which variable names must be cleaned up.
