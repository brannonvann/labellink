# Describing labels in JSON

Used by `labellink print --file job.json`, templates, and the MCP tools. All lengths are in millimetres.

```json
{
  "design": {
    "elements": [
      { "type": "qr", "data": "https://example.com/{{code}}" },
      { "type": "stack", "align": "left", "elements": [
        { "type": "text", "text": "{{name}}", "bold": true, "weight": 2 },
        { "type": "text", "text": "{{note}}" }
      ] }
    ],
    "border": "rounded"
  },
  "rows": [
    { "code": "42", "name": "M4 bolts", "note": "stainless, 20 mm" },
    { "code": "43", "name": "M4 nuts", "note": "" }
  ],
  "cut": "each"
}
```

## A job

Give the labels in **one** of these ways:

| Field | Meaning |
| --- | --- |
| `texts` | list of strings, one plain label each |
| `labels` | list of labels (below) |
| `range` | a set in short form: `Bin 1-20`, `A1-C4`, `Shelf A-F`, `Mon-Fri`, `Jan-Dec` |
| `file` | path of an Excel, CSV or text file on this Mac; a list gives one label per line |
| `kept` | the name of labels kept in the app |
| `template` or `design` | the name of a saved template or a ready-made design (such as `Numbered` or `Bin`), or a label with `{{field}}` placeholders, filled from one of `rows` (list of objects), `csv` (text with a header line) or `sequence` (`{"start": "001", "count": 10, "step": 1}`, fills `{{n}}`), `range` (each entry fills every field) or `file` (columns fill the fields with their names) |

A blank value leaves that part out of its label. A missing one stops the job before anything prints.

Options: `shape` and `cable_mm` for every label that doesn't set its own (a row can have a `cable_mm` value too), `copies` (of the whole set), `cut` (`each`, `strip` for one strip with dashed lines to cut by hand, `end` for one strip cut once, or `none`), `density` (-5 to 5), `tape_mm` (refuse to print on any other tape), `hold` (keep the last label in the printer for the next print), `lead` (the blank before a new print: `even` ends on the first label, only on its `right`, or `cut` off). A job can hold 200 labels.

## A label

| Field | Default | Meaning |
| --- | --- | --- |
| `elements` | | parts, laid out left to right |
| `length_mm` | as needed | exact length; text shrinks to fit |
| `min_length_mm` | 20 | shortest length; 3 in a strip |
| `margin_mm`, `gap_mm` | 2, 2 | blank ends, and space between parts |
| `align` | `center` | `left`, `center` or `right`, when there's room to spare |
| `border` | `none` | `line`, `thick`, `rounded`, `double` |
| `inverted`, `mirror`, `rotate180` | false | white on black, mirror image, upside down |
| `shape` | flat | `flag` loops round a cable and sticks to itself, with the content on both halves; `wrap` lies flat round a cable, for tight spots; `tab` folds over the edge of a page or folder. Flags and tabs fold at the solid line |
| `cable_mm` | 6 | thickness of the cable for a flag or wrap: phone charger about 4, network cable 6, power cord 8, extension cord 10 |
| `flag_wrap_mm` | | exact gap in a flag, instead of `cable_mm` |
| `copies` | 1 | copies of this label |

## Elements

| `type` | Fields |
| --- | --- |
| `text` | `text` (`\n` for a new line), `font`, `bold`, `italic`, `underline`, `size_mm` (line height; fills the tape without it), `align`, `inverted`, `rotate` |
| `qr` | `data`, `correction` (`L`, `M`, `Q`, `H`) |
| `barcode` | `data`, `symbology` (`code128`, `code39`, `ean13`, `ean8`, `upca`, `itf`, `pdf417`, `aztec`), `show_text`, `module_dots` (narrowest bar, default 2) |
| `image` | `path` or `image_base64`, `dither` (for photos), `inverted`, `rotate` |
| `space` | `mm` |
| `line` | a vertical line |
| `row`, `stack` | `elements` side by side, or on top of each other; `align` in a stack |

Inside a `stack`, `weight` sets an element's share of the height.
