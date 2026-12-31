// store.mjs against a small App Store Connect of its own: node --test tools/release/*.test.mjs
import assert from 'node:assert/strict'
import { createPublicKey, generateKeyPairSync, verify } from 'node:crypto'
import { createServer } from 'node:http'
import { after, test } from 'node:test'
import { Api, bundle, check, newsOf, review, testers, token } from './store.mjs'

const { privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })
const credentials = { keyId: 'KEY', issuer: 'ISSUER', key: privateKey.export({ type: 'pkcs8', format: 'pem' }) }
const version = '1.2.0'
const build = '202612310405.7'
const wait = { every: 1, until: 200 }
const text = 'For everybody.\n\n## en-US\nFaster.\n\n## zh-Hans\n更快。\n'

const servers = []
after(() => servers.forEach((s) => s.close()))

/** What Apple holds. `changes` is every request that was not a GET. */
async function store(given = {}) {
  const state = { builds: [], uploads: [], groups: [{ id: 'g1', internal: true, all: false, builds: [] }], versions: [], submissions: [], changes: [], failures: 0, ...given }
  const locales = ['en-US', 'zh-Hans']
  const routes = [
    ['GET', /^\/v1\/apps$/, () => [{ id: 'app', attributes: { bundleId: bundle } }]],
    ['GET', /^\/v1\/builds$/, (_, query) => {
      assert.equal(query.get('filter[app]'), 'app')
      assert.equal(query.get('filter[version]'), build)
      assert.equal(query.get('filter[preReleaseVersion.version]'), version)
      return state.builds.length > 1 ? [state.builds.shift()] : state.builds
    }],
    ['GET', /^\/v1\/apps\/app\/buildUploads$/, (_, query) => {
      assert.equal(query.get('filter[cfBundleVersion]'), build)
      assert.equal(query.get('filter[cfBundleShortVersionString]'), version)
      return state.uploads.map((s) => ({ id: 'u', attributes: { state: { state: s, errors: [{ code: '90', description: 'no icon' }] } } }))
    }],
    ['GET', /^\/v1\/apps\/app\/betaGroups$/, () => state.groups.map((g) => ({ id: g.id, attributes: { isInternalGroup: g.internal, hasAccessToAllBuilds: g.all } }))],
    ['GET', /^\/v1\/betaGroups\/(\w+)\/relationships\/builds$/, ([id]) => state.groups.find((g) => g.id === id).builds.map((b) => ({ id: b }))],
    ['POST', /^\/v1\/betaGroups\/(\w+)\/relationships\/builds$/, ([id], _, body) => { state.groups.find((g) => g.id === id).builds.push(body.data[0].id) }],
    ['GET', /^\/v1\/apps\/app\/appStoreVersions$/, (_, query) => (assert.equal(query.get('filter[platform]'), 'IOS'), state.versions).map((v) => ({ id: v.id, attributes: { versionString: v.version, appVersionState: v.state } }))],
    ['GET', /^\/v1\/appStoreVersions\/(\w+)\/build$/, ([id]) => { const v = state.versions.find((x) => x.id === id); return v.build ? { id: v.build } : null }],
    ['POST', /^\/v1\/appStoreVersions$/, (_, __, { data }) => {
      state.versions.push({ id: 'new', version: data.attributes.versionString, release: data.attributes.releaseType, state: 'PREPARE_FOR_SUBMISSION', build: data.relationships.build.data.id })
      return { id: 'new' }
    }],
    ['PATCH', /^\/v1\/appStoreVersions\/(\w+)$/, ([id], _, { data }) => {
      Object.assign(state.versions.find((v) => v.id === id), { version: data.attributes.versionString, release: data.attributes.releaseType, build: data.relationships.build.data.id })
      return { id }
    }],
    ['GET', /^\/v1\/appStoreVersions\/(\w+)\/appStoreVersionLocalizations$/, () => locales.map((locale) => ({ id: locale, attributes: { locale } }))],
    ['PATCH', /^\/v1\/appStoreVersionLocalizations\/([\w-]+)$/, ([id]) => ({ id })],
    ['GET', /^\/v1\/reviewSubmissions$/, (_, query) => state.submissions.filter((s) => query.get('filter[state]').split(',').includes(s.state)).map((s) => ({ id: s.id, attributes: { state: s.state } }))],
    ['POST', /^\/v1\/reviewSubmissions$/, () => { state.submissions.push({ id: 's', state: 'READY_FOR_REVIEW', items: [] }); return { id: 's' } }],
    ['GET', /^\/v1\/reviewSubmissions\/(\w+)\/items$/, ([id], query) => state.submissions.find((s) => s.id === id).items.map((v) => ({ id: 'i', relationships: { appStoreVersion: query.get('include') === 'appStoreVersion' ? { data: { id: v } } : {} } }))],
    ['POST', /^\/v1\/reviewSubmissionItems$/, (_, __, { data }) => {
      const v = data.relationships.appStoreVersion.data.id
      state.submissions.find((s) => s.id === data.relationships.reviewSubmission.data.id).items.push(v)
      state.versions.find((x) => x.id === v).state = 'READY_FOR_REVIEW'
      return { id: 'i' }
    }],
    ['PATCH', /^\/v1\/reviewSubmissions\/(\w+)$/, ([id], _, { data }) => {
      assert.equal(data.attributes.submitted, true)
      const s = state.submissions.find((x) => x.id === id)
      s.state = 'WAITING_FOR_REVIEW'
      state.versions.find((v) => v.id === s.items[0]).state = 'WAITING_FOR_REVIEW'
      return { id }
    }],
  ]
  const server = createServer(async (request, answer) => {
    let body = ''
    for await (const part of request) body += part
    const url = new URL(request.url, 'http://x')
    const reply = (code, value) => answer.writeHead(code, { 'Content-Type': 'application/json' }).end(value === undefined ? undefined : JSON.stringify(value))
    if (!request.headers.authorization?.startsWith('Bearer ')) return reply(401, { errors: [{ code: 'NOT_AUTHORIZED', title: 'no key' }] })
    if (state.failures > 0) { state.failures--; return reply(500, {}) }
    const at = `${request.method} ${url.pathname}`
    if (request.method !== 'GET') {
      state.changes.push(at)
      if (state.stopAt === at) { state.stopAt = null; return reply(409, { errors: [{ code: 'STATE_ERROR', title: 't', detail: 'not now', meta: { associatedErrors: { '/v1/x': [{ code: 'MISSING', detail: 'a screenshot is missing' }] } } }] }) }
    }
    for (const [method, path, act] of routes) {
      const match = method === request.method && path.exec(url.pathname)
      if (!match) continue
      let data
      try {
        const sent = body && JSON.parse(body)
        // The type in a body is the last list its address names.
        if (sent && !Array.isArray(sent.data)) assert.equal(sent.data.type, url.pathname.split('/')[2])
        data = act(match.slice(1), url.searchParams, sent)
      } catch (error) { return reply(400, { errors: [{ code: 'WRONG', title: error.message }] }) }
      // Done, but nobody hears of it.
      if (state.dropAt === at) { state.dropAt = null; return request.socket.destroy() }
      return data === undefined ? reply(204) : reply(200, { data })
    }
    reply(404, { errors: [{ code: 'NOT_FOUND', title: at }] })
  })
  await new Promise((done) => server.listen(0, '127.0.0.1', done))
  servers.push(server)
  return { state, api: new Api({ credentials, base: `http://127.0.0.1:${server.address().port}`, pause: 1 }) }
}

