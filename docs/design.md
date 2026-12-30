# Novrin Git for Mac: first version

Shows what a Git repository holds and what changed in it, and does the everyday work: commits, branches, taking in and sending, conflicts. For somebody who does not know Git: each action has a plain name, and the Git word and the command stand beside it in small letters (can be switched off).

## Rules that come before every feature

1. **Looking runs nothing.** A repository from a stranger can name programs in its settings and hooks. Opening, listing, comparing and searching never start one of them, never use the network and write nothing into the repository.
2. **A question before the first change.** Before the first action that could run something from the repository, the app lists the programs the repository brings and asks whether this folder is trusted. If they change later, it asks again.
3. **Way back first.** Before an action that can lose a commit or unsaved work, a safety point is kept. If it cannot be kept, the action does not start.
4. **Checked again right before.** An action carries what the page showed (branch, commit, chosen contents), and an answer counts only for the state in which the question was asked. If that is no longer so, nothing is done and the page is read again.
5. **The network only on a click**: clone, get (fetch), get and take in (pull), send (push). No automatic fetch exists in this version.
6. **No password, no key.** The app never asks for one, shows one or stores one. Git uses its own sign-in. Passwords inside an address are shown as "…".
7. **No setting of Git is changed** without a button that says so (the name on commits; which place a branch belongs to; taking away a remote is not offered).
8. **No false state.** What could not be read is shown as an error in place of the old state, never beside a tick.

## How git is called

The real program is started, not `/usr/bin/git`: that one is only a pointer and opens an installation window when there is nothing behind it. Looked for in this order: the developer folder chosen on this Mac, Xcode, the command line tools. At least version 2.42. Without one, the start page says so and shows `xcode-select --install` to copy; the app does not install anything.

- Started directly, without a shell; names are handed over as bytes, lists of names through a pipe with a zero byte between them, always after `--` and with `--literal-pathspecs`.
- A session and process group of its own, no terminal, all other open files closed. Stop sends the group a "please end", after 3 seconds "end now".
- One thread for each running git, never one of Swift's few. A disk that does not answer holds up only that thread. Reading has a time limit (60 s; the history can only be stopped by hand) and a size limit.
- The end is the end of git itself, not the end of its output: a hook that leaves a program behind cannot hang the app. What is in the pipes at that moment is still read, for half a second at most.
- All `GIT_*` variables of the outside are removed. `GIT_TERMINAL_PROMPT=0`, `GIT_EDITOR=:`.

### Looking (untrusted)

Settings are overridden through `GIT_CONFIG_COUNT` and its keys, because in `-c name=value` a name with `=` in it could slip through:

| Danger | Answer |
|---|---|
| hooks as files | `core.hooksPath=/dev/null` |
| hooks in the settings (`hook.<name>.command`, new in Git 2.54; the line above does not stop them) | `hook.<name>.enabled=false` for every name found |
| `core.fsmonitor` | `false` |
| filters (`filter.<name>.clean`, `smudge`, `process`) | emptied for every name found |
| external diff, text conversion | `--no-ext-diff --no-textconv` |
| `log.showSignature`, `gpg.program` | switched off |
| fetching missing objects by itself (partial clone) | `GIT_NO_LAZY_FETCH=1`, no protocol allowed |
| `core.sshCommand`, `credential.helper`, `core.askPass` | emptied; nothing in looking uses them |
| git writing its index while looking | `GIT_OPTIONAL_LOCKS=0` |
| submodules with settings of their own | not entered (`--ignore-submodules=dirty`) |
| `core.worktree` pointing to another folder | refused: the files must be in the folder that was opened |

The names are found by reading the settings with `git config --list`, which runs nothing. In a trusted repository looking works the same way, except that filters are used: without them files of Git LFS would look changed. As long as filters are switched off and the repository uses some, the page says so.

### Acting (trusted)

Hooks, filters, signing and the user's settings work as they do in a terminal. Overridden: the file monitor, automatic clearing up (`gc.auto=0`, so that nothing is thrown away on the side), entering submodules, automatic putting aside (`autoStash`), moving other branches during a rebase, `rebase.instructionFormat` (it could write commands into the list of a rebase), and `merge.directoryRenames` (it could put a file at a place nobody looked at). `user.useConfigOnly=true`: without a name, git would make one up from the name of the computer and publish it.

### Trust

