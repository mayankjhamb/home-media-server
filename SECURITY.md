# Security policy

## Supported versions

Only the latest commit on `main` is supported.

## Report a vulnerability

Please do not open a public issue for a security problem.

Use GitHub's private reporting: open the **Security** tab of this repository and choose **Report a vulnerability**.
Say what you found, how to reproduce it, and which script or file is affected.

You can expect a first answer within 7 days.

## Scope

The kit runs with administrator rights on a home PC, so these are in scope:

- A script that changes more of the system than its `-WhatIf` output says.
- The organizer moving or deleting files outside the folders named in `config/settings.json`.
- Secrets (the Jellyfin API key or admin password) written to a log, a report or the repository.
- A download in a script that is not checked or comes from an unexpected host.

Problems in Jellyfin itself belong to the [Jellyfin project](https://github.com/jellyfin/jellyfin/security).

## Keep your own secrets out

`config/settings.json` and `config/settings.test.json` can hold an API key. Both are git-ignored. Never commit them.
