# For AI coding tools

labellink prints on label printers from a Mac. Read [CONTRIBUTING.md](CONTRIBUTING.md) for the layout and tests. To add a printer, follow [docs/NEW-PRINTER.md](docs/NEW-PRINTER.md).

- **Printing uses someone's tape.** Ask before each print. `preview`, `probe` and `status` are free.
- **You can't see the tape.** Ask for a photo and compare it with the preview before saying it works.
- **Only send printer commands documented in [docs/PROTOCOL.md](docs/PROTOCOL.md)** or in a cited source for that model. Unknown ones could change settings or firmware.
- **Only the app may use Bluetooth.** macOS stops other programs that try. Go through the `labellink` command line tool, which starts the app.
- **After `./install.sh`, macOS may ask for Bluetooth access again.** Commands wait until the person clicks Allow.
- **The window is for people who have never used a label printer.** Show, don't explain: pictures and one-word buttons, not sentences.
- Mark facts in the docs as checked only when they were seen on a real printer.
- Before a pull request: `swift test` and `python3 Tests/smoke.py`. Neither needs a printer.
