# Scratchbook

One repository for many small ideas. Each idea lives in its own folder. Each idea can use a different language, a different toolchain and different environment variables.

Nothing is shared between ideas on purpose. An idea must be easy to copy out, archive or throw away without touching the others.

## Layout

| Path | What it is |
| --- | --- |
| `ideas/<slug>/` | One idea. Self-contained: its own code, dependencies, `.env.example` and docs. |
| `ideas/_template/` | An empty idea. Copy it to start a new one. Not a real idea. |
| `AGENTS.md` | Rules for coding agents. Read this first. |
| `CLAUDE.md` | Points Claude-based tools to `AGENTS.md`. |
| `docs/adding-an-idea.md` | Step-by-step checklist to add an idea. |

## Ideas

| Idea | Status | Language / stack | Short description |
| --- | --- | --- | --- |
| [s3-explorer](ideas/s3-explorer) | active | Flutter 3.50 / Dart 3.14 + SQLite | Read-only S3-compatible browser with whole-bucket filters |

Keep this table up to date when you add, pause or finish an idea.

## Add an idea

```sh
cp -r ideas/_template ideas/my-idea
```

Then follow [docs/adding-an-idea.md](docs/adding-an-idea.md).

## Rules in short

- Work inside one idea folder at a time.
- Do not share code or dependencies between ideas.
- Keep `.env` out of git. Commit `.env.example` only.
- Record the run, test and lint commands in the idea README.
