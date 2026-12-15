# FolderTerm

A macOS terminal that groups your shells by project. Each project in the sidebar has its own row of tabs, and everything comes back after a restart.

![FolderTerm: projects with their branch and status in the sidebar, a running dev server on :5173, and Claude Code waiting in the components tab](docs/screenshots/overview.png)

## Features

**Projects and tabs**
- Each project in the sidebar has its own tabs. New tabs open where the current tab is.
- A project shows its branch and git state: `±` changed files, `↑` commits to push, `↓` commits to pull.
- Badges show what needs you: `▶ :5173` for a running dev server, `✻` while Claude Code works, `✻ waiting` when it waits for you.
- ⌘P jumps to any project or tab by typing part of its name.
- Close a project or tab with its ×, a middle-click, or ⇧⌘W / ⌘W.

**Dev servers**
- **▶** in the status bar runs the `dev` or `start` script of the nearest `package.json`, with npm, pnpm, yarn or bun.
- While it runs, click **↗ :port** to open it in the browser.
- If a command fails because its port is in use, FolderTerm names the process that holds it and can stop it and retry.

**Status bar**
- **node** turns yellow when the version does not match `.nvmrc`, `.node-version`, `.tool-versions` or `engines.node`.
- **gh** shows your GitHub account.
- **aws** shows the SSO profile and turns yellow when the session is about to end. Click it to log in.
- **My PRs** shows the checks (✓ ✗ ●) and review state of your pull requests.
- **To review** lists the pull requests that wait for you. Open one, or check it out in its project in one click.
- Booted iOS simulators and Android emulators show on the right. Click one to shut it down.

**Notifications** (each one can be turned off in Settings, ⌘,)
- A new review request, failing or passing checks, an approval or requested changes on your pull requests
- Claude Code waits for you in a tab you are not looking at
- A command that ran longer than 30 seconds finishes in the background
- An AWS SSO session ends within 10 minutes

**Also**
- ⌘-click a path such as `src/app.ts:42:7` to open it in your editor (VS Code by default, or any command in Settings).
- Projects, tabs, directories and scrollback come back after a quit or reboot.
- ⇧⌘Space hides and shows FolderTerm from any app. Closing the window keeps your shells running.

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| New tab / new project | ⌘T / ⌘N |
| Close tab / close project | ⌘W / ⇧⌘W |
| Go to project or tab | ⌘P |
| Next / previous tab | ⇧⌘] / ⇧⌘[ or ⌃Tab / ⌃⇧Tab |
| Next / previous project | ⌥⌘↓ / ⌥⌘↑ |
| Tab 1–8, last tab | ⌘1–⌘8, ⌘9 |
| Project 1–9 | ⌃⌘1–⌃⌘9 |
| Rename tab | ⇧⌘R |
| Start / stop dev server | ⌥⌘R |
| Find / clear buffer | ⌘F / ⌘K |
| Font size | ⌘+ / ⌘- / ⌘0 |
| Settings | ⌘, |
| Close all simulators & emulators | ⌥⌘K |
| Hide / show FolderTerm | ⇧⌘Space |
| Open a file path | ⌘-click |

## Install

You need macOS 13 or later and Swift 5.9 or later (Xcode or the Command Line Tools).

```bash
git clone https://github.com/nbergkvist/folderterm.git
```

```bash
cd folderterm && ./build.sh
```

`build.sh` builds a release version, packages it as `dist/FolderTerm.app` with ad-hoc signing, and copies it to `~/Applications`. Run it again after pulling changes, then quit and reopen FolderTerm.

The `gh` and `aws` items need those CLIs installed. The pull request features need `gh auth login`. The first time a notification is on, macOS asks you to allow notifications from FolderTerm.

## How it works

- Terminal emulation comes from [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).
- For zsh, FolderTerm sets `ZDOTDIR` to its own startup files. They load your normal dotfiles unchanged. Hooks then report when a command starts and ends, and its exit status. They also send the directory and a few environment variables. FolderTerm never edits your dotfiles.
- FolderTerm stores its state in `~/Library/Application Support/FolderTerm` (`state.json` plus one scrollback file per tab).

For debugging, the binary also answers a few flags without opening a window:

```bash
FolderTerm --probe                # what the status bar would show for this shell
FolderTerm --dev-script <dir>...  # what ▶ would run in each directory
FolderTerm --devices              # running simulators and emulators
```
