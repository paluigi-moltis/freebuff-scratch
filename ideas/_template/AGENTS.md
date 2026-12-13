# Agent instructions — `<slug>` idea

The repository rules in `/AGENTS.md` apply here. This file adds rules for this idea only.

## Context

- **Idea:** `<one line>`
- **Stack:** `<language, runtime version, package manager>`
- **Entry point:** `<path to the file or command that starts it>`
- **Status:** `exploring` | `active` | `paused` | `done` | `archived`

## Commands

Use these exact commands. Do not guess a different one.

```sh
# install
<install command>

# run
<run command>

# test
<test command>

# check (lint, format, typecheck)
<check command>
```

## Environment

- Variables are listed in `.env.example` and described in `README.md`.
- `.env` is local and ignored by git. Never commit it, never print its values.
- Add a new variable to `.env.example` and the README table in the same change.

## Constraints

- `<e.g. no network access at runtime>`
- `<e.g. Python 3.12 only, no new dependencies without asking>`
- `<e.g. keep the public CLI flags stable>`

## Definition of done

- `<the check that must pass>`
- `README.md` commands, variables and behaviour are up to date.
- This file is still true. Update it when the stack or constraints change.

## Do not

- Change files outside this folder, except the index row in the root `README.md`.
- Add a root-level manifest, shared package or workspace config.
- Take a dependency from another idea folder.
