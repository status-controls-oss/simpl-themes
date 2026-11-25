# Security policy

SIMPL Themes loads theme files that people share with each other, and its Apply step runs as administrator to write SIMPL Windows and SIMPL+ settings. A flaw that lets a theme file run code, or makes Apply change anything other than those settings, is a vulnerability, and we want to hear about it.

## Reporting a vulnerability

Report it privately through [GitHub's private vulnerability reporting](https://github.com/status-controls-oss/simpl-themes/security/advisories/new). Please don't open a public issue for it.

Include what you did, what happened, and the version (shown in the window title and in the `VERSION` file). We aim to reply within a week. Once a fix is released we'll publish an advisory, crediting you unless you'd rather not be named.

## Supported versions

Only the latest release gets fixes.

## What's in scope

- Theme files that run code, or make the app read or write files outside the locations listed under [Where things live](README.md#where-things-live) in the README.
- Apply changing anything other than the `[Colors]` section of `smpwin.ini` and the SIMPL+ `EditorSettings` registry values, or changing them to something the theme didn't ask for.
- Ways for a non-admin program to get its own code run by the elevated Apply, other than by editing the app's own files.

Out of scope: anything that needs the attacker to already be able to edit the app's folder or scripts, run programs as you, or have admin rights, since they could then run what they like anyway. The app runs from wherever you extract it, so keep it in a folder only you can change.
