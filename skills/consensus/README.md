# consensus development

User instructions are in `SKILL.md`.

## Tests

The tests need `jq` and do not call Claude or Codex.

```sh
bash tests/test.sh
shellcheck scripts/consensus.sh tests/test.sh
```

## Evals

`evals/evals.json` contains prompts for manual runs. They require logged-in
`claude` and `codex` CLIs.
