# The agent factory

Work in this repository can be done by Claude agents, each with one role.
They run in **your own Claude Code**, on your computer, only when you type a command.
Nothing runs by itself on GitHub and no API key is stored in the repository.

```
 you type  /plan <goal>
        |
   [ planner ] ---------> issues with acceptance criteria
        |                        |
        |            you type  /work <issue>
        |                        |
        |                 [ developer ] ---> branch agent/issue-N-... ---> pull request
        |                                                  |
        |                              you type  /review <pull request>
        |                              +-------------------+------------------+
        |                              |                                      |
        |                        [ reviewer ]                       Windows end-to-end test
        |                     reads the diff                       (GitHub runs it by itself)
        |                              |                                   [ QA ]
        |                              |                     results + acceptance criteria
        |                              +-------------------+------------------+
        |                                                  |
        +---------------------------------------> you merge on GitHub
```

## The commands

Open Claude Code in the repository folder and type:

| Command | Role | What happens |
|---|---|---|
| `/factory` | - | Shows the backlog, work in progress, pull requests and test results, and the next step |
| `/plan <goal>` | Planner ("CTO") | Proposes issues, and creates them after you say yes |
| `/work <issue>` or `/work ready` | Developer | One agent per issue, each in its own worktree, opens one pull request |
| `/review <pull request>` or `/review open` | Reviewer and QA | Two fresh agents check the diff, the test results and the acceptance criteria, and comment on the pull request |

The commands are in `.claude/commands/`. The roles are in `.claude/agents/`. All agents follow `CLAUDE.md`.
No agent approves, merges or pushes to `main`.

## Set it up once

1. Install [Claude Code](https://claude.com/claude-code) and sign in with your Claude account.
2. Install the GitHub CLI and sign in: `gh auth login`.
3. Clone the repository and open Claude Code in it:
   ```bash
   gh repo clone mayankjhamb/home-media-server
   ```
4. **Project board** (optional): create a GitHub Project with the columns Backlog, Ready, In progress,
   In review, Done. In the project's **Workflows** turn on "Auto-add to project" for this repository,
   "Item closed -> Done" and "Pull request merged -> Done".

## A normal round

1. `/factory` to see where things stand.
2. `/plan Make the organizer handle 4K remux file names` and say yes to the issues you want.
3. Put the label `agent:ready` on the issues you want done, then `/work ready`. Or `/work 12` for one.
4. Wait for the Windows test on GitHub (about ten minutes), then `/review open`.
5. If the verdict is "changes needed", let Claude send it back to a developer agent, then `/review` again.
6. Merge on GitHub (squash). The issue closes itself.

## Labels

| Label | Meaning |
|---|---|
| `agent:ready` | You allow a developer agent to take this issue at the next `/work ready` |
| `agent:in-progress` | A developer agent is working |
| `agent:blocked` | The agent stopped and asked a question in the issue |
| `needs-human` | Needs a real PC, a graphics card, a TV, or a decision |
| `type:*`, `area:*`, `priority:*` | Kind of work, part of the kit, urgency |

## Good to know

- The agents use your GitHub login, so issues, pull requests and comments appear under your name.
  GitHub does not let you approve your own pull request. As the owner you can still merge it: the
  merge button offers to bypass the approval rule. The seven test checks stay required.
- The repository is public, so strangers can open issues. **Read an issue from a stranger before you
  give it to an agent**: its text could try to trick the agent.
- Claude Code asks before it runs commands, unless you allowed them. Never let an agent run
  `scripts/*.ps1` or `tests/e2e/Run-E2E.ps1` on your own computer.
- An agent can be wrong. The tests on GitHub have no graphics card, no TV and no real media disk, so
  anything in those areas still needs your own test on the PC.
