import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import test from 'node:test'
import { declared, pick, suites } from './pick.mjs'

const files = {
  'PetalBook/Zip.swift': '/// A reader.\nstruct Zip {\n    let a = 1\n}\n',
  'PetalBook/Alone.swift': 'final class Alone {}\n',
  'PetalBookTests/ZipTests.swift': '@MainActor @Suite(.serialized) final class ZipTests {\n    let z = Zip()\n}\n',
  'PetalBookTests/SlowTests.swift': 'struct SignInTests {\n    // Alone\n}\n',
  'PetalBookTests/Helper.swift': 'func eventually() {}\n',
}
const tests = Object.keys(files).filter((f) => f.startsWith('PetalBookTests/'))
const of = (...changed) => pick(changed, (p) => files[p], tests)
const whole = pick(undefined, undefined, tests)

test('main runs all: what one group names, the other leaves out', () => {
  assert.equal(whole.length, 2)
  assert.equal(whole[0].only.replaceAll('-only-', '-skip-'), whole[1].only)
})

test('a file needs the suites that name what it declares, and a suite itself', () => {
  assert.deepEqual(of('PetalBook/Zip.swift'), [{ name: '1', only: '-only-testing:PetalBookTests/ZipTests' }])
  assert.deepEqual(of('PetalBookTests/SlowTests.swift', 'docs/a.md'), [{ name: '1', only: '-only-testing:PetalBookTests/SignInTests' }])
})

test('texts and the scripts need none', () => {
  assert.deepEqual(of('README.md', 'docs/release.md', 'tools/release/store.mjs', 'scripts/release-sign.sh'), [])
})

test('what cannot be told apart needs all', () => {
  for (const path of ['PetalBook/Alone.swift', 'PetalBook/Gone.swift', 'PetalBookTests/Helper.swift', 'engine/go.mod', 'PetalBook.xcodeproj/project.pbxproj', 'PetalBook/Localizable.xcstrings', 'PetalBookPush/Push.swift', 'scripts/web.sh', '.github/workflows/ci.yml'])
    assert.deepEqual(of('PetalBook/Zip.swift', path), whole, path)
})

test('the suites and names of a file', () => {
  assert.deepEqual(suites('extension EngineTests {\n    @MainActor @Suite struct PlacesTests {\n    }\n}\nstruct RuleTests {}\n'), ['EngineTests', 'RuleTests'])
  assert.deepEqual(declared('@MainActor final class A {\n    private struct B {}\n    var c = 1\n}\nextension D {}\nlet e = 1\n'), ['A', 'B', 'D', 'e'])
})

// A suite that is not found would be left out of a pull request without a word.
test('every file with tests has a suite that is found, and the slow ones are there', () => {
  const found = []
  for (const f of readdirSync('PetalBookTests').filter((f) => f.endsWith('.swift'))) {
    const text = readFileSync(`PetalBookTests/${f}`, 'utf8')
    if (/^\s*@Test\b/m.test(text)) assert.ok(suites(text).length > 0, f)
    found.push(...suites(text))
  }
  for (const [, name] of whole[0].only.matchAll(/\/(\w+)/g)) assert.ok(found.includes(name), name)
})
