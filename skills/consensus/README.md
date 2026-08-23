# consensus development

User instructions are in `SKILL.md`.

## Tests

The tests need `jq` and use mock Claude and Codex CLIs.

```sh
bash tests/test.sh
shellcheck scripts/consensus.sh tests/test.sh
```

## Evals

`evals/evals.json` contains prompts for manual runs. They require logged-in
`claude` and `codex` CLIs.
