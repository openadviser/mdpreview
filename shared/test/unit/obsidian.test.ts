import { describe, it, expect } from 'vitest'
import MarkdownItParser, { type MarkdownIt } from 'markdown-it'

import callouts from '../../src/flavors/obsidian/callouts'
import highlight from '../../src/flavors/obsidian/highlight'
import wikilinks from '../../src/flavors/obsidian/wikilinks'
import tags from '../../src/flavors/obsidian/tags'
import comments from '../../src/flavors/obsidian/comments'
import blockref, { transclusionPlaceholder } from '../../src/flavors/obsidian/blockref'

type Plugin = (md: MarkdownIt) => void

function mdWith(...plugins: Plugin[]): MarkdownIt {
  const md = new MarkdownItParser({ html: false, linkify: true, typographer: false })
  for (const p of plugins) md.use(p)
  return md
}

describe('obsidian/callouts', () => {
  it('renders a typed callout with title and body', () => {
    const html = mdWith(callouts).render('> [!note] Hello\n> the body')
    expect(html).toContain('class="callout callout-note"')
    expect(html).toContain('data-callout="note"')
    expect(html).toContain('class="callout-title"')
    expect(html).toContain('Hello')
    expect(html).toContain('class="callout-content"')
    expect(html).toContain('the body')
    expect(html).not.toContain('[!note]')
    expect(html).not.toContain('<blockquote>')
  })

  it('defaults the title to the prettified type when none is given', () => {
    const html = mdWith(callouts).render('> [!warning]\n> careful')
    expect(html).toContain('class="callout callout-warning"')
    expect(html).toContain('Warning')
    expect(html).toContain('careful')
  })

  it('renders foldable callouts default-open', () => {
    const html = mdWith(callouts).render('> [!tip]- Collapsed by default\n> still shown')
    expect(html).toContain('class="callout callout-tip"')
    expect(html).toContain('Collapsed by default')
    expect(html).toContain('still shown')
  })

  it('parses markdown inside the callout body', () => {
    const html = mdWith(callouts).render('> [!info] T\n> some **bold** text')
    expect(html).toContain('<strong>bold</strong>')
  })

  it('leaves ordinary blockquotes untouched', () => {
    const html = mdWith(callouts).render('> just a quote')
    expect(html).toContain('<blockquote>')
    expect(html).not.toContain('callout')
  })

  it('R16: linkifies a URL in the callout title (inline/linkify run on generated tokens)', () => {
    const html = mdWith(callouts).render('> [!note] visit https://example.com now')
    expect(html).toContain('class="callout callout-note"')
    expect(html).toContain('href="https://example.com"')
  })

  it('R16: linkifies a URL in the callout body', () => {
    const html = mdWith(callouts).render('> [!info] Title\n> see https://example.org for details')
    expect(html).toContain('href="https://example.org"')
  })
})

describe('obsidian/highlight', () => {
  it('converts ==text== to <mark>', () => {
    const html = mdWith(highlight).renderInline('a ==marked== b')
    expect(html).toContain('<mark>marked</mark>')
  })

  it('does not mark a lone =', () => {
    const html = mdWith(highlight).renderInline('a = b == c')
    expect(html).not.toContain('<mark>')
  })
})

