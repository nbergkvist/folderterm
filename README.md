# FolderTerm

A macOS terminal that groups your shells by project. Each project in the sidebar has its own row of tabs, and everything comes back after a restart.

![FolderTerm with five projects in the sidebar and three tabs open in acme-web](docs/screenshots/overview.png)

## Features

### Projects with their own tabs

- The sidebar lists your projects. Each one points to a directory. New tabs start in the directory of the current tab, or in the project directory.
- Switching projects swaps the whole tab row. You only see the shells of the current project.
- Close a project with the × on its pill, a middle-click, ⇧⌘W, or right-click → **Close Project…**. You confirm first. FolderTerm never touches files on disk.
- Right-click a project to rename it, change its directory, reveal it in Finder or move it up and down.

![The mobile-app project selected, showing its own two tabs](docs/screenshots/projects.png)

### Tabs

- ⌘T opens a tab. You can also click **+** or double-click empty space in the tab bar.
- Double-click a tab to rename it. Leave the name empty to go back to the automatic title.
- Right-click a tab to move it left or right, or to another project.
- Close a tab with its ×, a middle-click or ⌘W. Typing `exit` closes it too.

### One-click dev server

- The status bar finds the nearest `package.json` with a `dev` or `start` script.
- It picks the package manager (npm, pnpm, yarn or bun) from the lockfile or the `packageManager` field.
- Click **▶** to start the script in a dedicated **▶ dev** tab.
- While the script runs, the button turns into a red **■**. Click it to stop the script.
- ⌥⌘R starts and stops it from the keyboard.

![The dev server running in its own tab, with a stop button in the status bar](docs/screenshots/dev-server.png)

### Status bar

- **node / gh / aws:** the Node version, GitHub account and AWS profile of the active shell. Click to refresh.
- **My PRs / To review:** your open pull requests, and the ones that wait for your review. The counts come from the `gh` CLI. Click a count for the list, and click a pull request to open it on GitHub.
- **Review notifications:** a macOS notification appears when a new pull request shows up in your review list. Click it to open the pull request. Turn it on or off in **FolderTerm → Notify About New Review Requests**, or in the **To review** menu. FolderTerm checks every two minutes.
- **Simulators and emulators:** booted iOS simulators and running Android emulators show up on the right. Click one to shut it down. ⌥⌘K closes all of them.

### Comes back where you left it

FolderTerm saves your projects, tabs, working directories and the scrollback of every tab. After a quit or a reboot, each tab reopens in its last directory. Its old output shows above a `── restored ──` line.

### Small things

- ⇧⌘Space hides and shows FolderTerm from any app.
- Closing the window only hides it. Your shells keep running until you quit.
- ⌘F finds text in the scrollback, and ⌘K clears it.
- The Option key types characters such as `@ [ ] { } |` on Nordic keyboards. This matches "Option sends: Normal" in iTerm2.
- The colour scheme is Snazzy.

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| New tab | ⌘T |
| New project | ⌘N |
| Close tab | ⌘W |
| Close project | ⇧⌘W |
| Rename tab | ⇧⌘R |
| Start/stop dev server | ⌥⌘R |
| Next/previous tab | ⇧⌘] / ⇧⌘[, or ⌃Tab / ⌃⇧Tab |
| Next/previous project | ⌥⌘↓ / ⌥⌘↑ |
| Go to tab 1–8, last tab | ⌘1–⌘8, ⌘9 |
| Go to project 1–9 | ⌃⌘1–⌃⌘9 |
| Bigger/smaller/actual font size | ⌘+ / ⌘- / ⌘0 |
| Find | ⌘F |
| Clear buffer | ⌘K |
| Close all simulators & emulators | ⌥⌘K |
| Hide/show FolderTerm | ⇧⌘Space |

## Install

You need macOS 13 or later and Swift 5.9 or later (Xcode or the Command Line Tools).

```bash
git clone https://github.com/nbergkvist/folderterm.git
```

```bash
cd folderterm && ./build.sh
```

`build.sh` builds a release version, packages it as `dist/FolderTerm.app` with ad-hoc signing, and copies it to `~/Applications`. Run it again after pulling changes, then quit and reopen FolderTerm.

The `gh` and `aws` items need those CLIs installed. The pull request counts need `gh auth login`.

## How it works

- Terminal emulation comes from [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).
- For zsh, FolderTerm sets `ZDOTDIR` to its own startup files. They load your normal dotfiles unchanged. Then a prompt hook sends the directory and a few environment variables to the app. FolderTerm never edits your dotfiles.
- FolderTerm stores its state in `~/Library/Application Support/FolderTerm` (`state.json` plus one scrollback file per tab).

For debugging, the binary also answers a few flags without opening a window:

```bash
FolderTerm --probe                # what the status bar would show for this shell
FolderTerm --dev-script <dir>...  # what ▶ would run in each directory
FolderTerm --devices              # running simulators and emulators
```
