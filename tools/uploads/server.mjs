// The line between the app and a PetalBook server, for the upload checks (docs/plan.md, section 8):
//
//   node tools/uploads/server.mjs <results folder> <files folder> [--listen address] [--port 5181]
//        [--server http://127.0.0.1:5182] [--only address]
//
// `/api/...` goes to the server unchanged, but for `Host` and `Origin`, which name the server itself. The body of a
// page's upload is counted, hashed and, when the app asks for it, slowed down. `/probe/...` gives the app the made
// files and takes what it reports; both are written to <results folder>/results.jsonl.
//
// It listens on this computer only. For a device give `--listen` the Mac's address and `--only` the device's: nobody
// else is answered, and without `--only` it does not start there. The server itself stays on this computer either way.
// The line to the device is plain http: the password and the session can be read on the network. Use an account made
// for this alone, on a network you trust.
import { createHash } from 'node:crypto'
import { appendFileSync, createReadStream, mkdirSync, statSync } from 'node:fs'
import { createServer, request } from 'node:http'
import { join } from 'node:path'
import { Transform } from 'node:stream'
import { parseArgs } from 'node:util'

const { values, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    listen: { type: 'string', default: '127.0.0.1' },
    port: { type: 'string', default: '5181' },
    server: { type: 'string', default: 'http://127.0.0.1:5182' },
    only: { type: 'string' },
  },
})
const [results, files] = positionals
if (!results || !files) throw new Error('usage: server.mjs <results folder> <files folder>')
if (!values.only && !['127.0.0.1', '::1', 'localhost'].includes(values.listen)) {
  throw new Error('--listen with an address of the network needs --only, the one device to answer')
}
mkdirSync(results, { recursive: true })
const upstream = new URL(values.server)

// Bytes a second for uploads; 0 is as fast as it goes.
let rate = 0
// The uploads since the last reset, the newest last.
let uploads = []

const record = (value) => {
  const line = JSON.stringify({ at: new Date().toISOString(), ...value })
  appendFileSync(join(results, 'results.jsonl'), line + '\n')
  console.log(line)
}
const state = () => {
  const last = uploads.at(-1)
  return {
    rate,
    attempts: uploads.length,
    received: last?.received ?? 0,
    total: last?.total ?? 0,
    status: last?.status ?? null,
    ended: last?.ended ?? null,
  }
}

// Slows chunk by chunk, not on average since the start: a line that stood still does not rush to catch up.
const slowed = (upload, hash) => {
  let free = Date.now()
  return new Transform({
    transform(chunk, _, done) {
      upload.received += chunk.length
      hash.update(chunk)
      free = rate ? Math.max(free, Date.now() - 100) + (chunk.length / rate) * 1000 : Date.now()
      setTimeout(() => done(null, chunk), Math.max(0, free - Date.now()))
    },
  })
}

function forward(req, res, { pathname, search, searchParams }) {
  const headers = { ...req.headers, host: upstream.host }
  if (headers.origin) headers.origin = upstream.origin
  // Never the host a request names: only its path and query, at the one server.
  const to = request(upstream.origin + pathname + search, { method: req.method, headers }, (answer) => {
    res.writeHead(answer.statusCode, answer.headers)
    answer.pipe(res)
    if (upload) {
      upload.status = answer.statusCode
      let text = ''
      answer.on('data', (d) => (text.length < 2000 ? (text += d) : 0))
      answer.on('end', () => (upload.answer = text))
    }
  })
  to.on('error', (error) => {
    if (upload) upload.error = error.message
    res.destroy()
  })
  let upload
  if (req.method === 'POST' && /^\/api\/spaces\/[^/]+\/pages\/[^/]+\/assets$/.test(pathname)) {
    const hash = createHash('sha256')
    const began = Date.now()
    upload = { name: searchParams.get('name'), total: Number(req.headers['content-length'] ?? -1), received: 0, status: null }
    uploads.push(upload)
    record({ check: 'upload began', name: upload.name, total: upload.total, attempt: uploads.length, rate })
    // What moved in each second, to tell a line that stood still from one that did not.
    const seconds = []
    const tick = setInterval(() => seconds.push(upload.received), 1000)
    res.on('close', () => {
      clearInterval(tick)
      upload.ended = res.writableFinished ? 'answered' : 'cut off'
      const whole = upload.received === upload.total
      record({
        check: 'upload ended', name: upload.name, total: upload.total, received: upload.received, status: upload.status,
        ended: upload.ended, ms: Date.now() - began, sha256: whole ? hash.digest('hex') : null,
        answer: upload.answer, error: upload.error, receivedEachSecond: seconds,
      })
      if (!res.writableFinished) to.destroy()
    })
    req.pipe(slowed(upload, hash)).pipe(to)
    return
  }
  res.on('close', () => res.writableFinished || to.destroy())
  req.pipe(to)
}

async function body(req) {
  const parts = []
  for await (const part of req) parts.push(part)
  return JSON.parse(Buffer.concat(parts).toString() || '{}')
}

const server = createServer(async (req, res) => {
  const from = req.socket.remoteAddress.replace(/^::ffff:/, '')
  if (values.only && from !== values.only && from !== '127.0.0.1' && from !== values.listen) {
    record({ check: 'refused', from: 'another address' })
    return req.socket.destroy()
  }
  // An address with a host of its own, `http://…`, `//…` or `/\\…`, is not for this server.
  const url = /^\/(?![/\\])/.test(req.url) && URL.canParse(req.url, 'http://x') ? new URL(req.url, 'http://x') : null
  if (!url) return res.writeHead(400).end()
  const { pathname } = url
  if (pathname.startsWith('/api/')) return forward(req, res, url)
  const json = (value) => res.writeHead(200, { 'Content-Type': 'application/json' }).end(JSON.stringify(value))
  try {
    if (pathname === '/probe/status') return json(state())
    if (pathname === '/probe/reset') {
      rate = Number((await body(req)).rate ?? 0)
      uploads = []
      return json(state())
    }
    if (pathname === '/probe/report') {
      // What had arrived at this moment goes with it: the app cannot know.
      record({ ...(await body(req)), line: { received: state().received, total: state().total, attempts: uploads.length } })
      return json({})
    }
    const name = pathname.match(/^\/probe\/files\/([A-Za-z0-9._-]+)$/)?.[1]
    if (name) {
      const file = join(files, name)
      res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': statSync(file).size })
      return createReadStream(file).pipe(res)
    }
    res.writeHead(404).end()
  } catch (error) {
    res.writeHead(500).end(error.message)
  }
})
// A slowed upload takes longer than Node waits for a request by itself.
server.requestTimeout = 0
server.listen(Number(values.port), values.listen, () => console.log(`http://${values.listen}:${values.port} -> ${upstream.origin}`))
