---
description: Developer agent - implement one issue on its own branch and open a pull request
argument-hint: <issue number>  (or "ready" for every issue labelled agent:ready)
---

Work on: $ARGUMENTS

1. If the argument is a number, take that issue. If it is `ready` or empty, list the open issues with
   the label `agent:ready` (`gh issue list --label agent:ready`). If there are none, say so and stop.
2. Skip any issue labelled `needs-human` or `agent:blocked` and tell me why.
3. For each issue, start one `developer` agent (`.claude/agents/developer.md`) in its own git worktree,
   so that several issues do not touch the same folder. Run them at the same time only when the
   issues touch different files; otherwise one after another.
4. Each developer agent follows `CLAUDE.md`, opens exactly one pull request with `Fixes #<number>`,
   and never merges.
5. When they are done, give me a table: issue, pull request link, what was tested, what could not be
   tested. Do not trust an agent's word: check that each pull request really exists (`gh pr view`).

Then offer to run `/review` on the new pull requests.
