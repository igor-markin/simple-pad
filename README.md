# SimplePad

A tiny native text editor for macOS. No settings, no plugins, no dependencies.

- Opens ordinary files. A file changes only when you press ⌘S.
- Unsaved text goes to a draft within about half a second and comes back at the next launch, even after a crash.
- Separate windows or system tabs, line numbers, find and replace.
- JSON and Markdown are highlighted by weight, slant and brightness, not by hue.
- Problems get a wavy line and an explanation at the bottom: JSON syntax errors, unclosed Markdown code blocks and links to missing files.
- ⇧⌘F formats JSON and Markdown. In Markdown it changes only spaces, blank lines and table widths.
- Asks which version to keep when another program changes an open file.

## Build

Needs macOS 27 or later on Apple silicon and Xcode 27.

```sh
./scripts/build.sh   # creates build/SimplePad.app
swift test
```

## Keys

| Key      | Action               |
| -------- | -------------------- |
| ⌘N, ⌘T   | New window, new tab  |
| ⌘F, ⌥⌘F  | Find, replace        |
| ⌘G, ⇧⌘G  | Next, previous match |
| ⇧⌘F      | Format               |
| ⌘+, ⌘-   | Text size            |

## Limits

- Files over 5 million characters open without highlighting and checks.
- Typing in a single line of about a megabyte is slow. If it is JSON, format it first.
- Drafts are stored unencrypted in `~/Library/Application Support/SimplePad/Drafts`.

## License

Code: [MIT](LICENSE). The bundled JetBrains Mono font: [SIL Open Font License 1.1](Resources/Fonts/OFL.txt).