What the repository brings: hooks as files (active ones), and in its own settings every key that names a program: `core.fsmonitor` (when it is a program), `core.hooksPath`, `core.sshCommand`, `core.gitProxy`, `core.askPass`, `core.editor`, `core.alternateRefsCommand`, `sequence.editor`, `gpg.*program`, `gpg.ssh.defaultKeyCommand`, `credential.*helper`, `filter.*`, `diff.external`, `diff.*.command`, `diff.*.textconv`, `merge.*.driver`, `remote.*.uploadpack`, `receivepack`, `vcs`, `hook.*`, `submodule.*.update`, `trailer.*.command`, `protocol.*.allow`, `lfs.customtransfer.*`, `lfs.extension.*`, `fetch.bundleURI`, `remote.*.proxy`, everything under `http` except a few harmless ones (it could send the sign-in elsewhere or have a server write into any file), and included settings files. A fingerprint over these keys, their values and the contents of the hooks is kept with the yes. It is made again before every action. Another fingerprint: another question, "its programs have changed". Repositories the app itself made or cloned are trusted with their fingerprint at that time.

**A server that is a folder on this Mac** (`file://`, a path, an address rewritten to one, or a remote without an address, whose name is then the path) runs its own hooks as the user when something is sent there. Its hooks and settings belong to the list and the fingerprint. A clone from such a folder is not trusted by itself.

**Hooks that come with another state.** Hooks can lie in the working folder (`core.hooksPath`, or links that lead there), and a merge, switch or rebase can bring new versions. When it changes anything on the way to a hook, also where nothing is yet, that one action runs without hooks and says so; the next one asks about the new versions.

The fingerprint does not follow what a hook in turn starts, nor scripts in the folder that a setting names. The question says "trust this folder", not "these programs are harmless".

## What is read and written

Read: through git only; besides that the working files themselves (for a kept copy), the marker files of an unfinished merge or rebase in the git folder, and the hooks.

Written in the repository: through git, and
- `<git folder>/novrin-way-back/`: safety points;
- `refs/novrin/way-back/…`: hidden refs that hold commits. They are not branches; a normal push does not send them (`git push --mirror` in a terminal would). The history page leaves them out;
- working files, only when throwing away, bringing back and saving a solved conflict.

Written for the app: `~/Library/Application Support/Novrin Git/`: the list of repositories, choices, the trusted fingerprints.

## Names

A path is a row of bytes. It is shown as text; what is not valid UTF-8, cannot be seen or turns the writing direction is shown as its number. The app's own file work (never git's) goes only through folders that are no links.

## Pages

**Repositories.** The added folders with branch, number of files with unsaved work, ahead and behind, unfinished merge. Add a folder (also by drop), clone, make a new one, take out of the list (the folder stays). A folder that is not there or not readable says so.

**Changes.** Left the files: "In the next commit" (staged) and "Not in it" (changes, new files). Right the difference of the chosen file, in one column or two, with the changed words marked. A tick on a file, a block or a line puts it in or takes it out. Below: message and Commit.

**History.** Graph, message, person, date. Search by text, person, file and date. A commit shows its files and their differences. From there: new branch here, tag here, take over (cherry-pick), undo by a new commit (revert), compare with …. History of one file, and who wrote which line. Any two states can be compared.

**Branches.** Branches here, on the servers, tags, what was put aside, linked folders.

**Way Back.** All safety points, newest first.

**Settings.** Git words, the name on commits, the git in use, trusted folders, what the app ran (commands of this session).

## Actions

"Clean" means: no changed files that Git knows. New files may be there.

