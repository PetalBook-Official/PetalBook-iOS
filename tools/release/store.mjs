// What a published release does in App Store Connect, through Apple's API (docs/release.md):
//   node tools/release/store.mjs check   <version> <build> <true|false: prerelease> <file with the text of the release>
//   node tools/release/store.mjs testers <version> <build>
//   node tools/release/store.mjs review  <version> <build> <file with the text of the release>
// Every step first looks at what is there, so that a run that stopped can be repeated. The key: ASC_KEY_ID, ASC_ISSUER_ID
// and ASC_KEY_PATH in the environment.
import { createPrivateKey, sign } from 'node:crypto'
import { appendFileSync, readFileSync } from 'node:fs'
import { setTimeout as sleep } from 'node:timers/promises'
import { pathToFileURL } from 'node:url'

export const bundle = 'app.petalbook.ios'
const placeholder = 'WRITE HERE'

/** The token Apple asks for: ES256, and for 20 minutes at most. */
export function token({ keyId, issuer, key }, now = Date.now()) {
  const part = (value) => Buffer.from(JSON.stringify(value)).toString('base64url')
  const seconds = Math.floor(now / 1000)
  const text = `${part({ alg: 'ES256', kid: keyId, typ: 'JWT' })}.${part({ iss: issuer, iat: seconds, exp: seconds + 900, aud: 'appstoreconnect-v1' })}`
  return `${text}.${sign('sha256', Buffer.from(text), { key: createPrivateKey(key), dsaEncoding: 'ieee-p1363' }).toString('base64url')}`
}

export class Api {
  constructor({ credentials, base = 'https://api.appstoreconnect.apple.com', pause = 5000 }) {
    Object.assign(this, { credentials, base, pause })
  }

  async send(method, path, body) {
    // Reading is tried again. A change is not: it may have been made, which the next run sees.
    for (let left = method === 'GET' ? 4 : 0; ; left--) {
      let answer
      try {
        answer = await fetch(new URL(path, this.base), {
          method,
          headers: { Authorization: `Bearer ${token(this.credentials)}`, ...(body && { 'Content-Type': 'application/json' }) },
          body: body && JSON.stringify(body),
          signal: AbortSignal.timeout(60_000),
        })
      } catch (error) {
        if (left > 0) { await sleep(this.pause); continue }
        throw new Error(`${method} ${path}: no answer (${error.message})`)
      }
      const text = await answer.text()
      if (answer.ok) return text ? JSON.parse(text) : null
      if (left > 0 && (answer.status === 429 || answer.status >= 500)) { await sleep(this.pause); continue }
      let said = text.slice(0, 500)
      try {
        const { errors } = JSON.parse(text)
        const all = errors.flatMap((e) => [e, ...Object.values(e.meta?.associatedErrors ?? {}).flat()])
        said = all.map((e) => `\n  ${e.code}: ${e.detail ?? e.title}`).join('')
      } catch { /* not in Apple's form */ }
      throw new Error(`${method} ${path.split('?')[0]}: ${answer.status} ${said}`)
    }
  }

  /** All pages of a list. */
  async list(path, query = {}) {
    const found = []
    let next = `${path}?${new URLSearchParams({ limit: '200', ...query })}`
    while (next) {
      const page = await this.send('GET', next)
      found.push(...page.data)
      next = page.links?.next
    }
    return found
  }
}

async function app(api) {
  const found = (await api.list('/v1/apps', { 'filter[bundleId]': bundle })).filter((a) => a.attributes.bundleId === bundle)
  if (found.length !== 1) throw new Error(`the key sees no app ${bundle}`)
  return found[0].id
}

/** The build, or null before it was uploaded or while Apple does not name it yet; see `arriving`. */
async function findBuild(api, appId, version, build) {
  const found = await api.list('/v1/builds', {
    'filter[app]': appId,
    'filter[version]': build,
    'filter[preReleaseVersion.version]': version,
    'filter[preReleaseVersion.platform]': 'IOS',
  })
  const one = found[0] ?? null
  const state = one?.attributes.processingState
  if (state === 'FAILED' || state === 'INVALID') throw new Error(`Apple refused build ${build} (${state}), and its number is used up: see the mail from App Store Connect, then make a new tag`)
  if (one?.attributes.expired) throw new Error(`build ${build} has expired: make a new tag`)
  return one
}

/** Whether an upload of the build has reached Apple, which is some minutes before there is a build. */
async function arriving(api, appId, version, build) {
  const uploads = await api.list(`/v1/apps/${appId}/buildUploads`, {
    'filter[cfBundleShortVersionString]': version,
    'filter[cfBundleVersion]': build,
    'filter[platform]': 'IOS',
  })
  const states = uploads.map((u) => u.attributes.state)
  if (states.some((s) => s.state === 'PROCESSING' || s.state === 'COMPLETE')) return true
  const failed = states.find((s) => s.state === 'FAILED')
  if (failed) throw new Error(`Apple refused build ${build}, make a new tag:${(failed.errors ?? []).map((e) => `\n  ${e.code}: ${e.description}`).join('')}`)
  return false
}

