# Write math and diagrams

This guide shows how to write math formulas and Mermaid diagrams that MD
Preview renders, and how to fix the common cases where they do not render.

MD Preview renders math with a bundled copy of KaTeX and diagrams with a
bundled copy of Mermaid. Both work offline.

## Turn math and diagrams on or off

Both are on by default. To change them:

1. Open MD Preview and select the **Markdown** tab.
2. Under **Feature groups**, turn **Math (KaTeX)** or **Diagrams (Mermaid)** on
   or off.

The setting applies to Quick Look and the app. With **Math (KaTeX)** off, math
delimiters show as plain text. With **Diagrams (Mermaid)** off, a `mermaid`
code block shows as an ordinary code block.

## Write inline math

Wrap the formula in single dollar signs:

```markdown
The energy is $E = mc^2$.
```

You can also use `\(` and `\)`:

```markdown
The energy is \(E = mc^2\).
```

## Write display math

Use double dollar signs, either on one line or around several lines:

```markdown
$$\int_0^1 x^2\,dx = \tfrac{1}{3}$$

$$
\sum_{n=1}^{\infty} \frac{1}{n^2} = \frac{\pi^2}{6}
$$
```

Or use `\[` and `\]`:

```markdown
\[
a^2 + b^2 = c^2
\]
```

Or a fenced code block with the language `math`:

````markdown
```math
f(x) = \frac{1}{\sqrt{2\pi}} e^{-x^2/2}
```
````

## Choose which delimiters count as math

In the **Markdown** tab, under **Math delimiters**:

- **Inline  $ … $** and **Display  $$ … $$** are always on.
- **Inline  \( … \)**, **Display  \[ … \]**, and **Fenced  ```math** can be
  turned off, for example if your documents use those sequences for something
  else.

The delimiter switches are unavailable while **Math (KaTeX)** is off.

## Keep dollar amounts from turning into math

MD Preview does not treat a `$` as the start of inline math when:

- a digit follows it, as in `$5` or `$10`;
- a space or the end of the line follows it;
- it is escaped as `\$`;
- no closing `$` follows on the same line within 1,000 characters.

If the next `$` on the line has a space before it, the first `$` is not treated
as the start of math.

So `It costs $5 and $10.` stays as text. Write `\$` when you need a literal
dollar sign that the rules above would otherwise treat as math.

## Fix inline math that does not render

| You wrote | Why it stays text | Write instead |
|---|---|---|
| `$2x + 1$` | A digit follows the opening `$`. | `\(2x + 1\)` or `${2x + 1}$` |
| `$ x $` | A space follows the opening `$`. | `$x$` |
| `$x $` | A space comes before the closing `$`. | `$x$` |
| A formula that spans two lines with `$` | Inline math cannot cross a line break. | Display math with `$$` |

If KaTeX cannot parse a formula, it shows the TeX source in red. Hold the
pointer over the red text to see the error message.

## Things to know about math

- Each formula is rendered on its own. A macro you define with `\newcommand`
  or `\def` in one formula is not available in another.
- Commands that add links or load external content, such as `\href` and
  `\includegraphics`, are not allowed. They appear as red command names.
- A formula longer than 10,000 characters is not rendered. MD Preview shows its
  first 120 characters followed by `…`, in the error style.
- A display block that is not closed within 1,000 lines or 50,000 characters is
  treated as ordinary text.

## Draw a diagram

Write a fenced code block with the language `mermaid`:

````markdown
```mermaid
flowchart LR
  A[Start] --> B{OK?}
  B -->|yes| C[Done]
  B -->|no| A
```
````

Any diagram type supported by the bundled Mermaid 11 works. Diagrams follow the
macOS appearance: they use Mermaid's `dark` theme in dark mode and its
`default` theme in light mode.

Mermaid runs with its `strict` security level, so click handlers and links
inside diagrams do not work.

## Limits for diagrams

- At most 50 diagrams per document are drawn.
- A diagram with more than 20,000 characters of source is not drawn.

Diagrams over either limit appear as ordinary code blocks.

## Check math and diagrams in exports

| Format | Math | Diagrams |
|---|---|---|
| HTML | Rendered; KaTeX fonts are embedded. | Embedded as SVG. Labels that Mermaid draws as HTML, including flowchart node and edge text, are removed. |
| PDF | Rendered | Rendered |
| Word, OpenDocument | TeX source | Diagram source text |

See [Export a document](export-a-document.md).

## Related

- [Markdown syntax reference](../reference/markdown-syntax.md)
- [Settings reference](../reference/settings.md)
- [Limits and security controls](../reference/limits-and-security-controls.md)
- [Rendering pipeline](../explanation/rendering-pipeline.md)
