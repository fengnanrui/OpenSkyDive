(() => {
  // Only inspect geometry in the top document. A frame's declared src
  // is a hint for the local preview, never proof of its current origin.
  if (document.readyState !== 'complete' || document.querySelector(
      'input[type=password],input[autocomplete=one-time-code],input[autocomplete^=cc-]')) return null
  const viewport = window.visualViewport
  // Only pointer mapping needs an unscaled viewport. A full read-only
  // PixelCopy preview never uses page coordinates.
  if (!viewport || viewport.scale > 1.01 || viewport.offsetTop || viewport.offsetLeft)
    return {url:location.href,regions:[]}
  const regions = []
  for (const el of document.querySelectorAll('canvas,iframe,[role=application],svg[role=img]')) {
    if (regions.length === 24) break
    const box = el.getBoundingClientRect()
    const x = Math.max(0,box.left), y = Math.max(0,box.top)
    const w = Math.min(viewport.width,box.right)-x, h = Math.min(viewport.height,box.bottom)-y
    if (w < 72 || h < 48 || getComputedStyle(el).visibility !== 'visible') continue
    const hit = document.elementFromPoint(x+w/2,y+h/2)
    if (!hit || !el.contains(hit)) continue
    let source = location.origin
    if (el.localName === 'iframe') {
      try {
        const url = new URL(el.src)
        if (url.protocol !== 'https:' || el.srcdoc || url.username || url.password) continue
        source = url.origin
      } catch (_) {continue}
    }
    regions.push({source,kind:el.localName,box:[x/viewport.width,y/viewport.height,
      (x+w)/viewport.width,(y+h)/viewport.height],area:w*h})
  }
  regions.sort((a,b)=>b.area-a.area)
  return {url:location.href,regions}
})()