const built = (processingState, more) => ({ id: 'b7', attributes: { version: build, processingState, expired: false, ...more } })
const released = { id: 'old', version: '1.1.0', state: 'READY_FOR_DISTRIBUTION', build: 'b1' }
const first = { id: 'one', version: '1.0', state: 'PREPARE_FOR_SUBMISSION' }

test('the token is signed as Apple asks and short-lived', () => {
  const [head, claims, mark] = token(credentials, 1_000_000).split('.')
  const read = (part) => JSON.parse(Buffer.from(part, 'base64url'))
  assert.deepEqual(read(head), { alg: 'ES256', kid: 'KEY', typ: 'JWT' })
  assert.deepEqual(read(claims), { iss: 'ISSUER', iat: 1000, exp: 1900, aud: 'appstoreconnect-v1' })
  const key = { key: createPublicKey(credentials.key), dsaEncoding: 'ieee-p1363' }
  assert.ok(verify('sha256', Buffer.from(`${head}.${claims}`), key, Buffer.from(mark, 'base64url')))
})

test('the news are read by language', () => {
  assert.deepEqual([...newsOf(text.replaceAll('\n', '\r\n'))], [['en-US', 'Faster.'], ['zh-Hans', '更快。']])
  assert.equal(newsOf('nothing').size, 0)
})

