const $ = (id) => document.getElementById(id)
const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
const from = location.protocol
const report = (check, o) => {
  $('log').textContent += `${check} ${JSON.stringify(o)}\n`
  return fetch('/api/probe/report', { method: 'POST', body: JSON.stringify({ check, from, ...o }) }).catch(() => {})
}
const state = (s) => ($('state').textContent = s)
const pattern = (n) => Uint8Array.from({ length: n }, (_, i) => (i * 31 + (i >> 8) * 17) & 255)
const memory = () => fetch('/probe-native/memory').then((r) => r.json()).catch(() => null)
const within = (ms, p) => Promise.race([p, sleep(ms).then(() => 'nothing yet')])
const outcome = async (p) => {
  const at = performance.now()
  const said = await p.then((v) => v ?? 'ok', (e) => `${e.name}: ${e.message}`)
  return { said, ms: Math.round(performance.now() - at) }
}

const checks = {
  async env() {
    await report('env', {
      origin: location.origin, selfOrigin: self.origin, secure: isSecureContext, subtle: !!crypto.subtle, randomUUID: !!crypto.randomUUID,
      serviceWorker: 'serviceWorker' in navigator, clipboard: !!navigator.clipboard, locks: !!navigator.locks,
      storage: !!navigator.storage, broadcast: 'BroadcastChannel' in self, webauthn: 'PublicKeyCredential' in self, agent: navigator.userAgent,
    })
    if (crypto.subtle) await report('subtle', await outcome(crypto.subtle.digest('SHA-256', new Uint8Array(4)).then((b) => b.byteLength)))
    if ('serviceWorker' in navigator) await report('serviceWorker', await outcome(navigator.serviceWorker.register('/probe/worker.js').then(() => 'ok')))
  },
  async cookie() {
    const r = await fetch('/api/probe/login', { method: 'POST' })
    const who = await fetch('/api/probe/whoami').then((x) => x.json())
    await report('cookie', { sent: who.cookie, readable: document.cookie, header: r.headers.get('set-cookie'), origin: who.origin, referer: who.referer, site: who.site })
  },
  async upload() {
    for (const [name, size] of [['small', 20_000], ['large', 50_000_000]]) {
      const bytes = pattern(size)
      const ways = {
        FormData: () => { const f = new FormData(); f.append('file', new File([bytes], 'a.bin')); return f },
        Blob: () => new Blob([bytes]),
        ArrayBuffer: () => bytes.buffer,
      }
      for (const [way, make] of Object.entries(ways)) {
        const before = await memory()
        const got = await outcome(within(60_000, fetch(`/api/probe/upload?size=${size}`, { method: 'POST', body: make() }).then((r) => r.json())))
        const after = await memory()
        await report('upload', { way, name, size, ...got, before: before?.now, peak: after?.peak })
        await sleep(500)
      }
      // As Core uploads: XMLHttpRequest, for its progress.
      const steps = []
      const got = await outcome(within(60_000, new Promise((done, fail) => {
        const x = new XMLHttpRequest()
        x.open('POST', `/api/probe/upload?size=${size}`)
        x.upload.onprogress = (e) => steps.push(e.loaded)
        x.onload = () => done(JSON.parse(x.responseText))
        x.onerror = () => fail(new TypeError('xhr error'))
        x.send(bytes.buffer)
      })))
      await report('upload', { way: 'ArrayBuffer by XMLHttpRequest', name, size, ...got, progressEvents: steps.length, firstProgress: steps[0] })
    }
  },
  async sse() {
    const gaps = await within(12_000, new Promise((done) => {
      const got = []
      const es = new EventSource('/api/probe/events?n=5')
      es.onmessage = (e) => {
        got.push({ id: e.lastEventId, late: Date.now() - Number(e.data) })
        if (got.length === 5) { es.close(); done(got) }
      }
    }))
    await report('sse', { gaps })
  },
  async media() {
    const img = new Image()
    const image = await outcome(within(5000, new Promise((ok, no) => { img.onload = () => ok(img.naturalWidth); img.onerror = () => no(new Error('image')); img.src = '/api/probe/image.png'; $('stage').append(img) })))
    await report('image', image)
    const v = document.createElement('video')
    Object.assign(v, { muted: true, playsInline: true, controls: true, src: '/api/probe/video.mp4' })
    $('stage').append(v)
    const on = (name) => new Promise((ok, no) => { v.addEventListener(name, () => ok(name), { once: true }); v.addEventListener('error', () => no(new Error(`media ${v.error?.code} ${v.error?.message}`)), { once: true }) })
    await report('video', { step: 'metadata', ...(await outcome(within(8000, on('loadedmetadata')))), duration: v.duration })
    const step = async (name, what) => report('video', { step: name, ...(await outcome(within(6000, what))), time: v.currentTime, ready: v.readyState, error: v.error?.message ?? null })
    await step('play', v.play())
    await sleep(1000)
    const seek = on('seeked')
    v.currentTime = 50
    await step('seek to 50 s', seek)
    await sleep(1500)
    await step('played on', Promise.resolve())
    v.pause()
  },
  async frames() {
    const f = document.createElement('iframe')
    f.src = '/api/probe/page.html'
    $('stage').append(f)
    await sleep(1500)
    let text = null
    try { text = f.contentDocument?.body?.innerText ?? null } catch (e) { text = e.name }
    await report('frame', { shown: text })
    await report('redirect', await outcome(fetch('/api/probe/redirect').then(async (r) => `${r.status} ${r.url} ${(await r.text()).slice(0, 80)}`)))
  },
  async storage() {
    const open = () => new Promise((ok, no) => { const r = indexedDB.open('probe', 1); r.onupgradeneeded = () => r.result.createObjectStore('s'); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error) })
    const db = await open()
    const old = await new Promise((ok) => { const r = db.transaction('s').objectStore('s').get('k'); r.onsuccess = () => ok(r.result ?? null) })
    await report('storage', { local: localStorage.getItem('probe'), indexed: old, persisted: await navigator.storage?.persisted?.().catch(String) })
    const now = new Date().toISOString()
    localStorage.setItem('probe', now)
    await new Promise((ok) => { const t = db.transaction('s', 'readwrite'); t.objectStore('s').put(now, 'k'); t.oncomplete = ok })
  },
  // Waits for somebody to cut the network and bring it back (at most an hour), then says what the page was told.
  async cut() {
    const seen = []
    const start = Date.now()
    const note = (what) => { seen.push(`${((Date.now() - start) / 1000).toFixed(1)} s ${what}`); $('log').textContent += `${what}\n` }
    addEventListener('online', () => note('online'))
    addEventListener('offline', () => note('offline'))
    const es = new EventSource('/api/probe/events')
    es.onopen = () => note('events open')
    es.onerror = () => note(`events error, ready ${es.readyState}`)
    // Always one request that waits for an answer.
    let over = false
    const wait = (at = Date.now()) => fetch('/api/probe/stall').catch((e) => { if (!over) { note(`request in flight: ${e.message} after ${Date.now() - at} ms`); setTimeout(() => wait(), 2000) } })
    wait()
    let last, cut, back
    while (Date.now() - start < 3_600_000 && !(back && Date.now() - back > 10_000)) {
      const { said, ms } = await outcome(fetch('/api/probe/whoami').then((r) => r.status))
      if (said !== last) note(`request: ${(last = said)} after ${ms} ms`)
      if (said !== 200) { cut = true; back = undefined } else if (cut) back ??= Date.now()
      state(!cut ? 'now switch the network off' : back ? 'back, please wait' : 'the network is off')
      await sleep(500)
    }
    over = true
    es.close()
    await report('cut', { seen })
  },
  async failures() {
    const stop = new AbortController()
    setTimeout(() => stop.abort(), 500)
    await report('cancel', await outcome(fetch('/api/probe/stall', { signal: stop.signal })))
    await report('timeout signal', await outcome(fetch('/api/probe/stall', { signal: AbortSignal.timeout(500) })))
    for (let i = 0; i < 200; i++) { const c = new AbortController(); fetch('/api/probe/image.png?' + i, { signal: c.signal }).catch(() => {}); setTimeout(() => c.abort(), i % 25) }
    await sleep(1000)
    await report('200 cancelled', await outcome(fetch('/api/probe/whoami').then((r) => r.status)))
    await report('broken off', await outcome(within(10_000, fetch('/api/probe/break').then((r) => r.text()).then((t) => `whole: ${t.length}`))))
    const [answer, rest] = await Promise.all([
      outcome(within(100_000, fetch('/api/probe/stall').then((r) => r.status))),
      outcome(within(100_000, fetch('/api/probe/stall-body').then((r) => r.text()))),
    ])
    await report('no answer', answer)
    await report('no rest of the answer', rest)
  },
}

