# PE

A small macOS editor for reviewing local Git repositories. The Rust library handles indexing, text scanning, syntax tokens, search, history and diff computation. Swift and AppKit provide native text editing and windows. There is no language server. PE uses the Git command line for history, diffs and local commits.

## Downloads

- [Latest development build](https://github.com/Alto-Consulting-AS/pe/releases/download/latest-build/PE.dmg) follows the most recently published revision of `main`.
- [Latest stable release](https://github.com/Alto-Consulting-AS/pe/releases/latest/download/PE.dmg) becomes available after the first stable tag.
- [Release history](https://github.com/Alto-Consulting-AS/pe/releases) includes the last 100 automated builds and all stable versions.

The universal disk image targets macOS 15 or newer on Apple silicon and Intel. PE is ad-hoc signed. macOS may block opening a downloaded copy because it has no Apple Developer ID signature or notarization. You can also build from source using the instructions below.

To download and verify a development build with an authenticated GitHub CLI, run these commands in an empty directory.

```sh
gh release download latest-build --repo Alto-Consulting-AS/pe --pattern PE.dmg
gh attestation verify PE.dmg --repo Alto-Consulting-AS/pe \
  --signer-workflow Alto-Consulting-AS/pe/.github/workflows/release.yml \
  --source-ref refs/heads/main --deny-self-hosted-runners
```

This checks the GitHub Actions origin of the disk image. For a stable version, use its tag in the download command and `refs/tags/vX.Y.Z` as the source ref. The maintainer publishes stable releases by pushing a `vX.Y.Z` tag on a commit from `main`. Pull requests are disabled.

## Updating PE

Release builds use `YYYY.MM.N`, where the year and month come from the GitHub Actions run's UTC creation date and `N` is the Publish PE run number. For example, run 5 in December 2026 is `2026.12.5`. Commits packaged in one run share a version. PE uses the exact commit for update comparisons and verification.

PE defaults to **Latest** and checks GitHub in the background at startup and every four hours. Select **PE → Update Channel → Stable** for tagged releases only. Switching channels never downgrades a newer installation.

Use **⌘⇧A → Check for Updates** to check immediately. When a build is available, click **Update PE** at the right of the tab bar. PE downloads the DMG, verifies the GitHub workflow, source revision, and app signature, then saves your work and restarts with the same projects. If saving fails or a Git commit or replacement is in progress, retry when ready. The previous copy is accessible from **PE → Show Previous Version in Finder**.

Updates require an authenticated GitHub CLI (`gh auth login`) in `/opt/homebrew/bin`, `/usr/local/bin`, or `~/.local/bin`. Install PE.app in a writable Applications folder before updating. Background checks are silent. A manual check displays any setup or network errors.

## Open a project

Open `~/Applications/PE.app`, use Finder's Open With menu, or run `pe .` from Terminal. Use ⌥⌘O to pick another folder. Each project has its own window. Press ⌘Q to close the front window. Other project windows stay open. The `de .`, `editor .` and `dedit .` launchers also work. On the last project, ⌘Q saves the session and quits PE.

## Resume work

Choose PE → Quit PE to save and restore the open projects on the next launch. Each project remembers its frame, panel layout, expanded folders, tabs in order, active file, caret and scroll positions. Standalone files also reopen. Opening an explicit location with Finder or the command line takes priority over session restoration.

PE remembers window sizes and positions separately for each set of connected displays. When you dock or unplug, your projects and tabs stay open. PE restores the project windows, sidebar widths, Git panel heights and any open search and diff windows for that setup. On a new setup, arrange the windows once. PE saves changes automatically.

Close the last project window to start with Recent Locations the next time you open PE. You can also click the Dock icon with no windows open or choose File → Recent Locations. Type part of a name or path, use ↑ and ↓ to select a result, and press Return to open it. Use Open Folder or Open File for a new location.

| Shortcut | Action |
| --- | --- |
| ⌘Q | Close the active window or quit on the last project |
| ⌘+ / ⌘− / ⌘0 | Enlarge, shrink or reset only the focused pane |
| ⇧⌘A or ⌘K | Find Action — search available commands by name, then use ↑ / ↓ and Return |
| ⌘2 | Focus the editor and reveal the caret |
| ⌥⌘L | Focus the Git filter. ⌘F also works in the commit list |
| ← / → in Git | Cycle Git tabs. File History requires an open file |
| ↑ / ↓ in Git | Select a commit or file |
| Esc in Git | Hide the Git panel and return to the editor |
| ⌘9 / ⌃9 / ⌥H | Git panel, local changes, file history |
| ⌘D | Diff selected Git entry or project file. Duplicate in the text editor |
| F7 / ⇧F7 | Next or previous change. Press again at the boundary to switch files |
| Esc / ⇧Esc | Close diff or search, return to the editor / hide panel |
| ⌘O / ⌃⌘O / ⌥⌘O | Go to class or type / go to file / open project folder |
| ⌘1 / ⌘E | Project tree / recent files |
| Double Shift / ⇧⌘O | Search Everywhere / recent projects |
| ⌃Q / ⌘W / ⌃Tab | Close project / close tab / cycle tabs |
| ⌘[ / ⌘] | Back or forward in file navigation |
| ⌘F / ⌘R / ⌘G / ⇧⌘G | Find / replace / next / previous |
| ⇧⌘F / ⇧⌘R | Find or replace in a directory. Choose any folder with Choose… |
| ⌘L / ⌥↑ / ⌥↓ | Go to line or column (`17`, `17:31`, `:31`) / expand selection / shrink selection |
| ⌥⌘W / ⌥⌘F / ⌘/ | Wrap / fold enclosing block / line comment |

Classes (⌘O), Files (⌃⌘O) and Actions (⇧⌘A or ⌘K) share one search window. Tab and Shift-Tab switch tabs and keep your query. With an empty query, Actions lists the last 10 distinct commands run from this tab first, most recent first. PE remembers the window size and position across projects for each display setup.

Go to Class searches declarations in supported source files up to 8 MiB, respects .gitignore, and shows up to 400 matches. Type a partial name and press Return to select its declaration. The scanner uses syntax patterns and may miss unusual declarations.

Use fn with F7 if macOS reserves your function keys. To remap shortcuts, create `~/Library/Application Support/PE/keybindings.json` with a mapping like `{"@p":"^@o"}` to use ⌘P for Go to File. Restart PE after changes. Modifiers in order are ^ Control, ~ Option, $ Shift and @ Command.

Zoom follows keyboard focus. The tree, editor, Git log, changed files, search results, preview and diff each remember their own size. Both sides of a diff stay aligned. Use View → Tab Text Size for tabs.

## Project explorer

Press ⌘1 to focus the tree and press it again while focused to hide it. Use ↑ and ↓ to move between visible entries. → expands a folder or selects its first child. ← collapses an open folder or selects the parent. Single-click opens a file and keeps keyboard navigation in the tree. Enter or double-click moves focus to the editor. Escape returns to the editor without opening the selection.

Click the breadcrumb path in the status bar to toggle the sidebar. Click the branch name on the right to search local and remote branches or run a Git action. Press ⌘9 to toggle the Git panel. The numbers beside UTF-8 show the caret line and column.

Folder icons distinguish source, tests, documentation, resources, scripts and configuration. File icons indicate type. Filename colors show Git status.

## Reviewing changes

Right-click the editor line numbers and choose **Annotate with Git Blame** to toggle annotations for that tab. Hover over a date or name to see commit details. Click the blue hash to select the commit in the ⌘9 log. If it is outside the current results, PE clears the filters and searches by full hash. Unsaved edits appear as local changes. Blame is disabled for paged files above 8 MiB.

Each diff pane shows its own continuous file with line numbers in the center. Click either pane or press ⌃⇧Tab to switch sides. The arrows move a read-only caret. The highlighted line and Ln / Col display follow that caret. F7 and ⇧F7 focus the side containing an insertion or deletion.

Diff windows initially cover the project window. Moving or resizing a diff saves its placement for future comparisons.

Press ⌃9 or click Changes next to Project. The sidebar stays open independently of the bottom Git log. Use ← and → to collapse or expand folders, ↑ and ↓ to select rows, Space to check a file or group, and ⌘D or Return to view a diff. Right-click a file to open it or copy its path.

To commit, check the files to include, enter a message and click Commit. PE saves the editor and runs `git commit --only` on the checked paths. Selecting a file includes its full working copy. Unchecked staged files remain staged. New files use `git add --intent-to-add` first. A rejected commit keeps your selection and message. Push is a separate action in the branch popup. Push and Update Project use the current branch’s configured upstream and require confirmation. Update Project only fast-forwards.

Select a commit to see a folder tree with file counts and the commit subject below. Click a folder or use the left and right arrows to collapse and expand it. Double-click a file or press ⌘D to open its diff. Merge commits compare to their first parent. Local Changes compares the saved tree with HEAD, including staged and unstaged edits together. File History compares a selected historical version with the current file. Renames appear as deletion and addition. In the ⌘9 log, combine Branch, User, Date and Paths with the text search. Branch and User support multiple selections. Use Apply to confirm, or press Return to toggle the highlighted entry and apply. Paths accepts files, folders and historical paths relative to the repository. File History uses its current file instead. Date filters use commit timestamps and include the entire last day. The arrow menu changes the sort order. The circled × resets all filters. Search covers the full history and returns 250 matches at a time. Right-click a row to copy its hash or path.

## File behavior

PE saves UTF-8 text when switching files, losing window focus or pressing ⌘S. If the file has changed since opening, saving prompts for conflict resolution. Changing tabs resets undo history. Directory-wide replacement requires confirmation and has no undo. The preview is limited to 1,000 matching lines. Narrow the query if it reaches that limit. Search respects ignore files within the selected tree. Use comma-separated suffixes such as *.rs, *.py. Syntax colors and structural selections use lightweight lexical rules.

Files above 8 MiB open read-only in pages of up to 350 lines. The bottom slider moves across the indexed region. Use ⌘L, Page Up, Page Down, or Follow for growing logs. ⌘F starts a case-sensitive literal scan from the current page and ⌘G continues. Selection and copying are limited to the loaded page. Directory search skips files above 8 MiB. Diffs allow 8 MiB per version and 100,000 combined lines.

## Build and verify

Use Rust 1.90 or newer and the macOS Command Line Tools. Build with `./build.sh`. Quit PE before reinstalling with `./install.sh`. The local bundle is ad-hoc signed. The optional font is loaded from the local IntelliJ installation, with a system monospace fallback.

Run `cargo test --release` for the Rust tests and `tests/explorer.sh` for windowless macOS checks, including zoom, navigation, editing and diff behavior.

Run `tests/performance.sh` to build and run the optimized windowless benchmark on a generated 30,000-line Rust file. It measures file opening, tab switches, scrolling, edits, long jumps, cursor matching, search previews, action filtering, layout of all three search tabs, and diffs. The tab cycle measures UI work without waiting for asynchronous search results. Timings exclude onscreen painting. The default diff uses identical snapshots. Set `PE_CHANGED_DIFF=1` to compare a file with one changed line against a temporary local Git tree, including Git subprocess time. Footprint readings are in MiB for the test process. Use `/usr/bin/time -l build/performance` for peak footprint or `PE_DIFF_COUNT=10 build/performance` to check repeated comparisons.

The optional `cargo run --release --example benchmark` writes and removes a 10 GB test file. It measures the Rust reader only. Allow enough temporary disk space.

Opening a single file directly uses standalone mode, so PE never needs to enumerate its parent folder just to display the file. Open the project directory for the tree and Git commands. If typing an external path leaves a search waiting on macOS access, use Choose… to select that folder directly.
