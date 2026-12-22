// The most memory of the app and of WebKit's processes during each upload, from a trace of Instruments' Activity
// Monitor (physical footprint, the measure iOS judges a process by):
//
//   xcrun xctrace record --device <id> --template 'Activity Monitor' --all-processes --output memory.trace
//   node tools/uploads/memory.mjs memory.trace <results folder>/results.jsonl
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'

const [trace, results] = process.argv.slice(2)
if (!results) throw new Error('usage: memory.mjs <trace> <results.jsonl>')
const xctrace = (...args) => execFileSync('xcrun', ['xctrace', 'export', '--input', trace, ...args], { maxBuffer: 1 << 30 }).toString()

const start = Date.parse(xctrace('--toc').match(/<start-date>([^<]+)<\/start-date>/)[1])
const xml = xctrace('--xpath', '/trace-toc/run/data/table[@schema="sysmon-process"]')
const columns = [...xml.matchAll(/<mnemonic>([^<]+)<\/mnemonic>/g)].map((m) => m[1])

// A cell is written once with an id and referred to after that.
const known = new Map()
const samples = []
for (const [, row] of xml.matchAll(/<row>(.*?)<\/row>/gs)) {
  const cells = []
  let depth = 0
  for (const [, closing, tag, attributes, empty, text] of row.matchAll(/<(\/?)([\w-]+)([^>]*?)(\/?)>([^<]*)/g)) {
    if (closing) { depth--; continue }
    const ref = attributes.match(/\bref="(\d+)"/)?.[1]
    const cell = ref ? known.get(ref) : { text, fmt: attributes.match(/\bfmt="([^"]*)"/)?.[1] }
    const id = attributes.match(/\bid="(\d+)"/)?.[1]
    if (id) known.set(id, cell)
    if (depth === 0) cells.push(tag === 'sentinel' ? undefined : cell)
    if (!empty) depth++
  }
  const value = (name) => cells[columns.indexOf(name)]
  const process = value('process')?.fmt
  const bytes = Number(value('memory-physical-footprint')?.text)
  if (/^(PetalBook|com\.apple\.WebKit\.)/.test(process ?? '') && bytes) {
    samples.push({ at: start + Number(value('time').text) / 1e6, process, mb: bytes / 1048576 })
  }
}

const lines = readFileSync(results, 'utf8').trim().split('\n').map((l) => JSON.parse(l))
let from
for (const line of lines) {
  if (line.check === 'started') from = line
  if (line.check !== 'result' || !from) continue
  const [a, b] = [Date.parse(from.at), Date.parse(line.at)]
  console.log(`${line.as} (${line.outcome}); the page's web process is ${line.webPid}`)
  for (const name of new Set(samples.map((s) => s.process))) {
    const of = samples.filter((s) => s.process === name)
    const during = of.filter((s) => s.at >= a && s.at <= b)
    if (!during.length) continue
    const before = of.filter((s) => s.at < a).at(-1)?.mb
    console.log(`  ${name}: ${before?.toFixed(0) ?? '?'} MB before, ${Math.max(...during.map((s) => s.mb)).toFixed(0)} MB at most`)
  }
  from = undefined
}
