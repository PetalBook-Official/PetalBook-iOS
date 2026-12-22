// The test server of docs/interface-updates.md: a signed list with one interface for the app, on this computer alone.
//   node tools/interface-updates/server.mjs [port]
// The key is made at the start and lives in this process only. The app hears its public half from the test.
//   /test/key                              the public key, 64 hex digits
//   /test/offer?version=0.1.5&kind=good    offers an interface: good, web (vendor-web as it is), or one that never says
//                                          `app.ready`: silent or hang (its script never ends)
//   /test/asked                            what the app asked for since the last offer
import { execFileSync } from 'node:child_process'
import { createHash, generateKeyPairSync, sign } from 'node:crypto'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import path from 'node:path'

const here = import.meta.dirname
const port = Number(process.argv[2] ?? 8431)
const { publicKey, privateKey } = generateKeyPairSync('ed25519')
const key = Buffer.from(publicKey.export({ format: 'jwk' }).x, 'base64url').toString('hex')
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

function offer(version, kind) {
  if (!/^\d+(\.\d+)*$/.test(version) || !['good', 'silent', 'hang', 'web'].includes(kind)) return false
  const archive = pack(version, kind)
  const url = `/app/ui/ios/${version}.zip`
  const list = Buffer.from(JSON.stringify({
    platform: 'ios',
    serial: Math.floor(Date.now() / 1000),
    interfaces: [{ version, app: { from: '0.1.0' }, url, size: archive.length, sha256: createHash('sha256').update(archive).digest('hex') }],
  }))
  files.clear()
  files.set(url, archive).set('/app/ui/ios.json', list).set('/app/ui/ios.json.sig', sign(null, list, privateKey))
  asked = []
  return true
}

createServer((req, res) => {
  const url = new URL(req.url, 'http://localhost')
  const answer = (status, body) => {
    res.writeHead(status, { 'Content-Length': Buffer.byteLength(body) })
    res.end(body)
  }
  if (url.pathname === '/test/key') return answer(200, key)
  if (url.pathname === '/test/asked') return answer(200, asked.join('\n'))
  if (url.pathname === '/test/offer') return answer(offer(url.searchParams.get('version') ?? '', url.searchParams.get('kind') ?? 'good') ? 200 : 400, '')
  if (/^\/(app\/ui|api)\//.test(url.pathname)) {
    asked.push(url.pathname)
    console.log(url.pathname, req.headers['petalbook-client'])
  }
  const file = files.get(url.pathname)
  answer(file ? 200 : 404, file ?? '')
}).listen(port, '127.0.0.1', () => console.log(`http://localhost:${port}  key ${key}`))
