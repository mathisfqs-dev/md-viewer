# MDViewer

A small, fast native macOS viewer for Markdown and HTML files, with a `mdv` command to open files from the terminal.

## Features

- **Markdown rendering**: headings, emphasis, strikethrough, code blocks, blockquotes, nested lists, tables, links, images. Raw HTML is escaped.
- **HTML files** (`.html`, `.htm`) open in the same viewer.
- **Mermaid diagrams**: fenced ` ```mermaid ` blocks are drawn as diagrams, offline (Mermaid is bundled). Zoom with a pinch or the hover buttons.
- **Clickable task lists**: ticking a `- [ ]` checkbox writes it back to the file. That is the only thing MDViewer ever writes, and it changes only the single character between the brackets.
- **Live reload**: the page redraws when the file changes on disk.
- **Comments**: select text and comment on it (⌘E), add a general note (⇧⌘E), then **Copy Prompt** (⇧⌘C) to get every comment with its file and line numbers, ready to paste to a coding agent. ⌘Z brings the comments back after copying.
- **Themes**: GitHub Light, GitHub Dark, Tomorrow Night Blue, or follow the system.
- Find (⌘F), zoom (⌘+ / ⌘−), back (⌘[), full screen.

## Requirements

- macOS 13 or later
- Swift toolchain: Xcode or the Command Line Tools (`xcode-select --install`)

## Build and install

```sh
git clone <this repo>
cd md_viewer
./install.sh
```

`install.sh` builds the app, copies it to `~/Applications/MDViewer.app`, makes it the default app for Markdown files, and links `mdv` into `~/bin`. If `~/bin` is not on your `PATH`, it tells you the line to add to `~/.zshrc`.

To only build, without installing: `./build.sh` (the result is in `build/MDViewer.app`).

## Usage

```sh
mdv README.md                 # open one or more files
mdv --theme dark notes.md     # set the theme: tnblue | dark | light | auto
mdv                           # just open the app
```

You can also open files from Finder or drag them onto the app.

## Project layout

| Path | Contents |
| --- | --- |
| `Sources/main.swift` | App, windows, menus, file watching, comments |
| `Sources/Markdown.swift` | Markdown → HTML renderer |
| `Sources/Mermaid.swift` | Mermaid diagram rendering and zoom |
| `Sources/CommentUI.swift` | In-page comment popover, highlights and panel |
| `Sources/Tasks.swift` | Task list checkbox toggling |
| `Resources/mermaid.min.js` | Bundled Mermaid 11.4.1 |
| `icon/` | App icon and the script that draws it |
| `mdv` | Command-line launcher |

## License

MIT, see [LICENSE](LICENSE). The bundled Mermaid library is also MIT-licensed, see [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).
