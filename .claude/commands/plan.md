---
description: Planner ("CTO") - turn a goal into GitHub issues with acceptance criteria
argument-hint: <goal in one or two sentences>
---

Act as the planner of this repository for this goal:

$ARGUMENTS

Use the `planner` agent (`.claude/agents/planner.md`) and follow `CLAUDE.md`.
If no goal was given, ask for one and stop.

Before creating anything, show me the list of issues you intend to create (title, labels, one line
why). Create them with `gh issue create` only after I say yes. Then list the new issue links in the
order you would do them.
