# AGENTS.md

If an AGENTS.md or CLAUDE.md exists higher in the tree, follow it too; on conflict, ask the creator.

## What this repo is

`zgc` is a garbage collection and memory management library written in Zig and C. Its public
contract is the C header `zgc.h` (`ZGC_API_VERSION`): an object header and vtable layout plus the
`rt_*` functions a collector exports and the callbacks a host runtime provides. Five
interchangeable collectors implement it (`rc`, `perceus`, `incremental`, `epoch`, `compact`); a
program links exactly one. The C sources are the reference implementation and `src/` is the native Zig port, built and
tested with Zig 0.17.1 through `build.zig`.

| Path | Role |
|---|---|
| `zgc.h`, `src/zgc.zig` | Public C ABI and its Zig mirror |
| `rc/`, `perceus/`, `incremental/`, `epoch/`, `common/` | C reference collectors and shared includes |
| `src/` | Zig collectors, shared modules and hosts |
| `tests/` | Native Zig suite and archived C unit tests |
| `bench/`, `suites/`, `scripts/` | Benchmarks and tooling |
| `docs/` | Documentation vault |

## Documentation

Docs and specs are kept in Obsidian format. The repository root is the vault (`.obsidian/`);
notes live in `docs/` and start from `docs/Home.md`.

- Every note starts with YAML frontmatter: `title` and `tags` (the repository name plus the note
  type: `moc`, `overview`, `architecture`, `module`, `guide`, `reference`, `spec`, `research` or
  `adr`).
- Link notes with wiki-links (`[[Note]]`, `[[Note#Heading]]`, `[[Note|text]]`) and embed with
  `![[file]]`. Use Markdown links only for URLs and for source files and folders.
- Every new note is linked from `docs/Home.md` or from a note it links to. No orphan notes and no
  broken wiki-links.
- `README.md`, `AGENTS.md`, `CONTRIBUTING.md`, the changelog and the plan files stay plain GitHub
  Markdown.
- A change that alters behavior a note describes updates that note in the same pull request.

## CI workflows

`.github/workflows/*.yml` are generated from the CUE package in `ci/cue`, which takes the shared
rules from [pyrlyn/ci](https://github.com/pyrlyn/ci). Edit the CUE, never the YAML:

```bash
bash ci/cue/gen.sh         # write the workflows
bash ci/cue/gen.sh check   # fail when they differ
bash ci/cue/gen.sh update  # take the newest pyrlyn/ci, then write them
```