test('a build that is not there is to be uploaded, one that is there is not', async () => {
  const none = await store()
  assert.deepEqual(await check(none.api, { version, build, prerelease: true, text }), { uploaded: false })
  const there = await store({ builds: [built('PROCESSING')] })
  assert.deepEqual(await check(there.api, { version, build, prerelease: true, text }), { uploaded: true })
})

test('a refused or expired build stops the run', async () => {
  for (const one of [built('INVALID'), built('FAILED'), built('VALID', { expired: true })]) {
    const { api } = await store({ builds: [one] })
    await assert.rejects(check(api, { version, build, prerelease: true, text }), /new tag/)
  }
})

test('testers get the build once it is processed, and a second run changes nothing', async () => {
  const groups = [{ id: 'g1', internal: true, all: false, builds: [] }, { id: 'g2', internal: true, all: true, builds: [] }, { id: 'g3', internal: false, all: false, builds: [] }]
  const { api, state } = await store({ builds: [built('PROCESSING'), built('VALID')], groups })
  await testers(api, { version, build, wait })
  assert.deepEqual(state.groups.map((g) => g.builds), [['b7'], [], []])
  await testers(api, { version, build, wait })
  assert.equal(state.changes.length, 1)
})

test('without an internal group, or with a build that takes too long, it says so', async () => {
  const none = await store({ groups: [{ id: 'g3', internal: false, all: false, builds: [] }] })
  await assert.rejects(check(none.api, { version, build, prerelease: true, text }), /no internal group/)
  const slow = await store({ builds: [built('PROCESSING')] })
  await assert.rejects(testers(slow.api, { version, build, wait: { every: 1, until: 10 } }), /run this job again/)
})

test('the first version takes the page that is there, and no news', async () => {
  const { api, state } = await store({ builds: [built('VALID')], versions: [{ ...first }] })
  await check(api, { version, build, prerelease: false, text: '' })
  await review(api, { version, build, text: '', wait })
  assert.deepEqual(state.versions, [{ ...first, version, release: 'AFTER_APPROVAL', build: 'b7', state: 'WAITING_FOR_REVIEW' }])
  assert.ok(!state.changes.some((c) => c.includes('Localizations')))
})

test('an update is a new version with its news, and a second run changes nothing', async () => {
  const { api, state } = await store({ builds: [built('VALID')], versions: [{ ...released }] })
  await review(api, { version, build, text, wait })
  assert.equal(state.versions[1].state, 'WAITING_FOR_REVIEW')
  assert.equal(state.versions[1].release, 'AFTER_APPROVAL')
  assert.equal(state.changes.filter((c) => c.includes('Localizations')).length, 2)
  const before = state.changes.length
  assert.match(await review(api, { version, build, text, wait }), /handed in before/)
  assert.deepEqual(await check(api, { version, build, prerelease: false, text }), { uploaded: true })
  assert.equal(state.changes.length, before)
})

test('a run that was cut off anywhere goes on in the next one', async () => {
  const whole = await store({ builds: [built('VALID')], versions: [{ ...released }] })
  await review(whole.api, { version, build, text, wait })
  for (const stopAt of whole.state.changes) {
    const { api, state } = await store({ builds: [built('VALID')], versions: [{ ...released }], stopAt })
    await assert.rejects(review(api, { version, build, text, wait }), /not now\n {2}MISSING: a screenshot is missing/)
    await review(api, { version, build, text, wait })
    assert.equal(state.versions.length, 2, stopAt)
    assert.equal(state.versions[1].state, 'WAITING_FOR_REVIEW', stopAt)
    assert.equal(state.submissions.length, 1, stopAt)
  }
})