describe('obsidian/wikilinks', () => {
  it('renders a plain wikilink, non-navigating', () => {
    const html = mdWith(wikilinks).renderInline('see [[Note]] here')
    expect(html).toContain('class="wikilink"')
    expect(html).toContain('href="#"')
    expect(html).toContain('data-href="Note"')
    expect(html).toContain('>Note</a>')
  })

  it('renders heading links as "Note > Heading"', () => {
    const html = mdWith(wikilinks).renderInline('[[Note#Section]]')
    expect(html).toContain('Note &gt; Section')
    expect(html).toContain('data-href="Note#Section"')
  })

  it('honours aliases', () => {
    const html = mdWith(wikilinks).renderInline('[[Note|Display]]')
    expect(html).toContain('>Display</a>')
    expect(html).toContain('data-href="Note"')
  })

  it('renders image embeds as <img> with the raw ref as src', () => {
    const html = mdWith(wikilinks).renderInline('![[img/diagram.png]]')
    expect(html).toContain('<img')
    expect(html).toContain('class="wikilink-embed"')
    expect(html).toContain('src="img/diagram.png"')
  })

  it('treats the embed size suffix as width/height', () => {
    const html = mdWith(wikilinks).renderInline('![[pic.png|200x100]]')
    expect(html).toContain('width="200"')
    expect(html).toContain('height="100"')
  })

  it('renders note embeds as an unsupported placeholder', () => {
    const html = mdWith(wikilinks).renderInline('![[Some Note]]')
    expect(html).toContain('md-embed-unsupported')
    expect(html).toContain('Some Note')
    expect(html).not.toContain('<img')
  })

  it('renders block references as an unsupported placeholder', () => {
    const html = mdWith(wikilinks).renderInline('[[#^block123]]')
    expect(html).toContain('md-embed-unsupported')
    expect(html).not.toContain('href="#^')
  })

  it('never emits an executable href for hostile targets', () => {
    const html = mdWith(wikilinks).renderInline('[[javascript:alert(1)]]')
    expect(html).toContain('href="#"')
    // The only `href` that can navigate must be "#"; the raw target is parked in
    // the inert data-href attribute (negative lookbehind excludes `data-href`).
    expect(html).not.toMatch(/(?<!data-)href="javascript:/)
  })

  it('R18: many unmatched [[ do not hang and create no wikilinks', () => {
    const bomb = '[['.repeat(20_000)
    const start = Date.now()
    const html = mdWith(wikilinks).render(bomb)
    expect(Date.now() - start).toBeLessThan(2000)
    expect(html).not.toContain('class="wikilink"')
  })

  it('R18: an over-long unterminated [[ is left as text', () => {
    const html = mdWith(wikilinks).renderInline('[[' + 'a'.repeat(5000))
    expect(html).not.toContain('class="wikilink"')
  })

  it('R18: a wikilink whose body exceeds the cap is not parsed', () => {
    const html = mdWith(wikilinks).renderInline('[[' + 'a'.repeat(2000) + ']]')
    expect(html).not.toContain('class="wikilink"')
  })
})

describe('obsidian/tags', () => {
  it('wraps #tags in a span', () => {
    const html = mdWith(tags).renderInline('a #project tag')
    expect(html).toContain('<span class="tag" data-tag="project">#project</span>')
  })

  it('supports nested tags', () => {
    const html = mdWith(tags).renderInline('#area/subarea')
    expect(html).toContain('data-tag="area/subarea"')
    expect(html).toContain('>#area/subarea</span>')
  })

  it('does not treat purely numeric #42 as a tag', () => {
    const html = mdWith(tags).renderInline('issue #42 here')
    expect(html).not.toContain('class="tag"')
  })

  it('respects word boundaries (foo#bar is not a tag)', () => {
    const html = mdWith(tags).renderInline('foo#bar')
    expect(html).not.toContain('class="tag"')
  })

  it('does not match inside inline code', () => {
    const html = mdWith(tags).renderInline('`#code`')
    expect(html).not.toContain('class="tag"')
  })

  it('R17: does not tokenize a URL fragment as a tag', () => {
    const html = mdWith(tags).renderInline('see https://example.com/page/#section here')
    expect(html).not.toContain('class="tag"')
  })

  it('R17: does not tokenize a path fragment as a tag', () => {
    const html = mdWith(tags).renderInline('path/to/#frag')
    expect(html).not.toContain('class="tag"')
  })

  it('R17: does not tokenize CSS hex colors (#fff / #ffffff) as tags', () => {
    const html = mdWith(tags).renderInline('use #fff or #ffffff or #1a2b3c')
    expect(html).not.toContain('class="tag"')
  })

  it('R17: still tags after opening punctuation', () => {
    const html = mdWith(tags).renderInline('(#project) [#area/sub]')
    expect(html).toContain('data-tag="project"')
    expect(html).toContain('data-tag="area/sub"')
  })

  it('R17: hex rejection is narrow — non-canonical-length hex-ish tags survive', () => {
    const html = mdWith(tags).renderInline('#abcde notes') // 5 chars: not a CSS hex length
    expect(html).toContain('data-tag="abcde"')
  })
})

describe('obsidian/comments', () => {
  it('hides inline %%comments%%', () => {
    const html = mdWith(comments).render('before %%secret%% after')
    expect(html).toContain('before')
    expect(html).toContain('after')
    expect(html).not.toContain('secret')
    expect(html).not.toContain('%%')
  })

  it('hides multi-line block comments', () => {
    const html = mdWith(comments).render('%%\nhidden block\n%%\nvisible')
    expect(html).toContain('visible')
    expect(html).not.toContain('hidden block')
    expect(html).not.toContain('%%')
  })

  it('hides a single-line block comment', () => {
    const html = mdWith(comments).render('%% just a note %%')
    expect(html.trim()).toBe('')
  })

  it('does not treat a lone % as a comment', () => {
    const html = mdWith(comments).render('50% complete')
    expect(html).toContain('50% complete')
  })
})

describe('obsidian/blockref', () => {
  it('strips trailing ^blockid markers', () => {
    const html = mdWith(blockref).render('This is a paragraph. ^abc123')
    expect(html).toContain('This is a paragraph.')
    expect(html).not.toContain('^abc123')
  })

  it('does not strip a caret inside a word', () => {
    const html = mdWith(blockref).render('x^2 stays')
    expect(html).toContain('x^2')
  })

  it('exposes the transclusion placeholder helper', () => {
    const chip = transclusionPlaceholder('My Note', 'embed')
    expect(chip).toContain('md-embed-unsupported')
    expect(chip).toContain('data-embed-kind="embed"')
    expect(chip).toContain('My Note')
  })

  it('escapes hostile placeholder labels', () => {
    const chip = transclusionPlaceholder('<script>', 'embed')
    expect(chip).not.toContain('<script>')
    expect(chip).toContain('&lt;script&gt;')
  })
})

describe('obsidian flavors compose together', () => {
  it('renders tags, highlights and wikilinks in one document', () => {
    const md = mdWith(callouts, highlight, wikilinks, tags, comments, blockref)
    const html = md.render('> [!note] See [[Other]] and #topic and ==hi== %%x%%')
    expect(html).toContain('class="callout callout-note"')
    expect(html).toContain('class="wikilink"')
    expect(html).toContain('class="tag"')
    expect(html).toContain('<mark>hi</mark>')
    expect(html).not.toContain('%%')
  })
})
