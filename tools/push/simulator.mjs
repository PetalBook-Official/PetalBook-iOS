// Pushes to a booted simulator and says what the system then shows, the notification service extension included. The keys
// are made up here and put in by a door of Debug builds (DebugActions.swift); no server and no Apple service takes part.
//
//   xcodebuild build -project PetalBook.xcodeproj -scheme PetalBook -destination "id=$UDID" -derivedDataPath build/sim
//   node tools/push/simulator.mjs $UDID build/sim/Build/Products/Debug-iphonesimulator/PetalBook.app
//
// The app is removed from that simulator first. Where `simctl push` puts a notice into the list without starting the
// extension (as with iOS 27.2), the two notices with details that can be opened keep the sentence, and the script says so
// and ends with 2. The same where it refuses a silent push.
import { createCipheriv, createECDH, hkdfSync, randomBytes } from 'node:crypto'
import { execFileSync, spawn } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { strict as assert } from 'node:assert'

const [device, built] = process.argv.slice(2)
if (!device || !built) throw new Error('node tools/push/simulator.mjs <udid> <PetalBook.app>')
const APP = 'app.petalbook.ios'
const simctl = (...args) => execFileSync('xcrun', ['simctl', ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] })
const stop = () => { try { simctl('terminate', device, APP) } catch {} }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

/** A pair and a secret, as the app makes them. */
const keys = () => { const own = createECDH('prime256v1'); own.generateKeys(); return { private: own.getPrivateKey(), public: own.getPublicKey(), auth: randomBytes(16) } }
const padded = (b) => Buffer.concat([Buffer.alloc(32 - b.length), b])

/** RFC 8291, one record. */
const seal = (plain, to) => {
  const own = createECDH('prime256v1'), salt = randomBytes(16), from = own.generateKeys()
  const ikm = hkdfSync('sha256', own.computeSecret(to.public), to.auth, Buffer.concat([Buffer.from('WebPush: info\0'), to.public, from]), 32)
  const derived = (info, length) => Buffer.from(hkdfSync('sha256', ikm, salt, info, length))
  const cipher = createCipheriv('aes-128-gcm', derived('Content-Encoding: aes128gcm\0', 16), derived('Content-Encoding: nonce\0', 12))
  const size = Buffer.alloc(4)
  size.writeUInt32BE(4096)
  return Buffer.concat([salt, size, Buffer.from([from.length]), from, cipher.update(Buffer.from(plain + '\u0002')), cipher.final(), cipher.getAuthTag()]).toString('base64url')
}

/** Starts the app and waits for a line of its output that starts so. */
const launch = (args, line) => new Promise((done, fail) => {
  stop()
  const child = spawn('xcrun', ['simctl', 'launch', '--console-pty', device, APP, ...args])
  let said = ''
  const late = setTimeout(() => { child.kill(); fail(new Error('the app did not say ' + line)) }, 60_000)
  child.stdout.on('data', (d) => {
    said += d
    const found = said.split('\n').find((l) => l.startsWith(line) && said.includes(l + '\n'))
    if (!found) return
    clearTimeout(late)
    child.kill()
    done(found.slice(line.length).trim())
  })
})
const shown = async () => JSON.parse(await launch(['-PBPushReport', 'YES'], 'PBPUSH shown '))

const folder = mkdtempSync(join(tmpdir(), 'push-'))
const push = (payload) => {
  const file = join(folder, 'one.apns')
  writeFileSync(file, JSON.stringify(payload))
  simctl('push', device, APP, file)
}
const SENTENCE = 'New share or invitation'
const message = (n, e, more = {}) => ({ aps: { alert: { body: SENTENCE }, category: 'shares', sound: 'default', ...(e ? { 'mutable-content': 1 } : {}) }, n, g: 'shares', ...(e ? { e } : {}), ...more })

try {
  try { simctl('uninstall', device, APP) } catch {}
  simctl('install', device, built)
  const own = keys(), other = keys()
  const said = await launch(['-PBPushKeys', Buffer.concat([padded(own.private), own.public, own.auth]).toString('base64url')], 'PBPUSH keys ')
  assert.equal(said, 'true allowed true')
  stop()
  const sealed = (n, title, body, to = own) => seal(JSON.stringify({ n, title, ...(body === undefined ? {} : { body }) }), to)
  const cases = {
    'a title and a body': [message('n1', sealed('n1', 'Water the seedlings', 'Garden')), ['Water the seedlings', 'Garden']],
    'a title alone': [message('n2', sealed('n2', 'Ben shared “Roses” with you')), ['Ben shared “Roses” with you', '']],
    'no details': [message('n3'), ['', SENTENCE]],
    'details of another notice': [message('n4', sealed('n9', 'Not to be shown', '')), ['', SENTENCE]],
    'other keys': [message('n5', sealed('n5', 'Not to be shown', '', other)), ['', SENTENCE]],
    'damaged details': [message('n6', 'AAAA'), ['', SENTENCE]],
    'no title': [message('n7', sealed('n7', '', 'Not to be shown')), ['', SENTENCE]],
  }
  for (const [payload] of Object.values(cases)) { push(payload); await sleep(1500) }
  await sleep(3000)
  const list = await shown()
  const isRun = list.some((l) => l.title !== '')
  let wrong = 0, unseen = 0
  for (const [name, [payload, [title, body]]] of Object.entries(cases)) {
    const one = list.find((l) => l.n === payload.n)
    const ok = one && one.title === title && one.body === body && one.category === 'shares'
    const skipped = !ok && !isRun && one?.body === SENTENCE
    if (skipped) unseen++
    else wrong += !ok
    console.log(`${ok ? 'ok  ' : skipped ? '--  ' : 'FAIL'} ${name}: ${one ? JSON.stringify([one.title, one.body]) : 'not in the list'}`)
  }
  if (!isRun) console.log('the extension was not started: nothing is shown of what it would open, and the other lines say nothing of it')
  // The silent one, to the app as it runs.
  stop()
  simctl('launch', device, APP, '-PBPushReport', 'YES')
  await sleep(3000)
  try {
    push({ aps: { 'content-available': 1 }, read: ['n1', 'n2'] })
    await sleep(5000)
    const left = (await shown()).map((l) => l.n).sort()
    const ok = JSON.stringify(left) === JSON.stringify(['n3', 'n4', 'n5', 'n6', 'n7'])
    wrong += !ok
    console.log(`${ok ? 'ok  ' : 'FAIL'} what was read elsewhere is taken away: ${left.join(' ')} are left`)
  } catch (error) {
    if (!String(error.stderr).includes('UNErrorDomain')) throw error
    unseen++
    console.log('--   a silent push: simctl refuses it')
  }
  process.exitCode = wrong ? 1 : unseen ? 2 : 0
} finally {
  stop()
  rmSync(folder, { recursive: true, force: true })
}
