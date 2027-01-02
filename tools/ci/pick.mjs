// Which unit tests a change needs (.github/workflows/ci.yml): node tools/ci/pick.mjs [base commit]
// Without a base it is all of them, as on main. With one it is those of the suites that name what a changed file of the
// app declares; whatever cannot be told apart that way needs all. What it leaves out, main runs after the merge.
import { execFileSync } from 'node:child_process'
import { readdirSync, readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const TARGET = 'PetalBookTests'
// About half of the time of a whole run.
const SLOW = ['ChoiceMenuTests', 'DuoTests', 'FileOfferTests', 'SignInTests']
// Nothing that is built for the unit tests. The scripts have tests of their own, in the other job.
const APART = [/\.md$/, /^(docs|tools|PetalBookUITests)\//, /^(LICENSE|\.gitignore)$/, /^scripts\/release/, /^\.github\/workflows\/release\.yml$/]

const code = (text) => text.replace(/\/\/.*$/gm, '').replace(/\/\*[\s\S]*?\*\//g, '')

/** The suites of a file: for one inside another that one, as xcodebuild may take a name of two parts for a test. */
export function suites(text) {
  const found = []
  let outer
  for (const [, room, kind, name] of code(text).matchAll(/^([ \t]*)(?:@\w+(?:\([^)\n]*\))?[ \t]+|final[ \t]+)*(struct|class|enum|extension)[ \t]+(\w+)/gm)) {
    if (!room) outer = name
    if (kind !== 'extension' && name.endsWith('Tests')) found.push(room ? outer : name)
  }
  return found
}

/** What other files may name of this one. */
export function declared(text) {
  const names = code(text).matchAll(/^[ \t]*(?:@?\w+(?:\([^)\n]*\))?[ \t]+)*?(?:struct|class|enum|actor|protocol|typealias|extension)[ \t]+(\w+)|^(?:@?\w+(?:\([^)\n]*\))?[ \t]+)*?(?:func|let|var)[ \t]+(\w+)/gm)
  return [...new Set([...names].map(([, type, other]) => type ?? other))]
}

/** `changed`: paths; `read`: the text of a path, or undefined when it is gone; `tests`: the paths of the unit tests. */
export function pick(changed, read, tests) {
  const all = [
    { name: '1', only: SLOW.map((s) => `-only-testing:${TARGET}/${s}`).join(' ') },
    { name: '2', only: SLOW.map((s) => `-skip-testing:${TARGET}/${s}`).join(' ') },
  ]
  if (!changed) return all
  const picked = new Set()
  for (const path of changed) {
    if (APART.some((r) => r.test(path))) continue
    const text = /^(PetalBook|PetalBookTests)\/.*\.swift$/.test(path) ? read(path) : undefined
    if (text === undefined) return all
    let found
    if (tests.includes(path)) found = suites(text)
    else {
      const names = new Set(declared(text))
      found = tests.filter((t) => code(read(t)).match(/\w+/g)?.some((w) => names.has(w))).flatMap((t) => suites(read(t)))
    }
    // A helper of the tests, or a file that no test names.
    if (found.length === 0) return all
    for (const s of found) picked.add(s)
  }
  if (picked.size === 0) return []
  const only = (list) => list.map((s) => `-only-testing:${TARGET}/${s}`).join(' ')
  const slow = [...picked].filter((s) => SLOW.includes(s)).sort()
  const rest = [...picked].filter((s) => !SLOW.includes(s)).sort()
  if (slow.length < 3 || rest.length === 0) return [{ name: '1', only: only([...slow, ...rest]) }]
  return [{ name: '1', only: only(slow) }, { name: '2', only: only(rest) }]
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const base = process.argv[2]
  const git = (...args) => execFileSync('git', args, { encoding: 'utf8', maxBuffer: 1 << 26 })
  // Without renames: of a file that moved, the old path counts as well.
  const changed = base ? git('diff', '--name-only', '--no-renames', '-z', `${base}...HEAD`).split('\0').filter(Boolean) : undefined
  const read = (path) => {
    try { return readFileSync(path, 'utf8') } catch { return undefined }
  }
  console.log(JSON.stringify(pick(changed, read, readdirSync(TARGET).filter((f) => f.endsWith('.swift')).map((f) => `${TARGET}/${f}`))))
}
