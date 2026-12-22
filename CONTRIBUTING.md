# Contributing

Thank you for helping. This kit changes real PCs, so changes must be small, tested and easy to review.

## Before you start

- For a bug, open an issue with the full output of the failing script.
- For a bigger change, open an issue first and describe the idea.
- For a security problem, follow [SECURITY.md](SECURITY.md). Do not open a public issue.

## Set up

You need Git and Python 3.11 or newer. PowerShell 7 is optional but useful.

```bash
python -m pip install -r organizer/requirements.txt
python -m pytest organizer/tests
```

On Windows the organizer tests need a helper plugin:

```powershell
$env:PYTHONPATH = 'tests'
python -m pytest -p windows_file_times organizer\tests
```

Check all PowerShell files for syntax errors without running them:

```powershell
.\tests\e2e\Test-Scripts.ps1 -Analyze
```

**Never run `scripts\*.ps1` or `tests\e2e\Run-E2E.ps1` on a PC you care about.**
They install software and change firewall and power settings. Use a spare virtual machine, or let GitHub Actions run them.

## Rules for the code

- PowerShell must work in Windows PowerShell 5.1 and PowerShell 7. Do not use `??`, the ternary operator or `&&`.
- Keep `.ps1` files ASCII only.
- Every script that changes the system must support `-WhatIf`.
- The organizer must never move or delete a file without a journal entry that `undo` can use.
- Add or update a test for every change in behaviour.
- Do not weaken a test to make it pass. Fix the cause.

## Pull requests

1. Make a branch from `main`.
2. Keep one topic per pull request.
3. Fill in the pull request template.
4. All checks must be green: the organizer tests, the script check and the Windows end-to-end test.

`main` is protected. Changes arrive by pull request and are squash-merged.
