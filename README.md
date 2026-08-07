# skills

Agent skills by [@code-alexander](https://github.com/code-alexander) for
Claude Code, Codex, Cursor, and other tools that support the
[agent skills](https://skills.sh) format.

## Install

```sh
npx skills add code-alexander/skills
```

The installer finds compatible agents and lets you choose which skills to
install. You can also copy a folder from `skills/` into an agent's skills
directory, such as `.claude/skills/`, `~/.claude/skills/`, or `.agents/skills/`.

## Skills

| Skill | What it does |
|---|---|
| [`consensus`](skills/consensus/SKILL.md) | Relays a structured discussion between the Claude and Codex CLIs, then writes an Architecture Decision Record and a deliberation log. |

### consensus

Requires authenticated `claude` and `codex` CLIs plus `jq`. The Bash script
validates each reply and stops on agreement, impasse, or the turn limit. An
optional Claude judge can decide unresolved runs.

## License

[MIT](LICENSE)
