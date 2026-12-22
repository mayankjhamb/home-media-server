---
description: Reviewer and QA agents - check a pull request's diff, test results and acceptance criteria
argument-hint: <pull request number>  (or "open" for every open pull request)
---

Check: $ARGUMENTS

1. If the argument is a number, take that pull request. If it is `open` or empty, take every open pull
   request that is not from Dependabot (`gh pr list`).
2. For each pull request start two agents that have not seen how the change was written:
   - the `reviewer` agent (`.claude/agents/reviewer.md`): reads the diff and the code around it;
   - the `qa` agent (`.claude/agents/qa.md`): reads the "Windows end-to-end" run of the pull request
     (`gh pr checks`, `gh run view`) and checks the issue's acceptance criteria.
   If the test run has not finished, wait for it (`gh pr checks <number> --watch`) before QA judges.
3. Each agent posts its findings on the pull request: inline comments for problems on a line, and one
   comment starting with `REVIEW: ...` or `QA: ...`.
4. Give me one short verdict per pull request: ready to merge, changes needed (and what), or needs my
   own test on the PC.

If changes are needed, offer to send the pull request back to a `developer` agent on the same branch.
Never approve or merge. I merge.
