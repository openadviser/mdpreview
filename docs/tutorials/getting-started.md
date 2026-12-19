# Getting started with MD Preview

> **Before the first release:** Neither the DMG nor the Homebrew cask is
> available yet. [Build from source](../how-to/build-from-source.md) and follow
> the [local signing guide](../how-to/sign-and-install-a-local-build.md) instead.
> After installing the local build, continue with enabling Quick Look below.

In this tutorial you install MD Preview, turn on its Quick Look extension, and
preview your first Markdown file from Finder. At the end you open the same file
in the MD Preview app.

It takes about ten minutes.

## What you need

- A Mac running macOS 13 (Ventura) or later.
- An administrator account, so you can install apps in `/Applications`.
- [Homebrew](https://brew.sh), if you want to install with the `brew` command.
  You can download the app instead.

## Step 1: Install MD Preview

Open **Terminal** and run:

```sh
brew tap openadviser/mdpreview
brew trust --cask openadviser/mdpreview/mdpreview
brew install --cask openadviser/mdpreview/mdpreview
```

Homebrew puts **MD Preview** in your `/Applications` folder.

If you do not use Homebrew, download `mdpreview-<version>.dmg` from the
[GitHub Releases page](https://github.com/openadviser/mdpreview/releases),
open it, and drag **MD Preview** onto **Applications**.

## Step 2: Launch the app once

Open **MD Preview** from your `/Applications` folder or from Spotlight.

The first launch registers the Quick Look extension with macOS. The app opens a
window named **MD Preview**, and a sheet titled **Enable MD Preview** appears on
top of it.

The sheet has three numbered steps. The first one, **MD Preview is installed**,
is already done.

> If you closed this sheet earlier with **Done** or **Run Self-Test**, it does not
> appear again on its own.
> Open it from the **General** tab: click **Show Enable / Onboarding Guide…**.

## Step 3: Turn on the Quick Look extension

Look at the status line at the top of the sheet. If it already reads
**Enabled**, with a green check mark, click **Done** and go to Step 4.
Otherwise, turn the extension on:

1. In the sheet, under **Turn on the Quick Look extension**, click
   **Open Quick Look Settings**.

   System Settings opens. If the button does not open the right pane, go there
   yourself. The location depends on your macOS version:
   - macOS 15 Sequoia and later: **System Settings › General › Login Items &
     Extensions › Quick Look**.
   - macOS 13 Ventura and 14 Sonoma: **System Settings › Privacy & Security ›
     Extensions › Quick Look**.

2. Find **MD Preview** in the list. If its switch is off, turn it on.

3. Go back to MD Preview and click **Check Again** at the top of the sheet.

The status line now reads **Enabled**, with a green check mark.

Click **Done** to close the sheet. Leave the app open.

## Step 4: Create a Markdown file to preview

You need a Markdown file to look at. Create one in a new folder in your home
folder. In Terminal, run these commands:

````sh
mkdir -p ~/mdpreview-tutorial
cat > ~/mdpreview-tutorial/welcome.md <<'EOF'
# Welcome to MD Preview

This file is a **Markdown** document. Quick Look shows it *rendered*.

## A short list

- Headings, **bold**, and *italic* text
- Tables and task lists
- Code, math, and diagrams

## Tasks

- [x] Install MD Preview
- [x] Turn on the Quick Look extension
- [ ] Preview this file

## A table

| Feature | Shown as |
|---|---|
| Table | Grid |
| Code | Highlighted |

## Code

```swift
let greeting = "Hello, Markdown"
print(greeting)
```

## Math

The area of a circle is $A = \pi r^2$.

## A callout

> [!tip] Try this
> Click **Source** at the top of the preview.

## A diagram

```mermaid
flowchart LR
  A[Markdown file] --> B[Quick Look]
```
EOF
open ~/mdpreview-tutorial
````

A Finder window opens on the `mdpreview-tutorial` folder. It contains one file,
`welcome.md`.

## Step 5: Preview the file with Quick Look

1. In Finder, click `welcome.md` once to select it.
2. Press the **Space** bar.

The Quick Look window opens and shows the document rendered:

- The headings are large and bold.
- The task list shows check boxes. Two of them are checked.
- The table is drawn as a grid.
- The Swift code is colored.
- The formula `A = πr²` is typeset as math.
- The callout is a box titled **Try this**.
- The diagram at the bottom shows two boxes joined by an arrow.

At the top of the preview there is a small toolbar with three buttons:
**Rendered**, **Source**, and **Open in MD Preview**.

## Step 6: Switch between rendered and source views

1. Click **Source** in the preview toolbar.

   The preview now shows the Markdown text of the file, with syntax coloring.
   You can see the `#` signs before the headings and the `|` characters of the
   table. You cannot edit the file here: Quick Look is read-only.

2. Click **Rendered**.

   The formatted document comes back.

Quick Look remembers the view you chose last and uses it for the next preview.
You switched back to **Rendered**, so your next preview opens rendered.

## Step 7: Open the file in the MD Preview app

The app lets you edit and export the file you are looking at.

1. Click **Open in MD Preview** in the preview toolbar.

   MD Preview comes to the front and opens `welcome.md` in a document window.

2. If a line appears at the top of the preview instead, reading
   **To edit, open the file with MD Preview (right-click → Open With)**, macOS
   did not let Quick Look open the app. Open the file from Finder:
   1. Press **Space** to close Quick Look.
   2. Right-click (or Control-click) `welcome.md`.
   3. Choose **Open With › MD Preview**.

The document window shows the same rendered document. Above it are two
controls: **Reading** | **Edit** on the left and **Rendered** | **Source** on
the right. The window opens in **Reading** mode, so nothing changes if you click
the text.

Click **Source** in the window. The app shows the Markdown text, as Quick Look
did. Click **Rendered** to go back.

Close the document window with **File › Close** (⌘W). The file is unchanged.

## What you did

- You installed MD Preview and turned on its Quick Look extension.
- You previewed a Markdown file with tables, code, math, a callout, and a
  diagram by pressing **Space** in Finder.
- You switched between the **Rendered** and **Source** views.
- You opened the file in the MD Preview app.

Keep the `~/mdpreview-tutorial` folder. The next tutorial uses it.

## Next steps

- Continue with [Edit and export your first document](edit-and-export-your-first-document.md).
- If a preview shows plain text, or MD Preview is missing from the Quick Look
  settings, see [Troubleshoot Quick Look](../how-to/troubleshoot-quick-look.md).
- To change the theme or add your own CSS, see
  [Customize the appearance](../how-to/customize-appearance.md).
- For all the Markdown that MD Preview renders, see the
  [Markdown syntax reference](../reference/markdown-syntax.md).
- To learn how the extension and the app fit together, read
  [Architecture](../explanation/architecture.md).
