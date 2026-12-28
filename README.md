# SimplePad

A tiny native text editor for macOS. No settings, no plugins, no dependencies.

- Opens ordinary files. A file changes only when you press ⌘S.
- One window: open files on the left, a centered column of text on the right. A bold name with a bar beside it is the file on the screen, ● marks unsaved text, the second line is the folder of the file.
- ✕ appears at a file under the pointer and closes it. Unsaved text is never dropped without a question. A right click on a file offers Close, Save, Reveal in Finder and Copy Path.
- Unsaved text goes to a draft within about half a second, in files over a million characters within up to five seconds. Drafts and the list of open files come back at the next launch, even after a crash.
- Line numbers, going to a line by its number, find and replace.
- File → Open Recent lists the files opened lately; the system keeps that list.
- Highlighting of JSON and Markdown is made for color-blind people: bold, italic, underlines, plates and brightness carry the meaning, blue and amber only repeat it. Contrast is at least 4.5:1.
- With the cursor next to a quote or a bracket, both ends of the pair stand on a strong plate.
- Return in a Markdown list starts the next item: `-`, `*`, `+`, `1.` and checkboxes. Return in an empty item ends the list, ⇧Return is an ordinary new line. Tab moves the item or the selected items one level deeper, ⇧Tab moves them back; numbers follow. Items under a moved item move only if they are selected too.
- `.txt` and new files count as Markdown, other files are shown as plain text.
- ⇧⌘F formats JSON and Markdown. In Markdown it changes only spaces, blank lines and table widths. Invalid JSON is left as it is.
- Asks which version to keep when another program changes an open file.

## Build

Needs macOS 27 or later on Apple silicon and Xcode 27.

```sh
git clone https://github.com/igor-markin/simple-pad.git
cd simple-pad
./scripts/build.sh   # creates build/SimplePad.app
swift test
```

## Keys

| Key     | Action               |
| ------- | -------------------- |
| ⌘N, ⌘O  | New file, open       |
| ⌘W      | Close the file       |
| ⇧⌘T     | Reopen closed file   |
| ⌃⇥, ⌃⇧⇥ | Next, previous file  |
| ⌘F, ⌥⌘F | Find, replace        |
| ⌘G, ⇧⌘G | Next, previous match |
| ⌘L      | Go to line           |
| ⇧⌘F     | Format               |
| ⇥, ⇧⇥   | Move a list item     |
| ⌘+, ⌘-  | Text size            |
| ⌘/      | All shortcuts        |

The red button only hides the window; the Dock icon brings it back.

## Limits

- Typing in a single line of about a megabyte is slow. If it is JSON, format it first.
- Drafts and the list of open files are stored unencrypted in `~/Library/Application Support/SimplePad/Drafts`.

## License

Author: [Igor Markin](https://github.com/igor-markin).

Code: [MIT](LICENSE). The bundled JetBrains Mono font: [SIL Open Font License 1.1](Resources/Fonts/OFL.txt).
