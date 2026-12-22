// Reads the results of the upload checks and looks for every upload in the server's data, by SHA-256:
//
//   node tools/uploads/results.mjs <results folder> <files folder> <server data folder>
import { createHash } from 'node:crypto'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'

const [results, files, data] = process.argv.slice(2)
if (!data) throw new Error('usage: results.mjs <results folder> <files folder> <server data folder>')

const sha = (file) => createHash('sha256').update(readFileSync(file)).digest('hex')
const all = (folder) => readdirSync(folder, { withFileTypes: true }).flatMap((e) =>
  e.isDirectory() ? (e.name === '.git' ? [] : all(join(folder, e.name))) : e.isFile() ? [join(folder, e.name)] : [])
const stored = all(data)
const made = Object.fromEntries(['photo.jpg', 'clip.mp4', 'large.bin'].map((n) => [sha(join(files, n)), n]))

const lines = readFileSync(join(results, 'results.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l))
for (const l of lines) {
  if (l.check === 'upload ended') {
    // The file the server says it made, by its path in the space.
    const path = l.answer && l.status < 300 ? JSON.parse(l.answer).path : null
    const file = path && stored.find((f) => f.endsWith(path))
    console.log(`upload ${l.name}: ${l.received} of ${l.total} bytes, ${l.ended}, status ${l.status}, ${l.ms} ms`)
    console.log(`  stored with the bytes that were sent: ${!file ? 'no file' : sha(file) === l.sha256 ? `yes, ${path}` : `NO, ${path} differs`}`)
    if (l.sha256) console.log(`  sent: ${made[l.sha256] ? 'the bytes of ' + made[l.sha256] : 'not a made file as it is (Core recompresses a large picture)'}`)
    // Twice the same size in a row: nothing arrived in that second.
    const still = l.receivedEachSecond.filter((n, i, a) => i && n === a[i - 1] && n < l.total).length
    console.log(`  seconds in which nothing arrived: ${still} of ${l.receivedEachSecond.length}`)
  } else if (l.check === 'not made') {
    console.log(`not made: ${l.error}`)
  } else if (l.check === 'result') {
    const { at, line, check, ...rest } = l
    console.log(`result ${JSON.stringify(rest)}`)
  } else if (l.check === 'left' || l.check === 'returned') {
    console.log(`${l.at} ${l.check}: ${l.line?.received ?? ''} of ${l.line?.total ?? ''} bytes had arrived`)
  }
}
