---
name: labellink
description: Design, preview and print labels on an Epson LabelWorks label printer with the labellink tools. Use when someone wants labels, tape, stickers, tags or name plates printed, such as bins, shelves, cables, spices, folders, Wi-Fi codes, food dates, barcodes, QR codes, numbered sets, or a list, spreadsheet or photo turned into labels.
---

# Printing labels with labellink

labellink prints on real tape from a Mac. The tools are `printer_status`, `preview_labels`, `print_labels`, `print_job`, `cancel_print`, `feed_tape`, `list_labels`, `save_labels`, `list_templates`, `save_template` and `delete_template`. If they aren't there but you can run commands on the Mac, the same things work with `/Applications/labellink.app/Contents/Helpers/labellink help`.

## Every time

1. **Preview, and look at the picture.** Call `preview_labels` with exactly what you plan to print. Check for cut-off words, tiny text and warnings, then show the person.
2. **Get a yes before printing**, unless they already approved this design or told you to go ahead. Say how many labels and how much tape, which the preview tells you.
3. **Print everything in one `print_labels` call.** Each separate print starts with about 9 mm of blank tape; labels in one job don't.
4. **If a print fails part way, ask what came out** before printing again. labellink never reprints by itself.

## Pick the shortest way to say it

| They want | Send |
| --- | --- |
| a few plain labels | `texts: ["Kitchen", "Garage"]` |
| a numbered or lettered set | `range: "Bin 1-20"`, also `001-020`, `A1-C4`, `Shelf A-F`, `Mon-Fri`, `Jan-Dec` |
| the same set with matching QR codes | `range` and `template: "Numbered"` |
| something common | `template` with `rows`; `list_templates` shows the ready-made designs (Drawer, Jar, Food, Bin, Cable, Cable wrap, Page tab, Folder, Wi-Fi, Link, Name tag, Breaker, Sign and more) and saved ones |
| labels from a spreadsheet or list on the Mac | `file` with its path; for a table add a `design` with `{{Column name}}` fields |
| labels from a photo or a pasted list | read it yourself, then `texts`, or `rows` with a design |
| labels they made before | `list_labels`, then `kept` with the name |
| their own look | `design` with `{{fields}}` and `rows`, or `labels` when each one differs |

To continue a set, start after the last number: after 110-115 comes `116-121`.

## Designs that read well

- Text fills the tape height, so **fewer words print larger**. One to three words is best. Put details on a second line with `\n`, or in a `stack` with a smaller part.
- Keep QR codes short. A long link makes tiny dots; the preview warns when a code may not scan.
- Use a `border`, bold text or a solid symbol such as ⚠ for things that must stand out. Emoji become dots, so symbols look sharper.
- For a cable, send `cable_mm` with its thickness: phone charger 4, network cable 6, power cord 8, extension cord 10. That makes a **flag**: it loops round the cable and sticks to itself, so the plugs can stay on. For cables of different sizes, use `template: "Cable"` and `rows` with a `cable_mm` in each. Offer two copies, one for each end.
- `shape: "wrap"` lies flat round the cable, for tight spots. It can come off a cable that bends a lot, so prefer a flag. `shape: "tab"` folds over the edge of a page or folder.
- When they'd rather look things over or finish the labels themselves, `save_labels` puts them in the app's list without printing. It never replaces other labels.
- Offer `save_template` when they'll want the same design again.

## Saving tape

- **Labels under 20 mm:** use `cut: "strip"`. The printer can't cut shorter than that, so you get one strip with dashed lines for scissors.
- **More to print in a moment:** `hold: true` keeps the last label in the printer, and the next print follows it with no blank between. Tell them it's waiting. `feed_tape` cuts it and lets it out, and it comes out by itself after 10 minutes.
- The first label has even blank ends by default. `lead: "right"` uses a little less tape.

## When something is wrong

- **Can't reach the printer:** it turns itself off, so ask them to switch it on. It talks to one device at a time, so the Epson app on a phone must be closed.
- **No answer at all, the first time:** macOS is probably asking to allow Bluetooth for labellink. Only the person can click Allow.
- **Wrong tape:** `printer_status` gives the loaded width. Set `tape_mm` when the design needs a certain width, and printing stops if other tape is loaded.
