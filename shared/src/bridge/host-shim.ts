/**
 * Portable Web -> Native shim (`window.host`). Posts typed {@link HostMessage}s to
 * the WKWebView's `webkit.messageHandlers.mdHost`. The shared bundle NEVER touches
 * `window.webkit` directly anywhere else — this file is the single platform seam for
 * Web -> Native messaging. When the host bridge is absent (e.g. unit tests, JSC) every
 * call is a safe no-op.
 */
import type {
  HostShim,
  HostMessage,
  ReadyMessage,
  RenderedMessage,
  ErrorMessage,
  EditAppliedMessage,
  LogMessage,
  ViewState,
} from './host-contract'

interface WebkitMessageHandler {
  postMessage(message: unknown): void
}
interface WebkitBridge {
  messageHandlers?: { mdHost?: WebkitMessageHandler }
}

declare global {
  // eslint-disable-next-line no-var
  var webkit: WebkitBridge | undefined
}

/** Schemes a markdown document is allowed to open in the default browser. */
const ALLOWED_SCHEMES = new Set(['http:', 'https:', 'mailto:'])

/**
 * True iff `raw` is a well-formed `http`/`https`/`mailto` URL safe to hand to the host.
 * Rejects `javascript:`/`file:`/custom schemes, empty/whitespace, malformed URLs, and
 * any string carrying ASCII control characters (which can smuggle a scheme past naive
 * checks). Exported so the allowlist is independently unit-testable.
 */
export function isAllowedExternalUrl(raw: unknown): boolean {
  if (typeof raw !== 'string' || raw.length === 0) return false
  // Reject ASCII control chars (incl. tab/newline/CR) outright.
  if (/[\u0000-\u001F\u007F]/.test(raw)) return false
  let url: URL
  try {
    url = new URL(raw.trim())
  } catch {
    return false
  }
  return ALLOWED_SCHEMES.has(url.protocol.toLowerCase())
}

/** Posts a message to the host bridge if present; otherwise a silent no-op. */
function postToHost(message: HostMessage): void {
  const handler = globalThis.webkit?.messageHandlers?.mdHost
  if (!handler) return
  try {
    handler.postMessage(message)
  } catch {
    /* host unavailable / threw — nothing we can do from the bundle */
  }
}

/**
 * Builds the `window.host` shim. The notify* methods forward their message object
 * verbatim; the rest construct the corresponding message.
 */
export function installHostShim(): HostShim {
  return {
    notifyReady(msg: ReadyMessage): void {
      postToHost(msg)
    },
    notifyRendered(msg: RenderedMessage): void {
      postToHost(msg)
    },
    notifyError(msg: ErrorMessage): void {
      postToHost(msg)
    },
    openExternal(url: string): void {
      if (isAllowedExternalUrl(url)) {
        postToHost({ type: 'openURL', url })
      } else {
        postToHost({ type: 'log', level: 'warn', message: `blocked external url: ${String(url)}` })
      }
    },
    notifyModeChanged(view: ViewState): void {
      postToHost({ type: 'modeChanged', view })
    },
    notifyEditApplied(msg: EditAppliedMessage): void {
      postToHost(msg)
    },
    notifyEditBlockStarted(start: number, end: number): void {
      postToHost({ type: 'editBlockStarted', start, end })
    },
    notifyEditBlockCancelled(): void {
      postToHost({ type: 'editBlockCancelled' })
    },
    requestOpenInApp(): void {
      postToHost({ type: 'requestOpenInApp' })
    },
    log(level: LogMessage['level'], message: string): void {
      postToHost({ type: 'log', level, message })
    },
  }
}
