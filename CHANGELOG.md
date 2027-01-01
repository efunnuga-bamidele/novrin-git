# Changelog

## 0.1.1

- **Security:** a filter program that was changed or added in a folder you already trust could run once before Novrin Git asked you again, for example while it looked at the changes or after a merge. Now only the exact filters you agreed to are used. You are asked first about any other.
- **Security:** a repository could give a filter, hook or other program a name with a hidden accent, so that Novrin Git did not see it and never asked. Names are now compared byte by byte, as Git does.
- **Security:** settings can include a file of the project itself. An action that would change such a file is now refused before it starts, because Git would read the new version, with new programs in it, before you are asked. Do that step in a terminal; the app then asks you again.
- **Security:** the folder of the hooks is now found the way Git finds it, also when it is written as `~name/…` or in another of Git's special ways. Before, such hooks were not shown in the question and could run.
- **Security:** putting work aside and bringing it back no longer run a hook that they have just changed.
- **Security:** hooks in a folder that does not let anyone list what is in it were not seen, and could run without a question. You are now asked first.
- An action no longer slows down or seems to hang while another window covers Novrin Git.
- Fetching and sending stop when the address of the server was changed since the page showed it, also when only the user name in it is different, and when the name stands for a group of servers.
- When a folder stands where a deleted file was, committing the deletion no longer takes in what is in the folder.
- A branch whose name begins with a hyphen is no longer misread when you switch to it or rename it.

## 0.1.0

First version, for Macs with Apple silicon and macOS 14 or later.

- Changes with differences side by side or in one column; whole files, blocks or single lines go into a commit; the last commit can be corrected.
- History as a graph, with search by words, person, file and date; the history of one file; who wrote which line; two states compared.
- Branches, tags, work put aside, taking over and undoing commits, simple rebase.
- Conflicts decided place by place or by hand, and breaking off.
- Clone, fetch, pull and push with the Git on the Mac and its own sign-in; replacing on a server only with lease and after a warning.
- Way Back: whatever an action could lose is kept first and can be brought back.
- Programs that a repository brings along are started only after you trust the folder.
- Not signed, so macOS blocks it the first time; see the README.
- Not tried with a real server or sign-in, on Intel or on other Macs yet.
