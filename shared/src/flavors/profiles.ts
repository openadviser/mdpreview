/**
 * Composable flavor profiles — plugin *sets*, not branches (plan §4.2).
 *
 * A {@link FlavorProfile} is data; applying it is "add the right plugins to the
 * markdown-it instance". Adding a flavor is adding a plugin to a list, which
 * keeps every feature group an individually unit-testable seam. Pure (no DOM).
 *
 * Math is intentionally NOT applied here — the pipeline layers it on after
 * construction (it needs the per-render {@link RenderSettings}). Mermaid is a
 * fence transform handled in {@link createMarkdownIt}, not a profile plugin.
 */
import type { MarkdownIt } from 'markdown-it'
import type { FlavorProfile } from '../bridge/host-contract'
import { applyGfm, disableGfm } from './gfm'
import callouts from './obsidian/callouts'
import highlight from './obsidian/highlight'
import wikilinks from './obsidian/wikilinks'
import tags from './obsidian/tags'
import comments from './obsidian/comments'
import blockref from './obsidian/blockref'

/**
 * Named curated toggle sets. Keyed by string (the contract presets plus the
 * building-block groups) so the companion app can merge a `Partial` over a base.
 */
export const PRESETS: Record<string, Partial<FlavorProfile>> = {
  commonmark: { gfm: false, obsidian: false, math: false, mermaid: false },
  gfm: { gfm: true, obsidian: false, math: false, mermaid: false },
  obsidian: { gfm: false, obsidian: true, math: false, mermaid: false },
  // v1 default: GFM ∪ Obsidian, everything on.
  'smart-superset': { gfm: true, obsidian: true, math: true, mermaid: true, preset: 'smart-superset' },
  // GitHub semantics for our checked corpus: no Obsidian extensions.
  'github-like': { gfm: true, obsidian: false, math: false, mermaid: true, preset: 'github-like' },
  // The CommonMark floor.
  'commonmark-strict': { gfm: false, obsidian: false, math: false, mermaid: false, preset: 'commonmark-strict' },
}

/** Layer the Obsidian feature group onto a markdown-it instance. */
function applyObsidian(md: MarkdownIt): void {
  // Comments are stripped first so later inline rules never see `%%…%%` spans.
  md.use(comments)
  md.use(callouts)
  md.use(highlight)
  md.use(wikilinks)
  md.use(tags)
  md.use(blockref)
}

/**
 * Enable the plugin set implied by `profile`. GFM built-ins + plugins when
 * `profile.gfm`, otherwise the GFM built-ins are disabled (CommonMark only);
 * the Obsidian extensions when `profile.obsidian`. The flags, not
 * `profile.preset`, decide: the host maps a preset onto the flags.
 */
export function applyProfile(md: MarkdownIt, profile: FlavorProfile): void {
  if (profile.gfm) applyGfm(md)
  else disableGfm(md)
  if (profile.obsidian) applyObsidian(md)
}