| In the app | Git | Needs | Way back |
|---|---|---|---|
| Put into the commit (file) | `add` | | the index before, when it held a version that is nowhere else |
| Take out of the commit (file) | `reset -- file` | | the same |
| Put in, take out (block, line) | `hash-object`, `update-index` | difference is still the one shown | the same |
| Commit | `commit -F -` | chosen contents and branch as shown | nothing is lost |
| Correct the last commit | `commit --amend` | as above; warning when a server already has it | the old commit |
| Throw away changes | `restore` | a question | the files themselves, moved |
| Throw away a block or lines | file is written anew | the question; file as shown | the file |
| New branch, new tag | `branch`, `tag` | name is free | nothing is lost |
| Switch | `switch` | git refuses when changes would be lost | nothing is lost |
| Rename a branch | `branch -m` | name is free | nothing is lost |
| Delete a branch, tag | `branch -D`, `tag -d` | a question that names commits only it has | the commit |
| Put aside | `stash push -u` | | nothing is lost |
| Bring back what was put aside | `stash apply`, then `drop` | clean | the stash; it also stays when what was chosen for the commit no longer fits, or after a conflict |
| Delete what was put aside | `stash drop` | a question | the stash |
| Merge | `merge` | clean | the branch before |
| Take over a commit | `cherry-pick` | clean, no merge commit | the branch before |
| Undo by a new commit | `revert` | clean, no merge commit | the branch before |
| Move my commits on top (rebase) | `rebase` | clean, no merge commits among mine; warning when a server already has them | the branch before |
| Break off | `… --abort` | a question | conflict files as they are |
| Get | `fetch` | target refs are only the copies of the server's branches | the server's old branch, when it was replaced |
| Get and take in | `fetch`, then `merge` or `rebase` | as for these | as for these |
| Send | `push` | a page that names the place and lists the commits | nothing is lost |
| Replace what is there | `push --force-with-lease=…` | the server still has what was last got; a warning that lists what disappears | the server's old commit |

**Files in the way.** Git does not touch new files, but it silently overwrites files that are ignored. Before switching, merging, taking over, undoing and rebasing, the app looks at every file the other side changes, and in a rebase at every file that one of my commits touches on the way. If one of them is on the disk but not known to Git here, or a folder has its name, it refuses with the names.

**Committing** compares the branch, the last commit and all chosen contents with what the page shows, directly before.

**Lines.** The difference comes from git with the whole file as context, so both sides are known byte for byte. The new content is put together from their lines: lines not chosen stay as they are in the commit, or stay out. It is written as an object and entered in the index. A line without an end that lands in the middle gets the end of the line before. All chosen gives exactly the new file, none chosen exactly the old one; tests hold this for every combination. Files that go through a filter, binary files, links and very large files only go as a whole.

**Files of Git LFS** without the LFS program would be committed as a whole and spoil the repository. Putting them in is refused with an explanation.

## Conflicts

While a merge, rebase, take-over, undo or bringing back is not finished, the Changes page shows it on top, with the files in conflict. Each side has its real name: in a rebase git's "ours" is the other branch, and the page says so.

For a text: blocks from the file as it lies on the disk, so that work done elsewhere counts. If the file is still as git left it, the blocks are calculated anew from the three versions, with the common start. For each block: this side, the other side, both in either order, the common start, or typed by hand. The whole result can be edited by hand as well. Saving writes the file, after a look whether it is still the one that was read; the first save keeps a copy.

**Solved** is only said with a click, and only works when no mark is left in the file on the disk; otherwise the app asks whether these lines belong there. Git learns of it then (`add`). For a file deleted on one side: keep or delete. For binary files and links: one side or the other. Submodules in conflict: the page says that this version cannot do it.

**Breaking off** goes back to the state before. Because these actions start only when clean, that is exactly the old state; new files stay. When the unfinished merge was started somewhere else, the question says that this is not certain. The conflict files as they are at that moment are kept.

Bringing back something put aside has no "unfinished" in Git. The app notes it in its folder. The note counts only as long as the last commit is the same. “Finish” or a commit ends it. Breaking off sets the known files back to the last commit. In each case what was put aside still exists.

## Way back

A point has: title, date, command, folder, the branch and commits before and after, kept files, the index before. Order: write the note (unfinished) → set the refs → keep the files → act → mark the note as finished. A point that stayed unfinished means that something was broken off; the page says so on top.

Bringing back never overwrites anything without a point of its own, so it can be undone too:
- **Branch moved**: if it is still where the action left it, it is set back (`reset --keep`, after correcting a commit `reset --soft`). If there are newer commits, only "make a branch there" is offered, and that is always possible.
- **Branch, tag, put-aside deleted**: made again if the name is free.
- **Files**: go back to their place; what is there now is kept first.
- **Index**: set back to the kept one.
- **Broken-off action** on a clean folder: the known files are set back to the commit before, files that the action had just created, and newer ones in the place of kept files, are moved into the point. If the branch has newer commits by now, nothing is done.
- **Broken-off correction** of the last commit: no file is touched. The app looks whether the commit was made, and removes the point or completes it.

Points stay until the user removes them; the page shows how much room they take. Kept files are clones: on a Mac disk they need no room until the original changes.

## Network

