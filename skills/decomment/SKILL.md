---
name: decomment
description: Use when asked to decomment, strip comments, or clean up comments in a diff, file, or commit range.
argument-hint: "[<target>]"
---

Remove unnecessary comments. For any that should remain, trim to plain,
concise English. Cut code narration, conversation or review chatter, jargon,
slop, and anything that could drift.

Scope: the current code changes (staged, unstaged, and untracked files), or
the target if one was passed. Never alter the code itself — comments only.
