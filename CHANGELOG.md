# Changelog

All notable changes to labellink. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.3.0] - 2026-12-26

### Added
- Cable flags that fit the cable: pick it by picture, and each label in a set can have its own. With a fold line and a picture of the label in place.
- Flat wraps for cables in tight spots, and tabs that fold over a page or folder.
- `shape` and `cable_mm` for AI tools and in label files, `--cable` and `--shape` on the command line.
- Every set of labels is kept by itself, in a list of pictures with search, names, pins and undoable delete. Starting something new never replaces what was open.
- Earlier versions of a set, including each time it was printed.
- New, Open Recent, Save, Save As and Duplicate in the File menu. Files that were moved are found again.
- `list_labels`, `save_labels` and `kept` for AI tools, `labellink labels` and `--kept` on the command line. What they print is in the app's list too.
- Twelve more ready-made designs, such as drawers, jars, name tags, breakers, links, prices and signs. Cable labels and page tabs are shown in place.

### Changed
- Cable flags and tabs have a solid fold line, so it isn't mistaken for a line to cut.
- The ready-made designs are on the left above your labels, and start a new set. For the open set, they are under **Style**. ⌘N starts a new set; ⇧⌘N adds a label.
- Pictures on labels are copied, so labels still work when the original is moved.
- Wi-Fi labels are kept without their password.
- Both ends of a flag are always the same length, so its halves meet.

## [0.2.0] - 2026-12-23

### Added
- First version: Bluetooth printing on the Epson LW-600P, Mac app with a list of labels and live previews, templates, CSV import, command line tool, and an MCP server over standard input or local HTTP.
- Less wasted tape: the blank lead is part of the first label, with even ends by default, and the last label can wait in the printer for the next one.
- Ready-made designs and recent labels to pick by picture, symbols, and parts you can click, drag and drop on the tape.
- `Bin 1-20` becomes twenty labels, a link becomes a QR code, and **Services → Make Labels** works in any Mac app.
- `labellink probe` and `labellink use`, and a guide for adding other printers.
- A window built around the tape: type on the label itself, see the whole set as pieces, light and dark, true size.
- More sets as you type (`A1-C4`, `Shelf A-F`, `Mon-Fri`, `Jan-Dec`, pasted lists), and the next set after a numbered one.
- Import from Excel, CSV, text, and photos of lists. Text in photos is read on the Mac.
- Labels from a request in plain words, on Macs with Apple Intelligence.
- Undo and redo for everything, and unfinished labels are kept when the app closes. Wi-Fi labels are not kept.
- Symbol suggestions that match the words.
- Strips with dashed lines to cut by hand, for labels under 20 mm.
- USB as well as Bluetooth, picked by itself, and an indicator that shows the connection.
- After a print stops, pick the next label and the rest prints. A printer that is off is waited for.
- Label sets as files to save and share, with their pictures.
- Actions for Shortcuts and Siri.
- MCP and command line: sets with `range`, Excel, CSV, text and label files, and ready-made designs by name.
- A skill for AI tools in the open `SKILL.md` format.
- A clear message when macOS hasn't allowed Bluetooth, instead of waiting.