async function processed(api, appId, version, build, { every = 30_000, until = 45 * 60_000 } = {}) {
  for (const end = Date.now() + until; ; await sleep(every)) {
    const one = await findBuild(api, appId, version, build)
    if (one?.attributes.processingState === 'VALID') return one.id
    if (!one) await arriving(api, appId, version, build)
    if (Date.now() >= end) throw new Error(`Apple is not done with build ${build} yet: run this job again later, nothing is uploaded twice`)
  }
}

// AppVersionState in Apple's API.
const editable = ['PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'REJECTED', 'METADATA_REJECTED', 'INVALID_BINARY']
const over = ['READY_FOR_DISTRIBUTION', 'REPLACED_WITH_NEW_VERSION']

const versions = (api, appId) => api.list(`/v1/apps/${appId}/appStoreVersions`, { 'filter[platform]': 'IOS' })
const stateOf = (v) => v.attributes.appVersionState

/** The version to work on: ours or the one being prepared, null when there is none; `sent` when ours is with Apple already. */
async function openVersion(api, appId, version, buildId) {
  const all = await versions(api, appId)
  const ours = all.find((v) => v.attributes.versionString === version)
  if (ours && !editable.includes(stateOf(ours)) && stateOf(ours) !== 'READY_FOR_REVIEW') {
    // An answer without a build has "data": null.
    const has = (await api.send('GET', `/v1/appStoreVersions/${ours.id}/build`))?.data?.id
    if (buildId && has === buildId) return { sent: stateOf(ours), all }
    throw new Error(`version ${version} is with Apple already (${stateOf(ours)}), with another build: use a higher version`)
  }
  if (ours && stateOf(ours) === 'READY_FOR_REVIEW' && (!buildId || (await api.send('GET', `/v1/appStoreVersions/${ours.id}/build`))?.data?.id !== buildId)) {
    // A run that stopped just before the end leaves its version so, with its own build.
    throw new Error(`version ${version} is in a submission that was not sent, with another build: remove it from there in App Store Connect, and run this job again`)
  }
  const other = all.find((v) => v !== ours && !over.includes(stateOf(v)))
  if (other && !editable.includes(stateOf(other))) {
    throw new Error(`version ${other.attributes.versionString} is with Apple (${stateOf(other)}): wait for it, or take it back in App Store Connect, and run this job again`)
  }
  return { current: ours ?? other ?? null, all }
}

/** "What's new" by language: the headings `## en-US` of the release's text. */
export function newsOf(text) {
  const news = new Map()
  for (const part of text.replaceAll('\r\n', '\n').split(/^## /m).slice(1)) {
    const end = part.indexOf('\n')
    news.set((end < 0 ? part : part.slice(0, end)).trim(), end < 0 ? '' : part.slice(end + 1).trim())
  }
  return news
}

function newsFor(locales, text) {
  const news = newsOf(text)
  for (const locale of locales) {
    const own = news.get(locale)
    if (!own || own.includes(placeholder)) throw new Error(`the text of the release says nothing new under "## ${locale}": edit the release, and run this job again`)
    if ([...own].length > 4000) throw new Error(`the text under "## ${locale}" is longer than the 4000 characters Apple takes`)
  }
  return news
}

const localizations = (api, versionId) => api.list(`/v1/appStoreVersions/${versionId}/appStoreVersionLocalizations`)
const localeOf = (l) => l.attributes.locale

/** All that can be known before anything is signed or uploaded. Says whether the build is there already. */
export async function check(api, { version, build, prerelease, text }) {
  const appId = await app(api)
  const there = await findBuild(api, appId, version, build)
  const uploaded = there !== null || await arriving(api, appId, version, build)
  if (prerelease) {
    await internalGroups(api, appId)
    if ((await versions(api, appId)).some((v) => v.attributes.versionString === version && over.includes(stateOf(v)))) {
      throw new Error(`version ${version} is on sale already, and Apple takes no further build of it: use a higher version`)
    }
  } else {
    const { current, all, sent } = await openVersion(api, appId, version, there?.id)
    // Apple takes no "What's new" with the first version of an app.
    const last = all.find((v) => stateOf(v) === 'READY_FOR_DISTRIBUTION') ?? all.find((v) => over.includes(stateOf(v)))
    if (last && !sent) newsFor((await localizations(api, (current ?? last).id)).map(localeOf), text)
    if (!last && !current && !sent) throw new Error('the app has no version in App Store Connect yet: fill in its page there first')
    if (!sent) await openSubmission(api, appId)
  }
  return { uploaded }
}

/** The submission being prepared, if there is one. */
async function openSubmission(api, appId) {
  const found = await api.list('/v1/reviewSubmissions', { 'filter[app]': appId, 'filter[platform]': 'IOS', 'filter[state]': 'READY_FOR_REVIEW,UNRESOLVED_ISSUES' })
  if (found.some((s) => s.attributes.state === 'UNRESOLVED_ISSUES')) {
    throw new Error('Apple has refused a submission, and it is still open: answer or cancel it in App Store Connect, and run this job again')
  }
  return found[0]?.id
}

async function internalGroups(api, appId) {
  const groups = (await api.list(`/v1/apps/${appId}/betaGroups`)).filter((g) => g.attributes.isInternalGroup)
  if (groups.length === 0) throw new Error('TestFlight has no internal group: make one in App Store Connect')
  return groups
}

/** The build for every internal group. One that takes all builds has it without being told. */
export async function testers(api, { version, build, wait }) {
  const appId = await app(api)
  const groups = await internalGroups(api, appId)
  const id = await processed(api, appId, version, build, wait)
  for (const group of groups.filter((g) => !g.attributes.hasAccessToAllBuilds)) {
    const has = await api.list(`/v1/betaGroups/${group.id}/relationships/builds`)
    if (!has.some((b) => b.id === id)) await api.send('POST', `/v1/betaGroups/${group.id}/relationships/builds`, { data: [{ type: 'builds', id }] })
  }
  return `${version} (${build}) is with ${groups.length} internal group(s) of TestFlight`
}

/** The version with its build, handed in for review, and on sale by itself once approved. */
export async function review(api, { version, build, text, wait }) {
  const appId = await app(api)
  const buildId = await processed(api, appId, version, build, wait)
  const { sent, current, all } = await openVersion(api, appId, version, buildId)
  if (sent) return `${version} (${build}) was handed in before: ${sent}`
  let submission = await openSubmission(api, appId)
  const link = { build: { data: { type: 'builds', id: buildId } } }
  const attributes = { versionString: version, releaseType: 'AFTER_APPROVAL', earliestReleaseDate: null }
  let id = current?.id
  if (!id) {
    const made = await api.send('POST', '/v1/appStoreVersions', {
      data: { type: 'appStoreVersions', attributes: { ...attributes, platform: 'IOS' }, relationships: { app: { data: { type: 'apps', id: appId } }, ...link } },
    })
    id = made.data.id
  } else if (stateOf(current) !== 'READY_FOR_REVIEW') {
    await api.send('PATCH', `/v1/appStoreVersions/${id}`, { data: { type: 'appStoreVersions', id, attributes, relationships: link } })
  }
  if (all.some((v) => over.includes(stateOf(v))) && (!current || stateOf(current) !== 'READY_FOR_REVIEW')) {
    const own = await localizations(api, id)
    const news = newsFor(own.map(localeOf), text)
    for (const l of own) {
      await api.send('PATCH', `/v1/appStoreVersionLocalizations/${l.id}`, {
        data: { type: 'appStoreVersionLocalizations', id: l.id, attributes: { whatsNew: news.get(localeOf(l)) } },
      })
    }
  }

  if (!submission) {
    const made = await api.send('POST', '/v1/reviewSubmissions', {
      data: { type: 'reviewSubmissions', attributes: { platform: 'IOS' }, relationships: { app: { data: { type: 'apps', id: appId } } } },
    })
    submission = made.data.id
  }
  const items = await api.list(`/v1/reviewSubmissions/${submission}/items`, { include: 'appStoreVersion' })
  const others = items.filter((i) => i.relationships?.appStoreVersion?.data?.id !== id)
  if (others.length > 0) throw new Error('a submission with something else in it is being prepared in App Store Connect: send or remove it there, and run this job again')
  if (items.length === 0) {
    await api.send('POST', '/v1/reviewSubmissionItems', {
      data: {
        type: 'reviewSubmissionItems',
        relationships: { reviewSubmission: { data: { type: 'reviewSubmissions', id: submission } }, appStoreVersion: { data: { type: 'appStoreVersions', id } } },
      },
    })
  }
  await api.send('PATCH', `/v1/reviewSubmissions/${submission}`, { data: { type: 'reviewSubmissions', id: submission, attributes: { submitted: true } } })
  return `${version} (${build}) is handed in for review, and goes on sale by itself once approved`
}

async function main([mode, version, build, ...rest]) {
  const env = (name) => process.env[name] || (() => { throw new Error(`${name} is missing`) })()
  const api = new Api({ credentials: { keyId: env('ASC_KEY_ID'), issuer: env('ASC_ISSUER_ID'), key: readFileSync(env('ASC_KEY_PATH'), 'utf8') } })
  if (mode === 'check' && rest.length === 2) {
    const { uploaded } = await check(api, { version, build, prerelease: rest[0] === 'true', text: readFileSync(rest[1], 'utf8') })
    console.log(uploaded ? 'the build is with Apple already' : 'the build is not with Apple yet')
    if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, `uploaded=${uploaded}\n`)
  } else if (mode === 'testers' && build && rest.length === 0) console.log(await testers(api, { version, build }))
  else if (mode === 'review' && rest.length === 1) console.log(await review(api, { version, build, text: readFileSync(rest[0], 'utf8') }))
  else throw new Error('say check, testers or review, as the head of this file has it')
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main(process.argv.slice(2)).catch((error) => {
    console.error(`error: ${error.message}`)
    process.exit(1)
  })
}
