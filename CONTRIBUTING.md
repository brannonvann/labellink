# Contributing

Thanks for helping. Keep changes small and focused; labellink has no dependencies beyond what macOS provides.

## Check your change

```sh
swift test                # layout, barcodes (read back by a scanner), protocol bytes, CSV
python3 Tests/smoke.py    # app, command line tool and MCP server together, simulated printer
```

Neither needs a printer. To try the window without one: `LABELLINK_SIMULATE=1 LABELLINK_HOME=/tmp/labellink .build/debug/LabelLinkApp`. Say in your pull request whether you also printed on real tape, and on which model and width.

## Add a printer

See [docs/NEW-PRINTER.md](docs/NEW-PRINTER.md).

## Layout

| Where | What's in it |
| --- | --- |
| `Sources/LabelCore` | printer bytes, label format, drawing, barcodes, CSV, templates, kept labels, the socket. No Bluetooth. |
| `Sources/LabelLinkApp` | the Mac app: Bluetooth, print queue, window |
| `Sources/labellink` | command line tool and MCP server |

A job's `raw_cut` field (four bytes) replaces the cutter setting. It's for finding out what the cutter does; don't rely on it.
