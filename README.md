# labellink

**Print on an Epson LabelWorks LW-600P from your Mac, over Bluetooth: many labels at once, with a live preview, and an MCP server so AI can make labels for you.**

![labellink window](docs/window.png)

- **No cable, no phone.** Epson's Mac software needs USB for this printer. labellink talks to it over Bluetooth.
- **Start from a picture.** Bins, cables, folders, Wi-Fi codes, food dates and more. What you printed lately is one click away.
- **Work on the tape.** Click a part of the label to change it, drag it to move it, drop a picture on it.
- **Many labels in one go.** Type `Bin 1-20` and get twenty. Or paste a list, or open a CSV. Every line becomes a label and they print as one job.
- **One design, many labels.** Each part of a design can be different on every label or the same on all. Save designs to use again.
- **What you see is what comes out.** The preview is the whole piece of tape, blank ends included.
- **More than text.** QR codes, eight barcode types, pictures, emoji, borders, sideways text, white on black, mirrored text and cable flags.
- **For AI and scripts.** An MCP server for Claude, ChatGPT and others, plus a command line tool.

Everything stays on your computer. No account and no cloud.

## Quick start

You need macOS 14 or newer and Apple's developer tools (`xcode-select --install`).

```sh
git clone https://github.com/brannonvann/labellink && cd labellink
./install.sh
```

1. Turn the printer on, with its Bluetooth on.
2. Open **labellink** from Applications. The first time, click **Allow** when macOS asks about Bluetooth.
3. Type a label and press **Print**.

You don't need to pair the printer first. The tape width is read from the cartridge. The app also has a menu bar icon, and prints from the command line or AI don't open its window.

To make labels from text in another app, select it, right-click and choose **Services → Make Labels**. Each line becomes a label.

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
labellink print "eth0" --flag 20                         # cable flag, 20 mm around the cable
labellink preview "Kitchen" -o kitchen.png               # look first, uses no tape
```

`labellink help` lists everything. For full control, describe the job in JSON and use `--file`: see [docs/LABELS.md](docs/LABELS.md).

## Use it with AI (MCP)

Open the app once first, so macOS can ask about Bluetooth. After that the MCP server starts the app by itself.

- **Claude Code:** `claude mcp add labellink -- /Applications/labellink.app/Contents/Helpers/labellink mcp`
- **Claude Desktop:** in Settings → Developer → Edit config, add this:

  ```json
  { "mcpServers": { "labellink": { "command": "/Applications/labellink.app/Contents/Helpers/labellink", "args": ["mcp"] } } }
  ```

- **Other clients that run local MCP servers:** the same command, with `mcp` as its argument.
- **ChatGPT:** it can't start programs on your Mac, so it needs OpenAI's [Secure MCP Tunnel](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels). Point its `tunnel-client` at the same command, then pick **Tunnel** when you [add a custom MCP server](https://developers.openai.com/api/docs/guides/developer-mode). Your ChatGPT plan or workspace must allow custom MCP servers. This route hasn't been tried yet.
- **Clients that need a URL:** `labellink mcp --http` serves `http://127.0.0.1:8765/mcp`. It only listens on your Mac and needs the token it saves for you.

| Tool | What it does |
| --- | --- |
| `printer_status` | ready or busy, errors, loaded tape width |
| `preview_labels` | a picture of exactly what would print, with lengths |
| `print_labels` | prints texts, designed labels, or a template filled from rows, CSV or numbers |
| `print_job`, `cancel_print` | follow or stop a job |
| `feed_tape` | feed, with or without a cut |
| `list_templates`, `save_template`, `delete_template` | saved designs |

## Troubleshooting

| Problem | Fix |
| --- | --- |
| "Can't reach LW-600P" | Turn the printer on (it switches itself off). Close the Epson app on your phone: the printer talks to one device at a time. |
| macOS never asked about Bluetooth, or you clicked Don't Allow | System Settings → Privacy & Security → Bluetooth: switch on **labellink**. |
| macOS asks again after an update | The app is signed for your Mac only, so a rebuilt copy counts as new. |
| A print failed part way | labellink never reprints by itself. Check which labels came out first. |

## Which printers

Made for and tested on the **LW-600P** with 12 mm tape. Other widths (6, 9, 18 and 24 mm) use Epson's published dot counts but haven't been tried. Several other LabelWorks models speak a similar language; with one of them you can help: see below.

### Have another printer? Add it

You don't need to know Bluetooth, and an AI coding tool can do most of it. Clone this repository, run `./install.sh`, turn your printer on, and follow [docs/NEW-PRINTER.md](docs/NEW-PRINTER.md). It has a prompt to paste into your AI tool, a check that prints nothing, and how to send your fix back so everyone with that printer gets it.

## Credits

The printer's language was worked out by others first. Thank you to [tyalie/RE-epson-label-printer](https://github.com/tyalie/RE-epson-label-printer), [FelixKawala/lwprint](https://github.com/FelixKawala/lwprint), [oxplot/nospero](https://github.com/oxplot/nospero), [cat-people-82/Epson_LW-600P](https://github.com/cat-people-82/Epson_LW-600P) and [eoleedi/ha-epson-labelworks](https://github.com/eoleedi/ha-epson-labelworks). labellink's code is its own.

MIT license. Not affiliated with Epson. LabelWorks is a trademark of Seiko Epson.
