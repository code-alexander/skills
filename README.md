# skills

Agent skills by [@code-alexander](https://github.com/code-alexander) for
Claude Code, Codex, Cursor, and other tools that support
[Agent Skills](https://skills.sh).

## Install

```sh
npx skills add code-alexander/skills
```

You can also copy a folder from `skills/` into `.claude/skills/`,
`~/.claude/skills/`, or `.agents/skills/`.

## Skills

| Skill | What it does |
|---|---|
| [`consensus`](skills/consensus/SKILL.md) | Runs a discussion between Claude and Codex, then writes the decision and log. |
| [`decomment`](skills/decomment/SKILL.md) | Removes unnecessary comments without changing the code. |

### consensus

Requires logged-in `claude` and `codex` CLIs, plus `jq`.

### decomment

Uses `git` to find changed and untracked files when you do not name a file or
range.

## License

[MIT](LICENSE)
