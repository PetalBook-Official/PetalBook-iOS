// Goes through what the app has to hold without a network, with the real app in a simulator and a real server: takes the
// network away, ends the app in the middle, and looks at the server afterwards.
//   node tools/engine/server.mjs <the server's program>      in one window
//   node tools/engine/accept.mjs <simulator> [names…]        in another, with a Debug build for that server installed
import { execFileSync } from 'node:child_process'
import assert from 'node:assert/strict'
import { closeSync, cpSync, mkdtempSync, openSync, renameSync, rmSync, symlinkSync, writeSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'

const [sim, ...only] = process.argv.slice(2)
const at = 'http://127.0.0.1:8097/test'
const app = 'app.petalbook.ios'
const pause = (ms) => new Promise((go) => setTimeout(go, ms))
const post = async (route, body) => {
  const r = await fetch(`${at}${route}`, { method: 'POST', body: typeof body === 'string' ? body : JSON.stringify(body ?? {}) })
  assert.equal(r.status, 200, route)
  return r.json()
}
const sample = await (await fetch(at)).json()
const network = (on) => post(`/network?on=${on ? 1 : 0}`)
const simctl = (...args) => execFileSync('xcrun', ['simctl', ...args], { stdio: ['ignore', 'pipe', 'pipe'] }).toString()
const end = () => { try { simctl('terminate', sim, app) } catch {} }
let pid
const start = () => (pid = Number(simctl('launch', sim, app, '-PBDriver', `${at}/driver`).split(':').pop()))
/** At once: a process of the simulator is one of this Mac. */
const kill = () => process.kill(pid, 'SIGKILL')

/** Runs a script in the page and gives what it returns. */
async function page(script, limit = 60_000) {
  const said = await Promise.race([post('/driver/run', HELP + script), pause(limit).then(() => ({ error: 'no answer' }))])
  if (said.error) throw new Error(`${said.error}\n${script}`)
  return said.value === undefined || said.value === null ? undefined : JSON.parse(said.value)
}
const HELP = `
  const S = ${JSON.stringify(sample.space)}
  const ask = async (method, path, body) => {
    const r = await fetch(path, { method, headers: method === 'GET' ? {} : { 'Content-Type': 'application/json' }, body: method === 'GET' ? undefined : JSON.stringify(body ?? {}) })
    const text = await r.text()
    return { status: r.status, api: r.headers.get('PetalBook-API'), body: text ? JSON.parse(text) : null }
  }
  const device = (method, path, body) => ask(method, '/device/api' + path, body)
  const shell = (name, payload) => window.petalbookShell.call(name, payload).then(() => 'ok', (e) => e.code);
`
const server = (method, route, body) => post('/server', { method, path: route, body })
const pages = async () => {
  const { status, body } = await server('GET', `/api/spaces/${sample.space}/pages`)
  assert.equal(status, 200)
  return body.pages ?? body.items ?? body
}
async function until(what, isSo, limit = 60_000) {
  const stop = Date.now() + limit
  for (;;) {
    const got = await isSo()
    if (got) return got
    if (Date.now() > stop) throw new Error(`not in time: ${what}`)
    await pause(300)
  }
}
const copy = async () => (await page(`return (await device('GET', '/copies')).body`))?.copies?.find((c) => c.space === sample.space)
async function isSent() {
  // The test's network comes back without a word of the system: the engine finds it at its own pace.
  let c
  const from = Date.now()
  await until('all is sent', async () => { c = await copy(); return c?.state === 'ok' && c.unsent === 0 }, 240_000).catch((e) => { throw new Error(`${e.message}: ${JSON.stringify(c)}`) })
  if (Date.now() - from > 30_000) console.log(`     sent after ${Math.round((Date.now() - from) / 1000)} s`)
}

async function signIn() {
  const login = await (await fetch(`${at}/login`)).json()
  const got = await page(`
    const s = window.petalbookShell
    const begun = await s.call('account.signIn', {})
    const login = await ask('POST', '/api/login', ${JSON.stringify(login)})
    const done = await s.call('signin.finish', {})
    return { begun, login: login.status, done }`)
  assert.equal(got.done.result, 'done', JSON.stringify(got))
}
async function keep() {
  assert.equal(await page(`return shell('copies.set', { space: S, keep: true })`), 'ok')
  await isSent()
}
const write = (title, body) => page(`return device('POST', '/spaces/' + S + '/pages', { meta: { title: ${JSON.stringify(title)} }, body: ${JSON.stringify(body)} })`)
const read = (id) => page(`return device('GET', '/spaces/' + S + '/pages/${id}')`)
const save = (id, body) => page(`
  const now = (await device('GET', '/spaces/' + S + '/pages/${id}')).body
  return device('PUT', '/spaces/' + S + '/pages/${id}', { baseRev: now.rev, meta: now.meta, body: ${JSON.stringify(body)} })`)
const titled = (all, title) => all.filter((p) => (p.title ?? p.meta?.title) === title)

const cases = {
  async read() {
    await network(false)
    end()
    start()
    const list = await page(`return device('GET', '/spaces/' + S + '/pages')`)
    assert.equal(list.status, 200)
    assert.equal(list.api, '1')
    const text = (await read(sample.page)).body.body
    assert.ok(text.split(sample.word).length > sample.times)
    await network(true)
  },
  async a() {
    const run = ` ${Date.now() % 100_000}`
    const changed = (await write('To change' + run, 'before\n')).body.id
    const moved = (await write('To move' + run, 'x\n')).body.id
    const deleted = (await write('To delete' + run, 'x\n')).body.id
    await isSent()
    await network(false)
    assert.equal((await save(changed, 'after, without a network\n')).status, 200)
    const made = await write('Made without a network' + run, 'new\n')
    assert.equal(made.status, 201)
    assert.equal((await page(`return device('POST', '/spaces/' + S + '/folders', { path: 'Far${run}' })`)).status < 300, true)
    const move = await page(`return device('POST', '/spaces/' + S + '/pages/${moved}/move', { folder: 'Far${run}' })`)
    assert.ok(move.status < 300, JSON.stringify(move))
    const gone = await page(`return device('DELETE', '/spaces/' + S + '/pages/${deleted}')`)
    assert.ok(gone.status < 300, JSON.stringify(gone))
    end()
    start()
    assert.match((await read(changed)).body.body, /after, without/)
    assert.equal((await read(made.body.id)).status, 200)
    assert.match((await read(moved)).body.path, new RegExp(`^Far${run}/`))
    assert.equal((await read(deleted)).status, 404)
    assert.ok((await copy()).unsent >= 4)
    await network(true)
    await isSent()
    const all = await pages()
    for (const [title, n] of [['To change', 1], ['Made without a network', 1], ['To move', 1], ['To delete', 0]]) assert.equal(titled(all, title + run).length, n, title)
    assert.match((await server('GET', `/api/spaces/${sample.space}/pages/${changed}`)).body.body, /after, without/)
    assert.match((await server('GET', `/api/spaces/${sample.space}/pages/${moved}`)).body.path, new RegExp(`^Far${run}/`))
  },
  async b() {
    const id = (await write('Cut off', 'version 0\n')).body.id
    // Every version is long, and its end says which one it is: half of one would be seen.
    const long = (n) => `version ${n}\n${'grows. '.repeat(300_000)}\nend ${n}`
    const seen = { saved: 0, lost: 0, silent: 0 }
    for (let n = 1; n <= 24; n++) {
      // The last ones are ended after the answer.
      const wait = n <= 18 ? n * 4 : n * 80
      await page(`window.now = (await device('GET', '/spaces/' + S + '/pages/${id}')).body; window.text = 'version ${n}\\n' + 'grows. '.repeat(300000) + '\\nend ${n}\\n'`)
      let said
      page(`return (await device('PUT', '/spaces/' + S + '/pages/${id}', { baseRev: now.rev, meta: now.meta, body: text })).status`, 4000).then((s) => (said = s), () => {})
      await pause(wait)
      kill()
      const answered = said
      start()
      const now = (await read(id)).body.body.trimEnd(), which = Number(/^version (\d+)/.exec(now)[1])
      assert.ok(which === 0 || now === long(which), `half a page: ${now.length}`)
      assert.ok(answered === undefined || answered === 200, `answered ${answered}`)
      if (answered === 200) assert.equal(which, n, 'said to be saved, and is not')
      seen[answered ? 'saved' : which === n ? 'silent' : 'lost']++
    }
    assert.ok(seen.saved > 0, 'none was answered in time')
    console.log(`     answered and there: ${seen.saved}, no answer but there: ${seen.silent}, no answer and the version before: ${seen.lost}`)
    await isSent()
  },
  async c() {
    const id = (await write('Both sides', 'one\n\nthe line\n\nthree\n')).body.id
    await isSent()
    await network(false)
    assert.equal((await save(id, 'one\n\nthe line from the phone\n\nthree\n')).status, 200)
    const now = (await server('GET', `/api/spaces/${sample.space}/pages/${id}`)).body
    const other = await server('PUT', `/api/spaces/${sample.space}/pages/${id}`, { baseRev: now.rev, meta: now.meta, body: 'one\n\nthe line from elsewhere\n\nthree\n' })
    assert.equal(other.status, 200)
    await network(true)
    await isSent()
    const texts = []
    for (const p of await pages()) if (/Both sides/.test(p.title ?? p.meta?.title ?? p.path)) texts.push((await server('GET', `/api/spaces/${sample.space}/pages/${p.id}`)).body.body)
    assert.ok(texts.some((t) => t.includes('from the phone')) && texts.some((t) => t.includes('from elsewhere')), JSON.stringify(texts))
  },
  async f() {
    await network(false)
    const made = await page(`return device('POST', '/spaces/' + S + '/pages', { meta: { title: 'Long' }, body: 'Ümlaut 🌼 marigold. '.repeat(220000) }).then((r) => ({ status: r.status, id: r.body.id }))`)
    assert.equal(made.status, 201)
    end()
    start()
    const size = await page(`const b = (await device('GET', '/spaces/' + S + '/pages/${made.id}')).body.body; return [new TextEncoder().encode(b).length, b.split('🌼').length]`)
    assert.ok(size[0] > 5_000_000 && size[1] === 220_001, String(size))
    await network(true)
    await isSent()
    assert.equal((await server('GET', `/api/spaces/${sample.space}/pages/${made.id}`)).body.body.split('🌼').length, 220_001)
  },
  // The engine's folder on a small disk of its own, which is then filled.
  async e() {
    const made = (await write('No room', 'before\n')).body.id
    const typed = (await write('Typed', 'before\n')).body.id
    const other = (await write('Typed too', 'before\n')).body.id
    await isSent()
    end()
    const dir = mkdtempSync(path.join(tmpdir(), 'engine-disk-'))
    const folder = path.join(simctl('get_app_container', sim, app, 'data').trim(), 'Library/Application Support/Engine')
    const disk = (...args) => execFileSync('hdiutil', [...args, '-quiet'])
    disk('create', '-size', '120m', '-fs', 'APFS', '-volname', 'engine', path.join(dir, 'a.dmg'))
    disk('attach', path.join(dir, 'a.dmg'), '-mountpoint', path.join(dir, 'v'), '-nobrowse')
    try {
      cpSync(folder, path.join(dir, 'v/Engine'), { recursive: true })
      renameSync(folder, folder + '.before')
      symlinkSync(path.join(dir, 'v/Engine'), folder)
      start()
      assert.equal((await save(made, 'there is room\n')).status, 200)
      await isSent()
      const fill = openSync(path.join(dir, 'v/fill'), 'w')
      for (const size of [1 << 20, 4096, 1]) for (;;) try { writeSync(fill, Buffer.alloc(size)) } catch { break }
      closeSync(fill)
      const full = await save(made, 'there is none. '.repeat(100_000))
      assert.ok(full.status >= 500 && full.api === '1', JSON.stringify(full).slice(0, 300))
      console.log(`     a full disk: ${full.status} ${JSON.stringify(full.body)}`)
      // What the person is told who writes in the page's own editor. With a network the server would have the draft.
      await network(false)
      const open = async (id) => {
        await page(`location.href = '/s/' + S + '/p/${id}'`)
        await until('the editor', () => page(`
          [...document.querySelectorAll('button')].find((b) => /^(Skip|跳过)$/.test(b.textContent.trim()))?.click()
          return !!document.querySelector('.ProseMirror[contenteditable=true]')`, 5000).catch(() => false), 30_000).catch(async (e) => {
          simctl('io', sim, 'screenshot', path.join(tmpdir(), 'accept-no-editor.png'))
          throw new Error(e.message + ': ' + JSON.stringify(await page(`return [location.href, document.body.innerText.slice(0, 400)]`, 8000).catch((x) => x.message.slice(0, 200))))
        })
        await pause(1500)
      }
      await open(typed)
      // What is said to be saved has to be there after an end of the app. A few words may still fit, many do not.
      const type = async (text) => {
        await page(`document.querySelector('.ProseMirror[contenteditable=true]').focus(); return document.execCommand('insertText', false, ${JSON.stringify(text)})`)
        await pause(1000)
        let said
        await until('an end of saving', async () => {
          said = await page(`const b = document.querySelector('[data-slot=save-state]'); return b && b.getAttribute('aria-label') + ' (' + b.dataset.icon + ')'`)
          return said && !said.includes('cloud-upload')
        })
        return said
      }
      const few = await type('a few words ')
      console.log(`     a few words: ${few}`)
      const many = await type('very many words '.repeat(12_000))
      console.log(`     very many: ${many}`)
      await network(true)
      const there = async () => {
        const { status, body } = await read(typed), text = JSON.stringify(body)
        return { status, few: text.includes('a few words'), many: text.includes('very many words'), rev: body?.rev, base: body?.draft?.baseRev }
      }
      const before = await there()
      kill()
      start()
      // The engine may not even open now. What it has comes back with the room.
      console.log(`     after an end, still full: ${JSON.stringify(await there())}`)
      end()
      start()
      rmSync(path.join(dir, 'v/fill'))
      const roomy = await there()
      console.log(`     with room: ${JSON.stringify(roomy)}`)
      if (/Saved on/.test(few)) assert.ok(roomy.few, 'a few words: said to be saved, and is not')
      if (/Saved on/.test(many)) assert.ok(roomy.many, 'very many: said to be saved, and is not')
      // An end in the middle of writing the draft to its file has it wait for its person, as if somebody else had written.
      await pause(8000)
      const waits = await there()
      if (waits.base) {
        console.log(`     the draft still waits, its file is ${waits.rev === before.rev ? 'as it was' : 'another'}, its base ${waits.base === waits.rev ? 'the same' : 'older'}`)
        await page(`const now = (await device('GET', '/spaces/' + S + '/pages/${typed}')).body; return (await device('DELETE', '/spaces/' + S + '/pages/${typed}/draft?version=' + encodeURIComponent(now.draft.version))).status`)
      }
      assert.equal((await read(made)).body.body, 'there is room\n')
      assert.equal((await save(made, 'there is room again\n')).status, 200)
      await isSent()
      // No write gets through any more.
      await network(false)
      await open(other)
      disk('detach', path.join(dir, 'v'), '-force')
      const none = await type('nowhere to go ')
      console.log(`     without the disk: ${none}`)
      simctl('io', sim, 'screenshot', path.join(tmpdir(), 'accept-no-disk.png'))
      assert.doesNotMatch(none, /: Saved/)
      await network(true)
    } finally {
      end()
      rmSync(folder, { force: true })
      renameSync(folder + '.before', folder)
      try { disk('detach', path.join(dir, 'v'), '-force') } catch {}
      rmSync(dir, { recursive: true, force: true })
      start()
      await until('the copy is there', copy)
    }
  },
  async d() {
    const run = ` ${Date.now() % 100_000}`
    // `send` is refused while something is left, and so is a page that did not ask. With the network it sends, and goes.
    await network(false)
    await write('Not sent' + run, 'only here\n')
    assert.equal(await page(`return shell('account.signOut', { keep: false, changes: 'send' })`), 'unsent')
    assert.equal(await page(`return shell('account.signOut', { keep: false })`), 'unsent')
    assert.ok((await copy()).unsent > 0)
    await network(true)
    await until('sent at the sign-out', async () => (await page(`return shell('account.signOut', { keep: false, changes: 'send' })`)) === 'ok')
    assert.equal(titled(await pages(), 'Not sent' + run).length, 1)
    await signIn()
    await keep()
    await network(false)
    await write('Thrown away' + run, 'only here\n')
    // Only what the person was shown is deleted: before that it is refused, and so is it with one more since.
    const discard = () => page(`return shell('account.signOut', { keep: false, changes: 'discard' })`)
    const agree = () => page(`
      const { seen } = (await device('GET', '/copies/' + S + '/unsent')).body
      return (await device('POST', '/copies/' + S + '/unsent/seen', { seen })).status`)
    assert.equal(await discard(), 'unsent')
    assert.ok((await agree()) < 300)
    await write('Written since' + run, 'only here\n')
    assert.equal(await discard(), 'unsent')
    assert.equal(titled(await page(`const { body } = await device('GET', '/spaces/' + S + '/pages'); return body.pages ?? body.items ?? body`), 'Thrown away' + run).length, 1)
    assert.ok((await agree()) < 300)
    assert.equal(await discard(), 'ok')
    await network(true)
    await signIn()
    assert.equal(titled(await pages(), 'Thrown away' + run).length, 0)
    assert.equal(titled(await pages(), 'Written since' + run).length, 0)
    assert.equal(await copy(), undefined)
    await keep()
  },
}

try {
  await network(true)
  end()
  start()
  const session = await page(`return ask('GET', '/api/session')`)
  if (!session.body.user) await signIn()
  if (!(await copy())) await keep()
  let failed = 0
  for (const [name, run] of Object.entries(cases)) {
    if (only.length && !only.includes(name)) continue
    try {
      await run()
      console.log(`ok   ${name}`)
    } catch (e) {
      failed++
      console.log(`FAIL ${name}: ${e.stack}`)
      await network(true)
    }
  }
  process.exitCode = failed ? 1 : 0
} finally { end() }
