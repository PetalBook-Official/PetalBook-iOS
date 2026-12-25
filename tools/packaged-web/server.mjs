// The test server of docs/packaged-web.md. It passes /api on to Core's sample data, adds what that lacks (a cookie,
// ranges, answers that never come), and serves the interface itself to compare with.
//   node tools/packaged-web/server.mjs <folder for results> [--host]
import { createHash } from 'node:crypto'
import { appendFileSync, createReadStream, existsSync, readFileSync, statSync } from 'node:fs'
import { createServer, request } from 'node:http'
import path from 'node:path'

const here = import.meta.dirname
const out = path.resolve(process.argv[2] ?? '.')
const host = process.argv.includes('--host') ? '0.0.0.0' : '127.0.0.1'
const web = path.join(here, '../../vendor-web')
const video = path.join(out, 'video.mp4')
const note = (o) => appendFileSync(path.join(out, 'results.jsonl'), JSON.stringify({ at: new Date().toISOString(), ...o }) + '\n')
const policy =
  "default-src 'self'; script-src 'self'; frame-src 'self'; img-src 'self' data: blob: https: http:; style-src 'self' 'unsafe-inline'; font-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
const types = { html: 'text/html; charset=utf-8', js: 'text/javascript; charset=utf-8', css: 'text/css; charset=utf-8', svg: 'image/svg+xml', png: 'image/png', woff2: 'font/woff2', webmanifest: 'application/manifest+json' }

// The same bytes as the page makes, so that both sides can say what the content should be.
const pattern = (n) => Buffer.from(Uint8Array.from({ length: n }, (_, i) => (i * 31 + (i >> 8) * 17) & 255))
const sha = (b) => createHash('sha256').update(b).digest('hex')
const json = (res, status, body, headers = {}) => {
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', ...headers })
  res.end(JSON.stringify(body))
}
const read = async (req) => Buffer.concat(await Array.fromAsync(req))
const file = (res, name) => {
  if (!existsSync(name) || !statSync(name).isFile()) return json(res, 404, {})
  res.writeHead(200, { 'Content-Type': types[path.extname(name).slice(1)] ?? 'application/octet-stream', 'Content-Length': statSync(name).size, 'Content-Security-Policy': policy, 'Cache-Control': 'no-cache' })
  createReadStream(name).pipe(res)
}

// The one file in a multipart body.
function part(body, type) {
  const boundary = /boundary=(.+)$/.exec(type)?.[1]
  if (!boundary) return null
  const start = body.indexOf('\r\n\r\n')
  const end = body.lastIndexOf(`\r\n--${boundary}--`)
  return start < 0 || end < 0 ? null : body.subarray(start + 4, end)
}

const cookies = { with: 0, without: 0 }
const png = readFileSync(path.join(here, '../../docs/m0/caret.png'))

