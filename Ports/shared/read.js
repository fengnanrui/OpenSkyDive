(() => {
  if (document.readyState === 'loading' || !document.body) return null
  // Read the rendered article and open shadow trees. Skip embedded documents,
  // editor contents, hidden descendants and the live values of form fields.
  const privateArea = '[hidden],[aria-hidden=true],form,header,[contenteditable],dialog,[role=dialog],[role=textbox]'
  const visible = e => e.getClientRects().length && getComputedStyle(e).visibility === 'visible' &&
    !e.closest(privateArea) && !e.querySelector('input,textarea,select,[contenteditable],[role=textbox],[aria-hidden=true]:not(svg)')
  const clean = t => (t || '').replace(/\s+/g,' ').trim()
  const blocks = [], links = [], roots = [document]
  let budget = 5000
  for (const tree of roots) {
    if (tree.querySelector('input[type=password],input[autocomplete=one-time-code]')) return null
    const root = tree.querySelector('main,[role=main],article') || tree
    for (const el of root.querySelectorAll('*')) {
      if (--budget < 0 || blocks.length >= 60) break
      if (el.shadowRoot && roots.length < 16 && !el.closest(privateArea) &&
          el.getClientRects().length && getComputedStyle(el).visibility === 'visible') roots.push(el.shadowRoot)
      // Read only a displayed, explicitly read-only code sample. Never
      // walk an editor's input buffer, gutter or hidden accessibility mirror.
      if (el.matches('.cm-content[role=textbox][aria-readonly=true][data-language]') &&
          !el.parentElement?.closest(privateArea) && !el.querySelector('input,textarea,select,[contenteditable]')) {
        const lines = []
        for (const line of el.querySelectorAll(':scope > .cm-line')) {
          if (!line.getClientRects().length || line.matches('[aria-hidden=true],[hidden]') ||
              getComputedStyle(line).visibility !== 'visible' || line.querySelector('[hidden],[aria-hidden=true]')) continue
          lines.push(clean(line.innerText).slice(0,300))
          if (lines.length === 14) break
        }
        if (lines.length) blocks.push(lines.join(' ').trim().slice(0,700))
        continue
      }
      if (!el.matches('h1,h2,h3,h4,p,blockquote,pre,li,dt,dd,tr,[role=heading],[role=row]') ||
          !visible(el) || el.closest('aside,nav,footer,[role=navigation]')) continue
      const text = clean(el.innerText)
      if (text && blocks[blocks.length-1] !== text) blocks.push(text.slice(0,1200))
    }
    for (const a of tree.querySelectorAll('a[href]')) {
      if (links.length >= 240) break
      if (!(a instanceof HTMLAnchorElement) || !visible(a) || a.hasAttribute('download') ||
          a.hasAttribute('onclick') || a.hasAttribute('ping')) continue
      const heading = a.querySelector('h1,h2,h3,h4,[role=heading]')
      const name = clean((heading && visible(heading) && heading.innerText) || a.innerText || a.getAttribute('aria-label'))
      if (name && name.length <= 120 && a.href.length <= 384 && a.origin === location.origin)
        links.push({name, href:a.href})
    }
  }
  return {url:location.href,title:clean(document.title).slice(0,140),blocks,links}
})()
