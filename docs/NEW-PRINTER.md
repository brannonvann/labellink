# Add your printer

labellink knows the Epson LW-600P. If you have another label printer with Bluetooth, you can teach it yours and share the result. The likeliest to work are Epson's LW-C410, LW-PX400 and LW-Z710, which are reported to speak the same language.

## With an AI coding tool

Turn the printer on, close its phone app, and open this repository in Claude Code, Codex, Cursor or similar. Paste this:

> I have a [MODEL] label printer with [WIDTH] mm tape loaded. Add support for it to this repository. Follow docs/NEW-PRINTER.md step by step. Ask me before every print, because it uses my tape, and ask me for a photo of what came out.

## By hand

### 1. Look, without printing

```sh
./install.sh
alias labellink=/Applications/labellink.app/Contents/Helpers/labellink
labellink probe LW-C410        # part of your printer's Bluetooth name
```

Click **Allow** if macOS asks about Bluetooth. `probe` connects and asks for the printer's status. It doesn't move the tape. The report leaves out your printer's Bluetooth address, so it's safe to post.

| Report says | What it means |
| --- | --- |
| `Status: @BDC ST … TW:03` | It speaks the same language. Go to step 2. |
| `Status: not understood` with bytes | It answers in another way. `PrinterStatus.parseLast` in `Sources/LabelCore/Protocol.swift` needs to learn it. |
| `Bytes received: none` | It doesn't know the status command. It probably needs its own protocol. |
| Can't reach, or no printer found | Check that no phone is connected. Printers with only Bluetooth Low Energy or USB need a new `PrinterLink` in `Sources/LabelLinkApp/PrinterLink.swift`. |

### 2. Print one small label

```sh
labellink use LW-C410
labellink status               # does the tape width match the cartridge?
labellink preview "Test"       # no tape used
labellink print "Test"
```

Stop and turn the printer off if it grinds, feeds without stopping, or reports an error you don't recognise.

### 3. Compare it with the preview

| What you see | Where to look |
| --- | --- |
| Too long or too short | `Tape.dpi` (180 here; some models are 360) |
| Top or bottom missing, or not centred | `Tape.dots`, the printable dots for each tape width |
| Mirrored, upside down or scrambled | `LWProtocol.page` |
| Blank ends don't match the preview | `Tape.leadDots`, the distance from print head to cutter |
| Cuts in the wrong place, or not at all | `LWProtocol.cutBytes`. Try others with `"raw_cut"` in a job file. |

Those values are for the LW-600P. When yours differs, make it depend on the model, so the LW-600P keeps working. [PROTOCOL.md](PROTOCOL.md) has every byte labellink sends. Then try two labels in one job, `--hold` followed by another print, and `--cut strip`.

**Only send commands that are in PROTOCOL.md or another project's notes for your model.** Don't guess at unknown ones: some could change settings or firmware.

### 4. Send it back

1. Add the Bluetooth name to `Printers.supported` in `Sources/LabelCore/Protocol.swift`, and go back to normal with `labellink use default`.
2. Add what you learned to `docs/PROTOCOL.md`, and the model and tape widths you printed on to "Which printers" in the README.
3. Run `swift test` and `python3 Tests/smoke.py`.
4. Fork the repository, push a branch, and open a pull request with the `probe` report and a photo of the tape. With GitHub's tool: `gh repo fork --remote`, `git push -u YOUR_FORK_REMOTE HEAD`, `gh pr create`.

Got stuck, or only have a few minutes? The `probe` report alone helps. Post it as a [printer report](https://github.com/brannonvann/labellink/issues/new?template=printer.yml).
