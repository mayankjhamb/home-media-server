## What changes

<!-- One or two sentences. Link the issue: Fixes #123 -->

## Why

## How it was tested

- [ ] `python -m pytest organizer/tests` passes
- [ ] `tests/e2e/Test-Scripts.ps1 -Analyze` passes (if a `.ps1` file changed)
- [ ] The Windows end-to-end run is green
- [ ] Tested on a real Windows PC (say which parts)

## Checklist

- [ ] `.ps1` files are ASCII only and work in Windows PowerShell 5.1
- [ ] Scripts that change the system still support `-WhatIf`
- [ ] Docs are updated
- [ ] No secrets, no `config/settings.json`
