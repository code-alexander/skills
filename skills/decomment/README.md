# decomment development

User instructions are in `SKILL.md`.

## Tests

These tests check the scorer without calling an agent or the network.

```sh
bash tests/test.sh
shellcheck evals/*.sh tests/test.sh
```

## Evals

Pass an agent command to `evals/run.sh`:

```sh
bash evals/run.sh --agent 'claude -p --permission-mode acceptEdits'
bash evals/run.sh --agent 'codex exec --full-auto'
```

Each test file runs in a temporary folder. The scorer checks that:

- Code outside comments did not change.
- Text marked `REMOVE` is gone.
- Text marked `KEEP` remains.

There is one test file for each language: Python, TypeScript, and Rust. Use
`--fixture <name>` to run one, or `--keep` to keep the temporary folder.

Checks ignore case. Keep `KEEP` text short and make sure it does not also
appear in the code. Do not use `|` in marker text.

The scorer handles Python `#` comments, `//` comments, and single-line
`/* */` comments. Test files must not use multiline block comments or contain
comment markers inside strings.
