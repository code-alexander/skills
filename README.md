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
| [`consensus`](skills/consensus/SKILL.md) | Run a structured discussion between the Claude and Codex CLIs until they agree on a design, plan, decision, or code review. Use when the user asks for another model's opinion, says "debate this," wants Claude and Codex to agree, or requests a consensus review. |
| [`decomment`](skills/decomment/SKILL.md) | Use when asked to decomment, strip comments, or clean up comments in a diff, file, or commit range. |
| [`hindsight`](skills/hindsight/SKILL.md) | Reassess an implementation in light of what was learned during the work. Use when assumptions prove wrong or when asked whether we would still choose the current approach. |

### consensus

Requires logged-in `claude` and `codex` CLIs, plus `jq`.

### decomment

Uses `git` to find changed and untracked files when you do not name a file or
range.

## License

[MIT](LICENSE)