const probe = {
  'POST /api/probe/login': (req, res) => json(res, 200, {}, { 'Set-Cookie': 'probe=secret; Path=/; HttpOnly; SameSite=Lax; Max-Age=86400' }),
  'GET /api/probe/whoami': (req, res) => json(res, 200, { cookie: /probe=secret/.test(req.headers.cookie ?? ''), origin: req.headers.origin ?? null, referer: req.headers.referer ?? null, site: req.headers['sec-fetch-site'] ?? null, ...cookies }),
  async 'POST /api/probe/upload'(req, res, url) {
    const type = req.headers['content-type'] ?? ''
    const body = await read(req)
    const content = type.startsWith('multipart/') ? (part(body, type) ?? Buffer.alloc(0)) : body
    const want = Number(url.searchParams.get('size'))
    json(res, 200, { received: content.length, whole: body.length, same: content.length === want && sha(content) === sha(pattern(want)), type, origin: req.headers.origin ?? null })
  },
  'GET /api/probe/events'(req, res, url) {
    res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' })
    res.write('retry: 1000\n\n')
    // Goes on after the last message the page had.
    let n = Number(req.headers['last-event-id'] ?? 0)
    const max = Number(url.searchParams.get('n') ?? 1e9)
    note({ check: 'events', what: 'connected', last: req.headers['last-event-id'] ?? null })
    const timer = setInterval(() => {
      res.write(`id: ${++n}\ndata: ${Date.now()}\n\n`)
      if (n >= max) clearInterval(timer)
    }, 1000)
    req.socket.on('close', () => (clearInterval(timer), note({ check: 'events', what: 'closed', sent: n })))
  },
  'GET /api/probe/video.mp4'(req, res) {
    const size = statSync(video).size
    const range = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range ?? '')
    note({ check: 'video', range: req.headers.range ?? null })
    if (!range) {
      res.writeHead(200, { 'Content-Type': 'video/mp4', 'Content-Length': size, 'Accept-Ranges': 'bytes' })
      return createReadStream(video).pipe(res)
    }
    const from = range[1] ? Number(range[1]) : size - Number(range[2])
    const to = range[1] && range[2] ? Math.min(Number(range[2]), size - 1) : size - 1
    res.writeHead(206, { 'Content-Type': 'video/mp4', 'Content-Length': to - from + 1, 'Content-Range': `bytes ${from}-${to}/${size}`, 'Accept-Ranges': 'bytes' })
    createReadStream(video, { start: from, end: to }).pipe(res)
  },
  'GET /api/probe/image.png': (req, res) => (res.writeHead(200, { 'Content-Type': 'image/png', 'Content-Length': png.length }), res.end(png)),
  'GET /api/probe/page.html': (req, res) => (res.writeHead(200, { 'Content-Type': 'text/html' }), res.end('<h1>served as a page</h1>')),
  'GET /api/probe/file.bin': (req, res) => (res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': 300_000, 'Content-Disposition': 'attachment; filename="probe.bin"' }), res.end(pattern(300_000))),
  'GET /api/probe/redirect': (req, res) => (res.writeHead(302, { Location: '/api/probe/whoami?followed' }), res.end()),
  // Never an answer, or never the rest of one.
  'GET /api/probe/stall': (req) => req.socket.on('close', () => note({ check: 'stall', what: 'the app let go' })),
  'GET /api/probe/stall-body': (req, res) => (res.writeHead(200, { 'Content-Type': 'text/plain', 'Content-Length': 1000 }), res.write('half')),
  'GET /api/probe/break': (req, res) => (res.writeHead(200, { 'Content-Type': 'text/plain', 'Content-Length': 1_000_000 }), res.write(Buffer.alloc(500_000)), setTimeout(() => req.socket.destroy(), 300)),
  'POST /api/probe/report': async (req, res) => (note(JSON.parse(await read(req))), json(res, 200, {})),
}
probe['POST /probe/report'] = probe['POST /api/probe/report']

// Everything else of /api is Core's sample data. Signing in there also sets a cookie; later requests should carry it.
function pass(req, res) {
  const signed = /petalbook_session=1/.test(req.headers.cookie ?? '')
  cookies[signed ? 'with' : 'without']++
  const on = request({ host: 'localhost', port: 5173, path: req.url, method: req.method, headers: req.headers }, (from) => {
    const headers = { ...from.headers }
    if (req.method === 'POST' && /login/.test(req.url) && from.statusCode < 300) headers['set-cookie'] = 'petalbook_session=1; Path=/; HttpOnly; SameSite=Lax; Max-Age=86400'
    // What was saved reached the server.
    if (!['GET', 'HEAD'].includes(req.method)) note({ check: 'write', method: req.method, path: req.url.split('?')[0].replace(/[^/]{12,}/g, '…'), status: from.statusCode, size: Number(req.headers['content-length'] ?? 0) })
    res.writeHead(from.statusCode, headers)
    from.pipe(res)
  })
  on.on('error', () => (res.headersSent ? res.destroy() : json(res, 502, {})))
  res.on('close', () => on.destroy())
  req.pipe(on)
}

createServer((req, res) => {
  const url = new URL(req.url, 'http://x')
  const run = probe[`${req.method} ${url.pathname}`]
  if (run) return run(req, res, url)
  if (url.pathname.startsWith('/api/')) return pass(req, res)
  const name = path.normalize(url.pathname)
  if (name.startsWith('/probe/')) return file(res, path.join(here, name === '/probe/' ? '/probe/index.html' : name))
  file(res, path.join(web, path.extname(name) ? name : '/index.html'))
}).listen(5180, host, () => console.log(`ready on ${host}:5180`))