`fetch`, `push` and `clone` run git with its own sign-in: credential helper, SSH agent and keys. There is no terminal, so git and ssh cannot ask; they fail, and the app explains what is missing: no sign-in stored, key not accepted, server not known yet, no such repository, no connection.

**Sending** names exactly one place, one branch and one commit: `push <remote> <commit>:refs/heads/<name>`. The page before shows the address, the branch, and all commits the server does not have, as far as is known from the last getting. When the branch there has another name, the page warns and the button names it. Tags, other branches and submodules are not sent along, whatever the settings say. If the server has newer commits, git refuses, and the app says "get first".

**Replacing** has its own red button, only when the branches have gone apart. It lists the commits that disappear from the server, and holds only if the server still has the commit that was last got.

**Fetching** is refused when the settings of the remote would write into the user's own branches.

**Clone** goes into a new folder only. Allowed ways: https, http, ssh, git, and folders on this Mac.

## Only recognised in this version

Submodules (shown as "linked repository"; its commit can be put in as a whole, nothing goes into it), Git LFS (works through the user's own LFS), linked worktrees (can be opened; a branch in use elsewhere is named), shallow clones ("only a part of the history is here"), partial clones (what is missing is not fetched silently), bare repositories (history and branches only), bisect and `am` in progress (named, left alone), sparse checkout (named).

## Limits

| What | Limit | Beyond |
|---|---|---|
| History | 500,000 commits | the list says that there are more |
| Difference of one file | 8 MB, 200,000 lines | only as a whole |
| One line shown | 2,000 characters | "…" |
| Output of git when looking | 512 MB | error |
| Conflict file | 8 MB | one side or the other |

## Parts

`GitCore` (no window, tested) and `NovrinGit` (the app, on NovrinKit and NovrinUI).

| In Core | Does |
|---|---|
| `Runner` | starting a program, pipes, stop, time limit |
| `Git`, `Repo` | finding git, environment, looking and acting |
| `Trust` | programs a repository brings, fingerprint |
| `Name` | file names as bytes, plain text for the screen |
| `Status`, `Patch`, `Words` | changes, differences, single lines, words |
| `History`, `Graph` | commits, search, lanes, blame |
| `Refs` | branches, tags, put aside, remotes |
| `WayBack` | safety points |
| `Work`, `Network` | all actions |
| `Conflict` | blocks, sides, result |

## Window

The family's backdrop and emblems; panes are paper in light, dark glass in dark. Differences and lists are drawn only where visible. The page is read again when files change (macOS tells the app; no polling), at most once a second and never longer than a fifth of the time, and only while the window can be seen.

Colours: removed orange with `−`, added blue with `+`, as in Novrin Compare; most colour-blind people can tell them apart.

| Key | Does |
|---|---|
| ⌘O | add a folder |
| ⌘1 … ⌘5, ⌘, | pages, settings |
| ⌘R | read again |
| ⌘↩ | commit |
| ⌘F | search the history |
| ⇧⌘G, ⇧⌘L, ⇧⌘P | get, get and take in, send |
| ⌘. | stop |

## Trying out

`NOVRIN_DATA`, `NOVRIN_DEMO=1`, `NOVRIN_SNAPSHOT` and `NOVRIN_SELFTEST` in debug builds. Tests and demo use a home folder of their own, no settings of the user, and refuse to write when a repository is not inside their own temporary folder.

## Measured

An invented repository with 100,000 commits and 50,000 files, on a Mac with Apple silicon that was busy with other work, December 2026 (`NOVRIN_MEASURE=1`):

| What | Seconds |
|---|---|
| Open it; its state | 0.06; 0.17 |
| First commits on the page; the whole history; laying out the graph | 0.46; 0.63; 0.05 |
| Search by words; by person; by file | 0.52; 0.70; 3.99 |
| History of one file with over 500 commits; who wrote which line | 1.21; 0.02 |
| State with 20,000 changed files | 0.49 |
| Put 20,000 files in; take them out | 1.40; 0.52 |
| Throw 20,000 files away, with a copy kept; bring them back | 4.37; 4.71 |
| A difference of 150,000 lines | 0.56 |

At rest, with a repository open, the app used 0.1 to 0.4 % of one core and read nothing again.

## Later

Submodules, LFS without the program, making worktrees, interactive rebase, signing pages, pictures side by side, deleting branches on a server, sending all tags, automatic getting, bisect, Windows and Linux.
