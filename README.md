# labellink

**Print on an Epson LabelWorks LW-600P from your Mac, over Bluetooth or USB: many labels at once, with a live preview, and an MCP server so AI can make labels for you.**

![labellink window](docs/window.png)

- **Cable or no cable.** labellink uses USB when the printer is plugged in and Bluetooth when it isn't. The printer in the window shows which one, and the tape inside.
- **Type on the tape.** The label in the window is the label that comes out, blank ends included. Click a part to change it, drag it to move it.
- **Sets that make themselves.** Type `Bin 1-20`, `A1-C4`, `Shelf A-F` or `Mon-Fri` and get all of them. After 110 to 115, the next set is one click away.
- **Drop anything in.** An Excel or CSV file, a text list, or a photo of a handwritten list. Put a table's columns on the label with a click.
- **Ask for labels.** On Macs with Apple Intelligence, type "my spice rack" to get a set, or "in Spanish" to change one. It runs on your Mac. Without it, everything else works the same.
- **Start from a picture.** Drawers, jars, bins, cables, folders, Wi-Fi codes, food dates, name tags, signs and more. What you printed lately is one click away.
- **Carry on after a stop.** If the tape runs out or the cover opens, click the label that comes next and the rest prints. If the printer is off, the print waits until you switch it on.
- **Share a set.** Send labels to someone as one file, pictures included.
- **Undo anything,** and find your labels where you left them.
- **More than text.** QR codes, eight barcode types, pictures, emoji, borders, sideways text, white on black and mirrored text.
- **For cables and pages.** The solid line shows where to fold; dashed lines are for scissors. Flags that loop round a cable with the plugs still on, sized by picking a cable by picture. Flat wraps for tight spots, and tabs that fold over a page.
- **For AI, Siri and scripts.** An MCP server and a skill for Claude, ChatGPT and others, actions for Shortcuts and Siri, and a command line tool.

Everything stays on your computer. No account and no cloud.

## Quick start

You need macOS 14 or newer.

