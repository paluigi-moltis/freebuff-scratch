# Agent instructions — scratchbook repository

This repository is a scratchbook. It holds several unrelated ideas side by side.

**Read this file first.** Then read the `AGENTS.md` and `README.md` of the idea folder you will work in. The idea file adds rules; it never cancels the rules here.

## Golden rules

1. **One idea per folder.** Ideas live in `ideas/<slug>/`. Never put idea code at the repository root.
2. **Self-contained ideas.** Each idea has its own dependencies, lockfile, build config, tests and `.env.example`. Do not create a root `package.json`, `pyproject.toml`, `go.work`, `Cargo.toml` or similar. Do not link ideas together.
3. **Stay in your folder.** Change only files inside the idea folder you were asked about. Root files (`README.md`, `AGENTS.md`, `docs/`) change only when the task is about the structure or the index.
4. **Respect the local stack.** Use the language and tools the idea already uses. Read its README before you add a library. If the stack is unclear, ask.
5. **Secrets stay out.** Never commit a real `.env`, token or key. Never print a secret value in chat. Add new variable names to `.env.example` with a comment, and document them in the idea README.
6. **Do not reformat other ideas.** No drive-by cleanup, no mass rename, no dependency upgrade that the task did not ask for.

## Layout

```
/
├── README.md              # index of ideas
├── AGENTS.md              # this file
├── CLAUDE.md              # import of AGENTS.md
├── .gitignore             # shared ignore rules (secrets, build output, OS files)
├── .editorconfig
├── docs/
│   └── adding-an-idea.md  # checklist for a new idea
└── ideas/
    ├── _template/         # copy this to start an idea
    └── <slug>/            # one idea
```

`ideas/_template/` is not an idea. Do not change code in it unless the task is about the template.

## Start of every task

1. Read `ideas/<slug>/README.md` and `ideas/<slug>/AGENTS.md`.
2. Read the `## Commands` section of the idea README. Use those commands. If a section is missing, find the manifest file (for example `package.json`, `pyproject.toml`, `Cargo.toml`, `go.mod`, `Makefile`) and derive the command, then write it into the README.
3. Run `git status` before you edit, so you can separate your changes from existing work.
4. Install dependencies only from the existing lockfile. Do not upgrade them.

## Adding a new idea

Follow `docs/adding-an-idea.md`. In short: copy `ideas/_template` to `ideas/<slug>`, fill the README, then add the row to the index table in the root `README.md`.

Folder names: `kebab-case`, short, no spaces, no dates, no version numbers.

## Commands and verification

- Each idea declares its `install`, `run`, `test` and `lint` commands in its own README, under `## Commands`.
- Run the smallest check that covers your change: a typecheck, a build, or the test file for the logic you changed.
- Report exactly what you ran and what you saw. If you could not run it, say so.
- Never weaken a test or hide an error to make a check pass.

## Environment variables

- Each idea has its own `.env.example`. Copy it to `.env` for local use.
- `.env` and `.env.*` are ignored by git, except `.env.example`.
- Read configuration through environment variables or the idea's own config file. Do not hard-code machine paths or user names.
- If an idea needs a service (database, storage, API key), write the needed variable names in `.env.example` and the setup steps in the idea README.

## Git

- Commit only when the user asks.
- One commit per idea per change. Do not mix two ideas in one commit.
- Message style: `<slug>: <short imperative summary>` — for example `weather-cli: add hourly forecast`.
- Do not rewrite or force-push history. Merge when a push is rejected.

## Definition of done

- The requested change works, and its check (build, typecheck or focused test) passes.
- The idea README reflects new commands, variables and behaviour.
- The idea `AGENTS.md` is still true. Update it if the stack or the constraints changed.
- The root `README.md` index still matches the folder list.

## Ask before you

- add a shared dependency, workspace tool or CI pipeline at the repository root;
- delete or move an idea folder, or rename it;
- change the template in a way that affects every future idea;
- commit, push or deploy.
