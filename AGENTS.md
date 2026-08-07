# Agent notes

This repo is a collection of agent skills. Each skill is a self-contained
folder under `skills/<name>/` with a `SKILL.md` (frontmatter: `name`,
`description`) and any scripts it needs under `scripts/`. Skills must not
depend on files outside their own folder — they are installed individually.

Scripts are bash, targeting bash 3.2 (macOS default) — no bash-4 features,
no GNU-only flags. Declared prerequisites go in the skill's `SKILL.md`
Prerequisites section *and* as fail-fast `command -v` checks at the top of the
script.
