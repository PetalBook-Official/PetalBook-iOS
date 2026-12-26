// The server for EngineTests: a real PetalBook server on this Mac with a made-up person and a new space, gone when this
// stops. In front of it stands a network that a test can take away.
//   node tools/engine/server.mjs <the server's program> [so many more pages of 5 KB, to measure with]
//   GET  /test           the person, the space and a page in it
//   GET  /test/token     an access token of the person's sign-in; ?fresh=1 for another one
//   POST /test/network   ?on=0 and nothing gets through any more; ?on=1
import { spawn } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { mkdtempSync, rmSync } from 'node:fs'
import { createServer, request } from 'node:http'
import { tmpdir } from 'node:os'
import path from 'node:path'

const program = path.resolve(process.argv[2] ?? '')
const more = Number(process.argv[3] ?? 0)
const port = 8097
const origin = `http://127.0.0.1:${port}`
const behind = 8098
const dir = mkdtempSync(path.join(tmpdir(), 'engine-server-'))
const password = randomBytes(18).toString('base64url')
let server
process.on('exit', () => {
  server?.kill()
  rmSync(dir, { recursive: true, force: true })
})
for (const s of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(s, () => process.exit(0))

const run = (...args) => {
  const p = spawn(program, args, { stdio: ['pipe', 'ignore', 'inherit'] })
  return { p, end: new Promise((ok, no) => p.on('error', no).on('exit', (code) => (code ? no(new Error(`${args[0]}: ${code}`)) : ok()))) }
}
const add = run('user', 'add', '--data', dir, '--name', 'Edith', '--username', 'edith', '--admin')
add.p.stdin.end(password + '\n')
await add.end
server = run('serve', '--data', dir, '--listen', `127.0.0.1:${behind}`, '--public-url', origin).p
server.on('exit', (code) => { if (code !== null) process.exit(1) })

let online = true
createServer(async (req, res) => {
  const url = new URL(req.url, origin)
  const say = (body) => res.writeHead(200, { 'Content-Type': 'application/json' }).end(JSON.stringify(body))
  try {
    if (url.pathname === '/test') return say(await made)
    if (url.pathname === '/test/token') return say({ token: await token(url.searchParams.has('fresh')) })
    if (url.pathname === '/test/network') return say({ online: (online = url.searchParams.get('on') !== '0') })
  } catch (e) {
    console.error(e)
    return res.writeHead(500).end()
  }
  if (!online) return req.socket.destroy()
  const to = request({ port: behind, host: '127.0.0.1', method: req.method, path: req.url, headers: req.headers }, (answer) => {
    res.writeHead(answer.statusCode, answer.headers)
    answer.pipe(res)
  })
  to.on('error', () => req.socket.destroy())
  req.pipe(to)
}).listen(port, '127.0.0.1')

const ask = async (route, body, headers = {}) => {
  const form = body instanceof URLSearchParams
  const r = await fetch(`http://127.0.0.1:${behind}${route}`, {
    method: body ? 'POST' : 'GET',
    headers: { Origin: origin, ...(form || !body ? {} : { 'Content-Type': 'application/json' }), ...headers },
    body: form ? body : body && JSON.stringify(body),
  })
  const text = await r.text()
  if (!r.ok) throw new Error(`${route}: ${r.status} ${text}`)
  return { body: text ? JSON.parse(text) : {}, cookie: r.headers.getSetCookie().map((c) => c.split(';')[0]).join('; ') }
}

// The sign-in of an app, as Core's docs/api.md has it.
let signIn
async function token(fresh) {
  if (!signIn) {
    const { secret } = (await ask('/api/app/signin', { client: 'ios', os: 'ios', deviceName: 'A test' })).body
    const { cookie } = await ask('/api/login', { identifier: 'edith', password }, { 'PetalBook-Signin': secret })
    signIn = (await ask('/api/app/signin/finish', {}, { 'PetalBook-Signin': secret, Cookie: cookie })).body
    signIn.at = Date.now()
  } else if (fresh || Date.now() - signIn.at > 300_000) {
    signIn = (await ask('/oauth/token', new URLSearchParams({ grant_type: 'refresh_token', client_id: `${origin}/oauth/clients/ios`, refresh_token: signIn.refresh_token }))).body
    signIn.at = Date.now()
  }
  return signIn.access_token
}

const made = (async () => {
  for (let i = 0; ; i++) {
    try { await fetch(`http://127.0.0.1:${behind}/api/session`); break } catch (e) { if (i > 100) throw e }
    await new Promise((go) => setTimeout(go, 100))
  }
  const { cookie } = await ask('/api/login', { identifier: 'edith', password })
  const person = (await ask('/api/session', null, { Cookie: cookie })).body.user.id
  const space = (await ask('/api/spaces', { name: 'Garden' }, { Cookie: cookie })).body.id
  // Longer than what waits in any buffer on the way.
  const body = 'The heliotrope grows.\n\n'.repeat(40_000)
  const page = (await ask(`/api/spaces/${space}/pages`, { meta: { title: 'Heliotrope' }, body }, { Cookie: cookie })).body.id
  for (let n = 1, k = 0; n <= more; n++) {
    let text = ''
    while (text.length < 5000) text += `Paragraph ${(k++ * 7919) % 99991} speaks of marigold ${(k * 31) % 997} and fern ${(k * 17) % 1009}.\n\n`
    await ask(`/api/spaces/${space}/pages`, { meta: { title: `Page ${n}` }, body: text }, { Cookie: cookie })
  }
  return { origin, person, name: 'Edith', space, page, word: 'heliotrope', times: 40_000 }
})()
await made
console.log(`ready: ${origin}`)
