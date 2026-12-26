# MacWinExplorer

Explorer for Mac: a native macOS (AppKit) file manager that looks and behaves like the Windows 11 File Explorer,
with TortoiseGit-style Git integration.

## Download

Get `MacWinExplorer-x.y.z.zip` from [Releases](https://github.com/LocalJoost/MacWinExplorer/releases),
unzip it and drag **Explorer** to your Applications folder. Requires macOS 14 or later; runs on Apple silicon and Intel.

The app is not notarized by Apple, so the first time you open it macOS says it cannot verify it.
Click **Done**, then open **System Settings ▸ Privacy & Security**, scroll down and click **Open Anyway** next to
"Explorer was blocked". You only have to do this once.

## Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`). Build & install to `~/Applications/Explorer.app`:

    ./scripts/build-app.sh

Make a release zip (universal, Apple silicon + Intel): `./scripts/make-release.sh 1.0.0`

## Windows behaviour
- Tabs (Ctrl+T / Ctrl+W / Ctrl+Tab), Windows-style caption buttons, breadcrumb address bar
  (click to type a path; `cmd`, `terminal`, `code` also work), search box (wildcards ok).
- Command bar: New, Cut/Copy/Paste/Rename/Share/Delete, Sort, View, Filter, “…”, Details pane.
- Views: Extra large / Large / Medium / Small icons, List, Details, Tiles (Ctrl+Shift+1..7).
- Navigation pane with Quick access pins, This PC (with inline eject for removable/external drives),
  and Recycle Bin (unified Trash with Restore, Empty Recycle Bin, and drag-to-trash); Home with Recent files;
  This PC with drive bars and right-click Eject.
- Preview pane (Alt+P), Details pane (Alt+Shift+P), Properties (Alt+Enter).
- Keys: F2 rename, F5 refresh, F3/Ctrl+E/Ctrl+F search, F4/Alt+D/Ctrl+L address, Alt+←/→/↑,
  Backspace = back, Delete (fn+⌫ or ⌘⌫) = Trash, Shift+Delete (or right-click Delete permanently) = permanent,
  Shift+⌘⌫ = Empty Recycle Bin, Ctrl+Shift+N new folder, Ctrl+Shift+C copy as path, Ctrl+Z/Y undo/redo.
  Ctrl and ⌘ both work.
- Copy/move conflict prompt (Replace / Skip / Keep both), “ - Copy” names, undo for file operations.

## TortoiseGit integration
- Overlay icons: normal, modified, added, deleted, conflicted, unversioned, ignored
  (folders aggregate; repos inside a non-repo folder get an overlay too). Live via FSEvents.
- Context menu: Git Sync, Git Commit -> "branch", TortoiseGit ▸ Pull, Fetch, Push, Diff,
  Diff with previous version, Show log (with graph), Reflog, Check for modifications,
  Stash save/pop/list, Resolve, Revert, Clean up, Switch/Checkout, Merge, Create Branch/Tag, Blame,
  Add, Delete, Rename, Add to ignore list, Settings. Outside a repo: Git Clone, Create repository here.
- Progress dialog streams git output; credentials/SSH passphrases are asked via a dialog (askpass).

## License

MIT, see [LICENSE](LICENSE).
