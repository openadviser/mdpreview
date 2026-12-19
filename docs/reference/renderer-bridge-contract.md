# Renderer bridge contract

The app and the Quick Look extension host the same web renderer in a `WKWebView`. They talk to it through a JSON contract with schema version **2**.

| Side | File | Role |
|---|---|---|
| TypeScript | `shared/src/bridge/host-contract.ts` | Source of truth. Edited by hand. |
| Swift | `apple/Shared/BridgeContract.swift` | Generated. Not edited by hand. |
| Field manifest | `apple/contract-fields.generated.json` | Generated list of field names per type and message. |

For how the pieces fit together, see [Architecture](../explanation/architecture.md) and [Rendering pipeline](../explanation/rendering-pipeline.md). For block editing, see [Editing model](../explanation/editing-model.md).

## Transport

| Direction | Mechanism |
|---|---|
| Native to web | `callAsyncJavaScript` calls methods on `window.mdpreview` (the [`MdPreviewApi`](#web-api-windowmdpreview)). Arguments are passed as JSON values. |
| Web to native | The page calls methods on `window.host` (the [`HostShim`](#host-shim-windowhost)), which posts a JSON message to `webkit.messageHandlers.mdHost`. Every message has a `type` field. |

The Swift host also injects its own `window.host` at document start, so the shim exists before the page scripts run.

## Generation

```sh
node scripts/gen-contract.mjs
```

The generator:

1. Reads `SCHEMA_VERSION` from `host-contract.ts`.
2. Extracts the field names of each contract interface.
3. Compares them with the field lists the Swift mirror is written against. Any missing or extra field stops the generator with exit status 1 and nothing is written.
4. Writes `apple/Shared/BridgeContract.swift` and `apple/contract-fields.generated.json`.

Two checks keep the sides in step:

| Check | Where | Fails when |
|---|---|---|
| **Contract drift guard (Swift mirror == TS contract)** | CI | Running the generator changes either generated file. Message: `Generated bridge contract is stale. Run 'node scripts/gen-contract.mjs' and commit the result.` |
| `ContractTests` | Xcode test target | The Swift types encode or decode keys, enum values, or a schema version that differ from the contract. An unknown message `type` must fail to decode. |

Change `SCHEMA_VERSION` for any change that breaks the shape of a type or message below. Adding a method to `MdPreviewApi` does not change the schema version.

## Enumerations

| TypeScript type | Swift type | Values |
|---|---|---|
| `Appearance` | `Appearance` | `light`, `dark` |
| `Interaction` | `Interaction` | `reading`, `editing` |
| `Surface` | `Surface` | `rendered`, `source` |
| `FrontmatterMode` | `FrontmatterMode` | `table`, `raw`, `hidden` |
| `FlavorPreset` | `FlavorPreset` | `smart-superset`, `github-like`, `commonmark-strict` |
| `LogMessage['level']` | `LogLevel` | `debug`, `info`, `warn`, `error` |

## Types

### ViewState

| Field | Type |
|---|---|
| `interaction` | `Interaction` |
| `surface` | `Surface` |

### HostCapabilities

| Field | Type | Meaning |
|---|---|---|
| `editing` | boolean | The host can apply edits. Required for an `editing` view. |
| `export` | boolean | The host can export. |
| `webToolbar` | boolean | The page shows its own toolbar with **Rendered**, **Source**, and **Open in MD Preview**. |

Values sent by each host:

| Host | `editing` | `export` | `webToolbar` |
|---|---|---|---|
| App document window | `true` | `true` | `false` |
| Quick Look extension | `false` | `false` | `true` |
| Settings live preview, Self-Test | `false` | `false` | `false` |

### FlavorProfile

| Field | Type |
|---|---|
| `gfm` | boolean |
| `obsidian` | boolean |
| `math` | boolean |
| `mermaid` | boolean |
| `preset` | `FlavorPreset` |

### ThemeSpec

| Field | Type | Rule |
|---|---|---|
| `id` | string | Matches `^[a-z0-9-]{1,64}$`. Loads `themes/<id>.css`. |
| `customCss` | string | Injected after the theme. |

### RenderSettings

| Field | Type | Rule |
|---|---|---|
| `frontmatter` | `FrontmatterMode` | |
| `mathDelimiters` | string[] | Each entry is one of `$`, `$$`, `\(`, `\[`, ` ```math `. |

### RenderStats

| Field | Type |
|---|---|
| `renderMs` | number |
| `bytes` | number |
| `truncated` | boolean |
| `mathCount` | number |
| `mermaidCount` | number |

### RenderResult

| Field | Type |
|---|---|
| `html` | string |
| `sourceHtml` | string |
| `needsMermaid` | boolean |
| `mermaidTheme` | string |
| `properties` | object (arbitrary JSON) |
| `stats` | `RenderStats` |
| `assetRefs` | string[] |

### RenderRequest

| Field | Type | Rule |
|---|---|---|
| `schemaVersion` | number | Must equal `2`. |
| `markdown` | string, optional | Required when `preRendered` is `null`, and for every `editing` view. |
| `preRendered` | `RenderResult` or `null` | Always present. Current hosts send `null`. |
| `inputTruncated` | boolean | The host truncated the file before sending it. |
| `view` | `ViewState` | |
| `capabilities` | `HostCapabilities` | |
| `documentRevision` | number | Non-negative safe integer. |
| `appearance` | `Appearance` | |
| `flavorProfile` | `FlavorProfile` | |
| `theme` | `ThemeSpec` | |
| `settings` | `RenderSettings` | |
| `mermaidTheme` | string | |
| `renderToken` | string | Matches `^[a-z0-9-]{16,128}$`. Used in `mdpreview-asset://<renderToken>/…` image URLs. |
| `assetMap` | object of string to string | Current hosts send `{}`. |

## Messages from web to native

| `type` | Fields | Sent when |
|---|---|---|
| `ready` | `schemaVersion: number` | The page's DOM has loaded and `window.mdpreview` exists. |
| `rendered` | `height: number`, `hasMermaid: boolean`, `durationMs: number` | A render finished, including a fallback render. |
| `error` | `stage: string`, `message: string` | A step failed. See [Error stages](#error-stages). |
| `openURL` | `url: string` | A permitted link was activated. |
| `modeChanged` | `view: ViewState` | The page's toolbar changed the view. |
| `editApplied` | `editId: string`, `renderToken: string`, `documentRevision: number`, `startLine: number`, `endLine: number`, `text: string` | A block edit was committed. |
| `editBlockStarted` | `start: number`, `end: number` | A block editor opened. |
| `editBlockCancelled` | none | A block editor closed without a change. |
| `requestOpenInApp` | none | **Open in MD Preview** was clicked. |
| `log` | `level: LogLevel`, `message: string` | Diagnostic output. |

Line numbers in `editApplied`, `editBlockStarted`, and `beginBlockEdit` are 0-based and end-exclusive. They count lines of the whole file, frontmatter included. `text` replaces lines `startLine` up to, but not including, `endLine`.

## Web API (`window.mdpreview`)

| Method | Returns | Action |
|---|---|---|
| `renderDocument(req: RenderRequest)` | nothing | Validate the request and render it. |
| `setMode(view: ViewState)` | nothing | Switch interaction and surface without a full re-render. The source pane is refreshed first if it is out of date. |
| `setAppearance(a: Appearance)` | nothing | Switch light or dark styling. Mermaid diagrams are drawn again with the matching theme. |
| `applyTheme(theme: ThemeSpec)` | nothing | Replace the theme stylesheet and custom CSS. |
| `applyDocumentText(markdown: string, documentRevision: number, view: ViewState)` | nothing | Replace the document text and re-render with the last request's other settings. `documentRevision` becomes the current revision. |
| `beginBlockEdit(start: number, end: number)` | nothing | Open the block editor for lines `start` to `end`. |
| `prepareExportHTML(opts: { includeSourceAttrs?: boolean })` | `Promise<string>` | Wait for Mermaid and fonts, then return the rendered document's HTML for export. |
| `settleEdits()` | `Promise<SettleEditsResult>` | Commit an open block edit that has changes, or cancel one that has none, and report the result. |
| `notifyEditOutcome(editId: string, outcome)` | nothing | Tell the page how the host handled an `editApplied` message. `outcome` is `applied`, `rejected`, `duplicate`, or `failed`. Used only for status text. |

`SettleEditsResult`:

| `status` | Other fields | Meaning |
|---|---|---|
| `idle` | none | No block edit was open or in progress. |
| `cancelled` | none | An open edit had no changes and was closed. |
| `posted` | `editId` | An open edit was committed and `editApplied` was sent. |
| `pending` | `editId`, `phase: 'committing' \| 'applying'` | An edit is still being committed or applied. |

How the app uses the result before an explicit **Save…** or **Duplicate**:

| Result | The command |
|---|---|
| `idle` or `cancelled` | Proceeds at once. |
| `posted`, or `pending` in either phase | Waits up to 1.5 seconds for the host's verdict on `editId`. `applied` or `duplicate` proceeds; `rejected` or `failed` fails the command. No verdict in time fails the command. |
| Not a well-formed result | Proceeds, as when no editor is loaded. |
| The call fails because the web content process ended or the web view was invalidated | Proceeds, as when no editor is loaded. |
| The call fails for any other reason | Fails the command without writing or copying. |

## Host shim (`window.host`)

| Method | Message posted |
|---|---|
| `notifyReady(msg)` | `ready` |
| `notifyRendered(msg)` | `rendered` |
| `notifyError(msg)` | `error` |
| `openExternal(url)` | `openURL`, only for `http:`, `https:`, or `mailto:` URLs without control characters. Other URLs are dropped. |
| `notifyModeChanged(view)` | `modeChanged` |
| `notifyEditApplied(msg)` | `editApplied` |
| `notifyEditBlockStarted(start, end)` | `editBlockStarted` |
| `notifyEditBlockCancelled()` | `editBlockCancelled` |
| `requestOpenInApp()` | `requestOpenInApp` |
| `log(level, message)` | `log` |

## Validation and fallback

`renderDocument` checks the request in this order. The first failure stops the render.

| Check | `stage` | `message` |
|---|---|---|
| `schemaVersion` is `2` | `schema` | `unsupported schemaVersion: <value>` |
| Request is an object | `validate` | `request is not an object` |
| `view` | `validate` | `invalid view` |
| `capabilities` | `validate` | `invalid capabilities` |
| `documentRevision` | `validate` | `invalid documentRevision` |
| `inputTruncated` | `validate` | `invalid inputTruncated` |
| `appearance` | `validate` | `invalid appearance: <value>` |
| `flavorProfile` | `validate` | `invalid flavorProfile` |
| `theme` | `validate` | `invalid theme` |
| `renderToken` | `validate` | `invalid renderToken` |
| `settings` | `validate` | `invalid settings` |
| `assetMap` | `validate` | `invalid assetMap` |
| `preRendered` | `validate` | `invalid preRendered` |
| `markdown` present when `preRendered` is `null` | `validate` | `missing markdown` |
| `editing` view needs `capabilities.editing` | `validate` | `editing view without editing capability` |
| `editing` view with `preRendered` | `validate` | `editing view does not support preRendered` |
| `editing` view needs `markdown` | `validate` | `editing view requires markdown` |

On any failure, and when rendering throws, the page shows the `markdown` text as plain text and posts both `error` and `rendered`.

### Error stages

| `stage` | Origin |
|---|---|
| `init` | The page is missing its root element. |
| `schema` | Schema version mismatch. |
| `validate` | Request validation failed. |
| `render` | The renderer threw. |
| `applyDocumentText` | `applyDocumentText` received invalid arguments. |
| `beginBlockEdit` | `beginBlockEdit` received an invalid range, an edit could not start, or no editable block has exactly that range. |
| `callAsyncJavaScript` | A Swift call into the page failed. Reported by the Swift host to its delegate, not posted by the page. |
| `encode` | The Swift host could not encode a request as JSON. Reported by the Swift host to its delegate, not posted by the page. |