test('a run whose change was made but not answered goes on in the next one', async () => {
  const whole = await store({ builds: [built('VALID')], versions: [{ ...released }] })
  await review(whole.api, { version, build, text, wait })
  for (const dropAt of whole.state.changes) {
    const { api, state } = await store({ builds: [built('VALID')], versions: [{ ...released }], dropAt })
    await assert.rejects(review(api, { version, build, text, wait }), /no answer/)
    await check(api, { version, build, prerelease: false, text })
    await review(api, { version, build, text, wait })
    assert.equal(state.versions.length, 2, dropAt)
    assert.equal(state.submissions.length, 1, dropAt)
    assert.deepEqual(state.submissions[0].items, ['new'], dropAt)
    assert.equal(state.versions[1].state, 'WAITING_FOR_REVIEW', dropAt)
  }
})

test('an upload that has no build yet is not sent again, and a refused one says why', async () => {
  const early = await store({ uploads: ['PROCESSING'] })
  assert.deepEqual(await check(early.api, { version, build, prerelease: true, text }), { uploaded: true })
  const begun = await store({ uploads: ['AWAITING_UPLOAD'] })
  assert.deepEqual(await check(begun.api, { version, build, prerelease: true, text }), { uploaded: false })
  const refused = await store({ uploads: ['FAILED'] })
  await assert.rejects(testers(refused.api, { version, build, wait }), /new tag:\n {2}90: no icon/)
})

test('a candidate of a version on sale stops', async () => {
  const { api } = await store({ versions: [{ ...released, version }] })
  await assert.rejects(check(api, { version, build, prerelease: true, text }), /on sale already/)
})

test('missing news stop before anything is uploaded', async () => {
  const { api } = await store({ versions: [{ ...released }] })
  for (const bad of ['', '## en-US\nFaster.', '## en-US\nFaster.\n## zh-Hans\nWRITE HERE', `## en-US\n${'x'.repeat(4001)}\n## zh-Hans\n好`]) {
    await assert.rejects(check(api, { version, build, prerelease: false, text: bad }), /under "## (en-US|zh-Hans)"/)
  }
  await check(api, { version, build, prerelease: false, text })
})

test('what is with Apple is never replaced', async () => {
  const other = await store({ builds: [built('VALID')], versions: [released, { id: 'x', version: '1.1.1', state: 'IN_REVIEW', build: 'b2' }] })
  await assert.rejects(check(other.api, { version, build, prerelease: false, text }), /1\.1\.1 is with Apple \(IN_REVIEW\)/)
  await assert.rejects(review(other.api, { version, build, text, wait }), /1\.1\.1 is with Apple/)
  const same = await store({ builds: [built('VALID')], versions: [{ id: 'x', version, state: 'WAITING_FOR_REVIEW', build: 'b2' }] })
  await assert.rejects(review(same.api, { version, build, text, wait }), /with another build/)
  const refused = await store({ builds: [built('VALID')], versions: [{ ...released }], submissions: [{ id: 's', state: 'UNRESOLVED_ISSUES', items: [] }] })
  await assert.rejects(check(refused.api, { version, build, prerelease: false, text }), /has refused a submission/)
  await assert.rejects(review(refused.api, { version, build, text, wait }), /has refused a submission/)
  const unsent = await store({ builds: [built('VALID')], versions: [{ id: 'x', version, state: 'READY_FOR_REVIEW', build: 'b2' }] })
  await assert.rejects(check(unsent.api, { version, build, prerelease: false, text }), /was not sent, with another build/)
  assert.deepEqual([other, same, refused, unsent].flatMap((s) => s.state.changes), [])
})

test('reading is tried again when Apple stumbles', async () => {
  const { api } = await store({ failures: 3 })
  await check(api, { version, build, prerelease: true, text })
  const down = await store({ failures: 99 })
  await assert.rejects(check(down.api, { version, build, prerelease: true, text }), /500/)
})
