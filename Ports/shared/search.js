((term, articleURL) => {
  // Resolve a public search box afresh. Never serialize a form: hidden
  // fields, private inputs and page-provided scripts must stay out of it.
  if (!/^https:$/.test(location.protocol) || (articleURL ? location.href !== articleURL : location.pathname !== '/') ||
      location.search || location.hash || document.querySelector('input[type=password],input[autocomplete=one-time-code],input[autocomplete^=cc-]')) return null
  const candidates = []
  for (const form of document.forms) {
    if (form.method !== 'get' || form.action !== location.origin + '/search' ||
        form.target && form.target !== '_self') continue
    const inputs = [...form.elements].filter(e => e instanceof HTMLInputElement &&
      !e.disabled && !e.readOnly && ['text', 'search'].includes(e.type) && /^(q|query|term)$/.test(e.name))
    if (inputs.length === 1 && (form.getAttribute('role') === 'search' || inputs[0].type === 'search'))
      candidates.push(inputs[0])
  }
  if (candidates.length !== 1) return null
  const field = candidates[0]
  if (term === null) return field.name
  if (!/^[\p{L}\p{N}][\p{L}\p{N} -]{0,63}$/u.test(term) || field.value) return null
  field.value = term
  return field.value === term ? field.name : null
})
