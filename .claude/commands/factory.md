---
description: Factory status and next step - backlog, work in progress, pull requests and test results
---

Show me the state of the factory and what to do next. Read only; change nothing.

1. `gh issue list --state open --limit 100` : group by `agent:ready`, `agent:in-progress`,
   `agent:blocked`, `needs-human`, and the rest (backlog), ordered by `priority:`.
2. `gh pr list` : for each open pull request, its checks (`gh pr checks`), and whether it already has a
   `REVIEW:` and a `QA:` comment.
3. The last "Windows end-to-end" run on `main` (`gh run list --branch main --limit 1`).

Answer with a short table for each group, then one recommendation: the single next step, as the
command I should type (`/plan ...`, `/work <n>`, `/review <n>`), or the pull request I should merge.
