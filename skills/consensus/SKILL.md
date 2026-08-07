---
name: consensus
description: Run a structured discussion between the Claude and Codex CLIs until they agree on a design, plan, decision, or code review. Use when the user asks for another model's opinion, says "debate this," wants Claude and Codex to agree, or requests a consensus review.
---

# Consensus

Use a Bash script to relay positions between persistent Claude and Codex CLI
sessions. The script validates structured verdicts and writes an Architecture
Decision Record (ADR) plus a deliberation log.

## Prerequisites

- Authenticated `claude` CLI
- Authenticated `codex` CLI
- `jq`

The script checks all three before starting.

## Run a discussion

1. Write a neutral Markdown brief containing:

   - The question to settle
   - Relevant repository paths and prior decisions
   - Constraints and assumptions
   - Options already considered, if any
   - Success criteria
   - Non-goals

   For a code review, identify the branch, commit range, or diff. Both sessions
   can read the working directory and inspect Git history, so do not paste a
   large diff into the brief.

2. Run the script from the project root. Discussions often take 10 to 60
   minutes, so run it in the background.

   ```sh
   bash <skill-directory>/scripts/consensus.sh [options] brief.md
   ```

   | Option | Default | Meaning |
   |---|---|---|
   | `--first claude\|codex` | `claude` | Opens the discussion |
   | `--max-turns N` | `10` | Total turn limit, minimum 2 |
   | `--out DIR` | `docs/decisions` | Parent output directory |
   | `--name SLUG` | Brief filename | Run name |
   | `--claude-model M` | CLI default | Claude model |
   | `--codex-model M` | Codex config | Codex model |
   | `--judge` | Off | Ask a fresh Claude session to decide an unresolved run |
   | `--judge-model M` | CLI default | Claude judge model |

   Leave model flags unset unless the user requests specific models.

3. Read `DECISION.md` and `log.md` after the script exits.

   - Exit 0: report the decision, concessions, assumptions, and consequences.
   - Exit 2: show the final positions and disagreement points, then ask the user
     to decide. Do not decide unless they enabled `--judge`.
   - Exit 3: inspect `cli-logs/` and report the CLI or protocol failure.

## Output

```text
docs/decisions/NNNN-<slug>/
  DECISION.md
  log.md
  brief.md
  protocol.md
  turns/
  sessions.json
  cli-logs/
```

`agree` accepts the other side's latest position without changes. `object`
must list the remaining objections. `impasse` is allowed from a side's third
turn and must list the unresolved points.

## Development

Run the deterministic test suite without calling either service:

```sh
bash tests/test.sh
```

The tests require `jq`. Run `shellcheck scripts/consensus.sh tests/test.sh` when
ShellCheck is available. Optional live evaluation prompts are in
`evals/evals.json`; live runs use authenticated services and are not
deterministic.
