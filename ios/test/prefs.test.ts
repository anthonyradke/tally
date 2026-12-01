// Your own order for the wallet and Activity's filters, and the names you gave them.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { arrange, moved, named } from '@/design/prefs'
import { deckOf } from '@/design/wallet'
import { acct } from './fixtures'

test('a saved order comes first; anything it doesn’t name keeps its place after', () => {
  assert.deepEqual(arrange(['a', 'b', 'c', 'd'], ['c', 'a'], (x) => x), ['c', 'a', 'b', 'd'])
  assert.deepEqual(arrange(['a', 'b'], [], (x) => x), ['a', 'b'])
  assert.deepEqual(arrange(['a', 'b'], ['gone', 'b'], (x) => x), ['b', 'a']) // a key no longer there is ignored
  assert.deepEqual(moved(['a', 'b', 'c'], 0, 2), ['b', 'c', 'a'])
})

test('a name you gave wins, an empty one is no name', () => {
  assert.equal(named({ 3: 'Chase' }, 3, 'Chase Main Checking'), 'Chase')
  assert.equal(named({ 3: '  ' }, 3, 'Chase Main Checking'), 'Chase Main Checking')
  assert.equal(named({}, 'Money in', 'Income'), 'Income')
})

test('the wallet: bank accounts behind cards, biggest nearest the front, unless you moved them', () => {
  const list = [acct(1, 'cash'), acct(2, 'card'), acct(3, 'cash'), acct(4, 'investment'), acct(5, 'card', 0, { active: false })]
  const bal: Record<number, number> = { 1: 500, 2: 9000, 3: 100 }
  const at = (a: { id: number }) => bal[a.id] ?? 0
  assert.deepEqual(deckOf(list, at, []).map((a) => a.id), [3, 1, 2])
  assert.deepEqual(deckOf(list, at, [2, 3]).map((a) => a.id), [2, 3, 1])
})