async function run(names) {
  state('running')
  for (const n of names) await checks[n]().catch((e) => report(n, { failed: `${e.name}: ${e.message}` }))
  await report('done', { names })
  state('done')
}
$('run').onclick = () => run(Object.keys(checks).filter((n) => n !== 'cut'))
$('events').onclick = () => {
  const es = new EventSource('/api/probe/events')
  es.onopen = () => report('stream', { what: 'open' })
  es.onerror = () => report('stream', { what: 'error', ready: es.readyState })
  let n = 0
  es.onmessage = (e) => { state(`event ${++n}`); report('stream', { what: 'event', id: e.lastEventId, late: Date.now() - Number(e.data) }) }
}
$('copy').onclick = async () => { await report('copy text', await outcome(navigator.clipboard.writeText('copied by the page'))); state('copied text') }
$('copy-image').onclick = async () => {
  const image = fetch('/api/probe/image.png').then((r) => r.blob())
  await report('copy image', await outcome(Promise.resolve().then(() => navigator.clipboard.write([new ClipboardItem({ 'image/png': image })]))))
  state('copied image')
}
$('paste').onclick = async () => {
  await report('read clipboard', await outcome(navigator.clipboard.read().then(async (items) => Promise.all(items.flatMap((i) => i.types.map(async (t) => `${t}: ${(await i.getType(t)).size}`))).then(String))))
  state('pasted')
}
addEventListener('paste', async (e) => report('paste event', { types: [...e.clipboardData.types], files: [...e.clipboardData.files].map((f) => [f.type, f.size]) }))
$('blob').href = URL.createObjectURL(new Blob([pattern(300_000)]))
$('both').onclick = () => { $('blob').click(); document.querySelector('a[href$="file.bin"]').click() }
const asked = new URLSearchParams(location.search).get('run')
if (asked) run(asked === 'all' ? Object.keys(checks).filter((n) => n !== 'cut') : asked.split(','))
