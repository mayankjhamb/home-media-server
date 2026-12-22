# The agent factory

Work in this repository can be done by Claude agents, each with one role.
A human (the owner) decides what starts and what is merged.

```
 owner gives a goal
        |
   [ planner ] ---------> issues with acceptance criteria
        |                        |
        |            owner adds label  agent:ready
        |                        |
        |                 [ developer ] ---> branch agent/issue-N-... ---> pull request
        |                                                  |
        |                              +-------------------+------------------+
        |                              |                                      |
        |                        [ reviewer ]                       Windows end-to-end test
        |                     reads the diff                                  |
        |                              |                                   [ QA ]
        |                              |                     results + acceptance criteria
        |                              +-------------------+------------------+
        |                                                  |
        +--------------------------------------> owner approves and merges
```

## The roles

| Role | Starts when | What it may do | Rules file | Workflow |
|---|---|---|---|---|
| Planner | The owner runs it with a goal | Read code, create and comment on issues | `.claude/agents/planner.md` | `agent-planner.yml` |
| Developer | The owner adds `agent:ready` to an issue | Change code on its own branch, open one pull request | `.claude/agents/developer.md` | `agent-developer.yml` |
| Reviewer | A pull request is opened or updated | Read the diff, comment | `.claude/agents/reviewer.md` | `agent-reviewer.yml` |
| QA | The Windows test of a pull request finishes | Read results, comment | `.claude/agents/qa.md` | `agent-qa.yml` |

All agents follow `CLAUDE.md`. No agent can approve, merge or push to `main`.

## Set it up once

1. **Install the Claude GitHub app** on this repository: <https://github.com/apps/claude>.
   Without it, a pull request opened by the developer agent does not start the tests.
2. **Add your Anthropic API key** as a repository secret named `ANTHROPIC_API_KEY`.
   In a terminal, in the repository folder (it asks for the key and does not show it):
   ```bash
   gh secret set ANTHROPIC_API_KEY
   ```
   Agent runs are billed to this key. Set a monthly spend limit in the Anthropic Console.
3. **Project board** (optional): create a GitHub Project with the columns Backlog, Ready, In progress,
   In review, Done. In the project's **Workflows** turn on "Auto-add to project" for this repository,
   "Item closed -> Done" and "Pull request merged -> Done".

## Use it

- **Plan**: Actions > "Agent - planner" > Run workflow, and type the goal. Or:
  ```bash
  gh workflow run agent-planner.yml -f goal="Make the organizer handle 4K remux file names"
  ```
- **Start work**: read the issue, fix it if needed, then add the label `agent:ready`.
  Start a few issues at once only if they touch different files.
- **Review**: wait for the reviewer's `REVIEW:` comment and the QA agent's `QA:` comment.
  To ask for a change, comment on the pull request, then remove and add `agent:ready` on the issue
  again, or fix it yourself.
- **Merge**: approve and squash-merge. The issue closes itself.

## Labels

| Label | Meaning |
|---|---|
| `agent:ready` | The owner allows a developer agent to start. Only the owner's label starts it |
| `agent:in-progress` | A developer agent is working |
| `agent:blocked` | The agent stopped and asked a question in the issue |
| `needs-human` | Needs a real PC, a graphics card, a TV, or a decision |
| `type:*`, `area:*`, `priority:*` | Kind of work, part of the kit, urgency |

## Safety

- The repository is public, so strangers can open issues and write comments. Their text never starts an
  agent: only the owner's `agent:ready` label does. **Read an issue from a stranger before you label it.**
- Pull requests from forks are not reviewed by agents and get no secrets.
- Agents get a short list of allowed commands in each workflow. They cannot run the kit's scripts.
- `main` is protected: pull request, green tests and the owner's approval are required.
- An agent can be wrong. The tests on GitHub have no graphics card, no TV and no real media disk, so
  anything in those areas still needs your own test on the PC.
