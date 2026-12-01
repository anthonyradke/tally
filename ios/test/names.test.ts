// One merchant, one name: what the editor and the check-in offer for a merchant's other entries, what an unclear bank
// row starts with and what its answer sends.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import type { BankGuess } from '@/lib/api'
import { addAllPlan } from '@/design/checkin'
import { answerBody, pastBody, prefill, sameLabel, spreadOf } from '@/design/names'

const guess = (x: Partial<BankGuess>): BankGuess => ({ what: 'Venmo', category_id: 1, from_id: 10, to_id: null, amount: 1200, confidence: 'guess', source: 'plaid', why: '', pair_id: null, ...x })
const rail = { kind: 'rail', reason: 'Venmo payments can be for anything.', question: 'Venmo · $12.00 — what was it for?' } as const

test('the switch says how many and from whom', () => {
  assert.equal(sameLabel({ count: 7, label: 'Pebble Store' }), 'Same for All 7 from Pebble Store')
  assert.equal(sameLabel({ count: 1, label: 'Pebble Store' }), 'Same for the Other One from Pebble Store')
  assert.equal(sameLabel({ count: 3, label: 'Pebble Store' }, true), 'Same for All 3 Past Ones from Pebble Store')
  assert.equal(sameLabel({ count: 1, label: 'Pebble Store' }, true), 'Same for the Past One from Pebble Store')
})

test('only a changed name or category goes to the others', () => {
  const before = { what: 'Pebble Games', category_id: 1 }
  assert.equal(spreadOf(before, { what: 'Pebble Games ', category_id: 1 }), null)
  assert.deepEqual(spreadOf(before, { what: 'Pebble', category_id: 1 }), { what: 'Pebble' })
  assert.deepEqual(spreadOf(before, { what: 'Pebble Games', category_id: 2 }), { category_id: 2 })
  assert.deepEqual(spreadOf(before, { what: '  ', category_id: 2 }), { category_id: 2 }) // a blank name isn't one
})

test('an unclear row starts from the cleaner name, never from a rail', () => {
  assert.equal(prefill({ guess: guess({ unclear: rail }) }), '')
  assert.equal(prefill({ guess: guess({ unclear: rail, suggest: 'Zelle to Pat Lee' }) }), 'Zelle to Pat Lee')
  assert.equal(prefill({ guess: guess({ what: 'Www.goldencanyon.com', suggest: 'Golden Canyon', unclear: { ...rail, kind: 'name' } }) }), 'Golden Canyon')
  assert.equal(prefill({ guess: guess({ what: 'Pebble Goods', unclear: { ...rail, kind: 'category' } }) }), 'Pebble Goods')
  assert.equal(prefill({ guess: guess({ what: 'Apple Pay purchase', unclear: { ...rail, kind: 'nameless' } }) }), '')
  assert.equal(prefill({ guess: null }), '')
})

test('the answer sends a typed name and note over the picks', () => {
  const r = { guess: guess({ unclear: rail }) }
  assert.deepEqual(answerBody(r, {}, { what: ' Spotify ', note: 'split with Pat' }), { what: 'Spotify', note: 'split with Pat' })
  assert.deepEqual(answerBody(r, { category_id: 2 }, { what: 'Venmo', note: ' ' }), { category_id: 2 })
  assert.deepEqual(pastBody({ ids: [4, 5], count: 2, label: 'X' }, { what: 'Spotify', category_id: 2 }), { ids: [4, 5], what: 'Spotify', category_id: 2 })
})

test('Add All leaves the rows Tally asks about', () => {
  const rows = [{ id: 1, account_id: 10, amount: 1200, guess: guess({ unclear: rail }) }, { id: 2, account_id: 10, amount: 500, guess: guess({ what: 'Costco', unclear: null }) }]
  const plan = addAllPlan(rows, {}, () => ({ type: 'Spending' }))
  assert.deepEqual(plan, { ids: [2], each: [], count: 1 })
})
