# LW-600P over Bluetooth

What labellink sends, and how sure we are. **Checked** means seen on a real LW-600P with 12 mm tape. The rest comes from the projects credited in the README.

## Connection (checked)

Bluetooth Classic, serial port service (RFCOMM) on channel 1. The printer pairs without a PIN when the channel opens. It reports device ID vendor `0x0430`, product `0x0211`. A second service, "Wireless iAP" on channel 2, is for iPhones and isn't used. One device can be connected at a time, so labellink connects per job.

On macOS, a process that uses Bluetooth is killed unless the app responsible for it has a Bluetooth usage text. A tool started by an AI client inherits that client as the responsible app. So only `labellink.app` touches Bluetooth. The command line tool and MCP server start it with `open` and talk to it over a Unix socket.

## Commands

`1B 7B <len> <cmd> <params> <sum> 7D`, where `len` counts from `cmd` to `7D`, and `sum` is the low byte of `cmd` plus params.

| Command | Params | Meaning |
| --- | --- | --- |
| `Q` | `00 00` | status request (checked) |
| `@` | | end of job; also sent first, to clear an earlier one (checked) |
| `{` | `00 00 53 54` | start of job (checked) |
| `C` | 4 bytes | cutter, see below |
| `D` | density + 5 | darkness, 0 to 10 (5 checked) |
| `G` | | end of job setup (checked) |
| `L` | u32 | label length in dot columns (checked) |
| `T` | u16 | margin; labellink sends 0 and includes margins in the picture (checked with 0) |
| `+` | `00` or `01` | feed, or feed and cut |

A dot column is `1B 2E 00 00 00 01 <n u16>` plus `ceil(n/8)` bytes, first dot in the highest bit. The right-hand column of the label goes first. `0C` ends a label.

One job (checked): `@ { C D G`, then for each label `L T`, its columns and `0C`, then `@`.

### Cutter

Worked out from printed tape:

| Byte | Meaning |
| --- | --- |
| 1 | `01`: feed the blank lead and cut it off as a loose piece. `00`: it stays on the first label (checked). |
| 2 | `01`: cut between labels (checked) |
| 3 | `01`: cut after the last label. With `00` the tape is still fed to the cutter, but not cut (checked). |
| 4 | `01` in every published variant except "no cut", which is all zeros |

Epson's software always sets byte 1. labellink sends `00` unless `lead` is `cut`. The printer pads a label under about 20 mm to that length, centred (seen with 10 and 14 mm labels). On the first label of a job the untrimmed lead counts towards it.

The lead is the tape between print head and cutter, about 8.5 mm measured from a photo.

### Holding the last label

`@` is what feeds the last label out to the cutter. Leave it out and the job stays open: more labels can be sent later, and each pushes out the one before (checked). While a job is open the status stays `02` (printing). The printer ends the job by itself when the Bluetooth connection drops, so labellink keeps the connection while a label is held.

## Status (checked)

64 bytes of text:

```
@BDC ST\r\nST:00;ER:00;WR:00;RV:00;TW:03;TR:00;CT:00;OP:00;EI:00;\xFF
```

`ST`: `00` idle, `01` feeding, `02` printing, `03` receiving, `04` feed finished, `05` print finished. `ER`: `00` is fine; the names of the others are in `Protocol.swift`. `TW`: `01` 6 mm, `02` 9 mm, `03` 12 mm (checked), `04` 18 mm, `05` 24 mm.

## Print head

180 dpi. Printable dots: 36 on 6 mm tape, 54 on 9, 72 on 12, 108 on 18, 128 on 24.

## Adding a printer

Start with [NEW-PRINTER.md](NEW-PRINTER.md).

Models that Epson calls "command level 1" (LW-600P, LW-C410, LW-PX400, LW-Z710) should share all of this except the Bluetooth details. Others need extra page commands, another dot pitch or another status format. Reported settings for each model are in the [lwprint notes](https://github.com/FelixKawala/lwprint/blob/HEAD/docs/PROTOCOL.md).