1. Download **labellink.zip** from the [latest release](https://github.com/brannonvann/labellink/releases/latest), open it, and drag **labellink** to Applications.
2. Open it. macOS says it can't check the app, because labellink has no paid Apple developer account behind it. Click **Done**.
3. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** beside labellink. This allows this one app and changes nothing else. You only do it once per version.

[Apple advises](https://support.apple.com/en-us/102445) doing this only for apps you trust. If you'd rather build it yourself, which skips steps 2 and 3, install Apple's developer tools (`xcode-select --install`) and run:

```sh
git clone https://github.com/brannonvann/labellink && cd labellink
./install.sh
```

Then:

1. Turn the printer on. Plug it in, or turn on its Bluetooth.
2. Open **labellink**. If macOS asks about Bluetooth, click **Allow**.
3. Type a label and press **Print**.

You don't need to pair the printer first. The tape width is read from the cartridge. The app also has a menu bar icon, and prints from the command line or AI don't open its window.

To make labels from text in another app, select it, right-click and choose **Services → Make Labels**. Each line becomes a label. **Tab** goes to the next label, and **Return** makes a second line.

## Your labels stay

Every set is kept from the first letter you type, with nothing to save. The list on the left shows them all as pictures, newest first. Click one to carry on where you were, or a design under **New** to start another.

- Point at a set to pin or delete it. A deleted one stays under **Deleted** for 30 days. Click the name of the open set to change it.
- The clock at the top right brings back how a set was when you printed it, or before a bigger change.
- **File → Save** (⌘S) also puts a set in a file, in any folder, to share or back up. The file changes only when you save again. If it's moved, labellink still finds it; if it's deleted, the set is still in the list.
- What AI tools and shortcuts print is in the same list.

The list is stored in `~/Library/Application Support/labellink/Labels`, on your Mac only. Wi-Fi passwords are never written there, so after a restart you type the password again.

## Shortcuts and Siri

The Shortcuts app has two labellink actions: **Print Label** and **Print Label Set**. With Siri, say "Print a label with labellink" or "Print a Food label with labellink", and Siri asks what it should say. Your own shortcut can have any name you like.

## Less wasted tape

The cutter sits about 9 mm past the print head, so there is always a little blank tape before a new print. Epson's software feeds and cuts it off every time. labellink doesn't:

- **The blank is part of the first label.** By default the label gets the same blank at both ends, so it looks right as it comes out. To save a little more tape, keep the blank on the right only, or have it cut off as a loose piece (**Style → Blank ends**, or `--lead right` or `--lead cut`).
- **Labels in one job follow each other** with no blank between them.

Three buttons at the bottom of the window choose what happens to the tape:

| | |
| --- | --- |
| **Cut** | The printer cuts every label. |
| **Strip** (`--cut strip`) | One strip with dashed lines to cut with scissors. The printer can't make a cut label shorter than about 20 mm, so this is the way to make tiny ones. |
| **Hold** (`--hold`) | The last label waits in the printer, and the next print follows it with no blank between. Press **Cut** beside the waiting label to let it out. It comes out by itself after 10 minutes. Phones can't connect while a label is held. |

## Command line

The tool is inside the app. An alias makes it handy:

```sh
alias labellink=/Applications/labellink.app/Contents/Helpers/labellink
```

```sh
labellink status
labellink print "Kitchen" "Garage" "Attic"               # three labels, one job
labellink print "Box 42\nCables" --qr BOX-42 --border rounded
labellink print "Bin {{n}}" --sequence 001:20            # Bin 001 to Bin 020
labellink print "{{name}}" --qr "{{url}}" --csv boxes.csv
labellink print "eth0" --cable 6                         # flag for a cable 6 mm thick
labellink preview "Kitchen" -o kitchen.png               # look first, uses no tape
```

`labellink help` lists everything. For full control, describe the job in JSON and use `--file`: see [docs/LABELS.md](docs/LABELS.md).

## Use it with AI (MCP)

Open the app once first, so macOS can ask about Bluetooth. After that the MCP server starts the app by itself.

**1. Connect the tools**

- **Claude Code:** `claude mcp add labellink -- /Applications/labellink.app/Contents/Helpers/labellink mcp`
- **Claude Desktop:** in Settings → Developer → Edit config, add this:

  ```json
  { "mcpServers": { "labellink": { "command": "/Applications/labellink.app/Contents/Helpers/labellink", "args": ["mcp"] } } }
  ```

- **Other clients that run local MCP servers:** the same command, with `mcp` as its argument.
- **ChatGPT desktop app and Codex:** `codex mcp add labellink -- /Applications/labellink.app/Contents/Helpers/labellink mcp`. Without the `codex` command, use Settings → MCP servers → Add server in the ChatGPT app: choose STDIO and give the same command, with `mcp` as its argument. Then quit and reopen ChatGPT. The two share the setting. Tested with the Codex that comes inside the ChatGPT app: it read the printer and previewed a set.
- **ChatGPT on the web:** it can't start programs on your Mac, so it needs OpenAI's [Secure MCP Tunnel](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels). Point its `tunnel-client` at the same command, then pick **Tunnel** when you [add a custom MCP server](https://developers.openai.com/api/docs/guides/developer-mode). Your ChatGPT plan or workspace must allow custom MCP servers. This web route hasn't been tried yet.
- **Clients that need a URL:** `labellink mcp --http` serves `http://127.0.0.1:8765/mcp`. It only listens on your Mac and needs the token it saves for you.

**2. Add the skill (optional)**

The tools explain themselves. The [skill](skills/labellink/SKILL.md) adds know-how: preview first, waste no tape, designs that read well. It is one file in the open `SKILL.md` format, so it works in many AI tools.

- **Codex:** copy the `skills/labellink` folder into `~/.agents/skills/`.
- **Claude Code:** copy it into `~/.claude/skills/`. Or get the skill and the tools together with `claude plugin marketplace add brannonvann/labellink`, then `claude plugin install labellink@labellink`.
- **Claude and ChatGPT apps:** zip the folder and upload it where your plan lets you add skills.
- **Anything else:** paste the file into its instructions.

| Tool | What it does |
| --- | --- |
| `printer_status` | ready or busy, errors, loaded tape width |
| `preview_labels` | a picture of exactly what would print, with lengths |
| `print_labels` | prints texts, designed labels, a set such as `Bin 1-20`, an Excel or text file, or a template filled from rows |
| `print_job`, `cancel_print` | follow or stop a job |
| `feed_tape` | feed, with or without a cut |
| `list_labels`, `save_labels` | the sets kept in the app: find one to print again, or add one without printing |
| `list_templates`, `save_template`, `delete_template` | saved designs |

## Troubleshooting

| Problem | Fix |
| --- | --- |
| "Can't reach LW-600P" | Turn the printer on (it switches itself off), or plug it in with a USB cable. Close the Epson app on your phone: the printer talks to one device at a time. |
| macOS never asked about Bluetooth, or you clicked Don't Allow | System Settings → Privacy & Security → Bluetooth: switch on **labellink**. |
| macOS asks again after an update | The app is signed for your Mac only, so a rebuilt copy counts as new. |
| A print failed part way | labellink never reprints by itself. Look at the tape, then click the label that comes next. |

## Which printers

Made for and tested on the **LW-600P** with 12 mm tape. Other widths (6, 9, 18 and 24 mm) use Epson's published dot counts but haven't been tried. Several other LabelWorks models speak a similar language; with one of them you can help: see below.

### Have another printer? Add it

You don't need to know Bluetooth, and an AI coding tool can do most of it. Clone this repository, run `./install.sh`, turn your printer on, and follow [docs/NEW-PRINTER.md](docs/NEW-PRINTER.md). It has a prompt to paste into your AI tool, a check that prints nothing, and how to send your fix back so everyone with that printer gets it.

## Credits

The printer's language was worked out by others first. Thank you to [tyalie/RE-epson-label-printer](https://github.com/tyalie/RE-epson-label-printer), [FelixKawala/lwprint](https://github.com/FelixKawala/lwprint), [oxplot/nospero](https://github.com/oxplot/nospero), [cat-people-82/Epson_LW-600P](https://github.com/cat-people-82/Epson_LW-600P) and [eoleedi/ha-epson-labelworks](https://github.com/eoleedi/ha-epson-labelworks). labellink's code is its own.

MIT license. Not affiliated with Epson. LabelWorks is a trademark of Seiko Epson.
