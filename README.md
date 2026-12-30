# Novrin Git

A calm window for Git: see what you changed, keep it, go back, work on branches, and settle conflicts. For people who are new to Git and for those who are not. Every action has a plain name, with Git's own word and the command beside it.

- **Changes.** The files you changed, side by side or in one column, with the changed words marked. Put whole files, blocks or single lines into a commit. Correct the last commit; the app warns when others may already have it.
- **History.** A graph with branches and tags. Search by words, person, file and date. The history of one file, and who wrote which line. Compare any two states.
- **Branches.** Make, switch, rename, merge and delete them; tags; put work aside and bring it back; take over a single commit; undo a commit by a new one; move your commits on top of another branch.
- **Conflicts.** Both sides next to each other, and the common start. Decide place by place or write it by hand. A file counts as solved only when nothing is open, or when you say so. You can break off the whole merge; all is then as before.
- **Servers.** Get, take in and send, and get a whole repository from an address. Before sending you see which commits go where.
- **Way Back.** Before each action that could lose something, the app keeps what was there. One page lists it all and brings it back.

## It needs Git

The app uses the Git on your Mac and does not bring one along. If there is none, it says so. Apple gives it away: open Terminal, type `xcode-select --install` and follow the window.

## What it does with your things

- **Looking changes nothing and starts nothing.** A repository can bring programs of its own (hooks, filters and others). While you only look, none of them is started. Before the first action that could start one, the app shows them and asks whether you trust the folder. If they change later, it asks again.
- **The network is used only on your click**: for "Get", "Get and Take In", "Send" and "Get One from a Server". There is no automatic getting.
- **No passwords.** Git signs in as it does in a terminal. The app never asks for, shows or stores a password or key. If a sign-in is missing, it says so and explains what to do.
- **Replacing commits on a server** is possible only after a clear warning, and only if the server still has exactly what you saw.
- **Git's settings** change only when you click something that says so: your name on commits, and a new server.
- The app's own folder (`~/Library/Application Support/Novrin Git`) holds the list of your repositories. Only your user account can open it. The entries of Way Back lie inside each repository's `.git` folder and are never sent.

## Way Back in detail

Kept are commits (by a hidden name, so that Git does not clear them away) and copies of files with unsaved work. Entries stay until you remove them. Way Back is not a backup: when the folder is deleted, it is gone as well.

## Keys

| Key | Does |
|---|---|
| ⌘O | add a folder |
| ⌘1 … ⌘5, ⌘, | repositories, changes, history, branches, way back, settings |
| Space | put the chosen files or lines in, or take them out |
| ⌘↩ | commit |
| ⌘F | search the history |
| ⇧⌘G, ⇧⌘L, ⇧⌘P | get, get and take in, send |
| ⇧⌘B | new branch |
| ⌘R | read again |
| ⌘. | stop |

## Limits

- Merging, moving commits, taking over and undoing need a folder without unsaved work. Put it aside first.
- No rebase in which commits are reordered or joined, no bisect, no submodule handling beyond showing them.
- It was tried on one Mac with Apple silicon and Apple's Git 2.54, with invented repositories and servers that were folders on the same disk. It was **not** tried with a real server such as GitHub, a real sign-in, SSH keys, signed commits, Git LFS, repositories on network disks, other Git versions, other Macs, or Intel. The download is for Apple silicon only.

## Installing

Open the `.dmg` and drag the app to Applications. It is not signed by Apple, so macOS blocks it the first time: open System Settings, Privacy & Security, and click "Open Anyway".

## Building it yourself

`cd macos && swift build`. Tests: `swift test`. It needs the folder `novrin-kit` next to this one. How it works and why is in [docs/design.md](docs/design.md).

MIT licence.
