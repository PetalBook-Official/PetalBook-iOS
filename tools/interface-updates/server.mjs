// The test server of docs/interface-updates.md: a signed list with one interface for the app, on this computer alone.
//   node tools/interface-updates/server.mjs [port] [--host] [--keys <folder>] [--api <origin>] [--dir <folder>]
//   --host   also listens on the local network, for a real device
//   --keys   keeps the test keys there for the next start. Else they are made anew and live in this process only
//   --api    passes /api on to a server on this computer, such as Core's sample server
//   --dir    serves what Core's tool made there (`ios.list` and `ios/*.zip`), and no offers and no keys of its own: the
//            app needs the public keys that the tool printed
// The app hears the public halves of the keys from the test.
//   /test/key, /test/reserve               the public keys, 64 hex digits
//   /test/offer?version=99999999.1&kind=good
//                                          offers an interface: good, web (vendor-web as it is), or one that never says
//                                          `app.ready`: silent or hang (its script never ends). &key=reserve signs with that
//                                          one. The app takes only a version above that in vendor-web/version.txt, a date
//   /test/asked                            what the app asked for since the last offer
import { execFileSync } from 'node:child_process'
import { createHash, createPrivateKey, createPublicKey, generateKeyPairSync, sign } from 'node:crypto'
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { createServer, request } from 'node:http'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { parseArgs } from 'node:util'

const here = import.meta.dirname
const { values: options, positionals } = parseArgs({
  allowPositionals: true,
  options: { host: { type: 'boolean' }, keys: { type: 'string' }, api: { type: 'string' }, dir: { type: 'string' } },
})
const port = Number(positionals[0] ?? 8431)

function fail(message) {
  console.error(message)
  process.exit(1)
}

/** A private key must never come near a repository. */
function outsideRepositories(folder) {
  let there = path.resolve(folder)
  while (!existsSync(there)) there = path.dirname(there)
  for (let at = realpathSync(there); ; at = path.dirname(at)) {
    if (existsSync(path.join(at, '.git'))) fail(`--keys: ${folder} is inside a git work tree`)
    if (at === path.dirname(at)) return folder
  }
}

function keyPair(name) {
  let privateKey
  if (options.keys === undefined) {
    privateKey = generateKeyPairSync('ed25519').privateKey
  } else {
    const file = path.join(outsideRepositories(options.keys), `${name}.pem`)
    mkdirSync(options.keys, { recursive: true, mode: 0o700 })
    if (!existsSync(file)) {
      writeFileSync(file, generateKeyPairSync('ed25519').privateKey.export({ type: 'pkcs8', format: 'pem' }), { mode: 0o600, flag: 'wx' })
    }
    chmodSync(file, 0o600)
    privateKey = createPrivateKey(readFileSync(file))
  }
  const hex = Buffer.from(createPublicKey(privateKey).export({ format: 'jwk' }).x, 'base64url').toString('hex')
  return { privateKey, hex }
}

const keys = options.dir === undefined ? { key: keyPair('key'), reserve: keyPair('reserve') } : {}

let api
if (options.api !== undefined) {
  api = new URL(options.api)
  if (api.protocol !== 'http:' || !/^(localhost|127\.\d+\.\d+\.\d+|\[::1\])$/.test(api.hostname)) {
    fail('--api takes an http address of this computer, such as http://localhost:5173')
  }
}

const files = new Map()
let asked = []

function pack(version, kind) {
  const folder = mkdtempSync(path.join(tmpdir(), 'interface-'))
  try {
    const from = path.join(folder, 'from')
    cpSync(path.join(here, kind === 'web' ? '../../vendor-web' : 'interface'), from, { recursive: true })
    if (kind !== 'web') {
      const then = {
        good: "petalbookShell.call('app.ready')",
        silent: '',
        hang: "fetch('/api/hangs')\nsetTimeout(() => { for (;;); }, 1000)",
      }
      writeFileSync(path.join(from, 'start.js'), `document.getElementById('name').textContent = 'Interface ${version}'\n${then[kind]}\n`)
    }
    execFileSync('zip', ['-qr', '../archive.zip', '.'], { cwd: from })
    return readFileSync(path.join(folder, 'archive.zip'))
  } finally {
    rmSync(folder, { recursive: true })
  }
}

function offer(version, kind, signer) {
  if (!/^\d+(\.\d+)*$/.test(version) || !['good', 'silent', 'hang', 'web'].includes(kind) || !Object.hasOwn(keys, signer)) return false
  const archive = pack(version, kind)
  const url = `/app/ui/ios/${version}.zip`
  const list = Buffer.from(JSON.stringify({
    platform: 'ios',
    serial: Math.floor(Date.now() / 1000),
    interfaces: [{ version, app: { from: '0.1.0' }, url, size: archive.length, sha256: createHash('sha256').update(archive).digest('hex') }],
  }))
  const signature = sign(null, list, keys[signer].privateKey).toString('base64')
  files.clear()
  files.set(url, archive).set('/app/ui/ios.list', Buffer.concat([Buffer.from(`${signature}\n`), list]))
  asked = []
  return true
}

/** Read at every request, so that the tool can be run again. */
function fromFolder(name) {
  const match = /^\/app\/ui\/(ios\.list|ios\/[\w.-]+\.zip)$/.exec(name)
  try {
    return match ? readFileSync(path.join(options.dir, match[1])) : undefined
  } catch {
    return undefined
  }
}

/** As it comes, both ways: an answer may go on for as long as the page listens. */
function passOn(req, res) {
  const upstream = request({
    hostname: api.hostname.replace(/^\[|\]$/g, ''),
    port: api.port || 80,
    path: req.url,
    method: req.method,
    headers: { ...req.headers, host: api.host },
  }, (answer) => {
    res.writeHead(answer.statusCode, answer.rawHeaders)
    res.flushHeaders()
    answer.pipe(res)
    answer.on('error', () => res.destroy())
  })
  upstream.on('error', () => {
    if (res.headersSent) return res.destroy()
    res.writeHead(502, { 'Content-Length': 0 })
    res.end()
  })
  res.on('close', () => upstream.destroy())
  req.pipe(upstream)
}

createServer((req, res) => {
  const url = URL.parse(req.url, 'http://localhost')
  const answer = (status, body) => {
    res.writeHead(status, { 'Content-Length': Buffer.byteLength(body) })
    res.end(body)
  }
  if (!url) return answer(400, '')
  if (url.pathname === '/test/key' && keys.key) return answer(200, keys.key.hex)
  if (url.pathname === '/test/reserve' && keys.reserve) return answer(200, keys.reserve.hex)
  if (url.pathname === '/test/asked') return answer(200, asked.join('\n'))
  if (url.pathname === '/test/offer') {
    const { version = '', kind = 'good', key = 'key' } = Object.fromEntries(url.searchParams)
    return answer(offer(version, kind, key) ? 200 : 400, '')
  }
  if (/^\/(app\/ui|api)\//.test(url.pathname)) {
    asked.push(url.pathname)
    console.log(url.pathname, req.headers['petalbook-client'])
  }
  if (api && url.pathname.startsWith('/api/')) return passOn(req, res)
  const file = options.dir === undefined ? files.get(url.pathname) : fromFolder(url.pathname)
  answer(file ? 200 : 404, file ?? '')
}).listen(port, options.host ? '0.0.0.0' : '127.0.0.1', () => {
  console.log(`http://localhost:${port}`, ...Object.entries(keys).map(([name, { hex }]) => ` ${name} ${hex}`))
  console.log(options.host ? 'Listening on the local network: everyone on it can reach this server.' : 'This computer only (--host: the local network).')
})
