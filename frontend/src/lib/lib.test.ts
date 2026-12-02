import { beforeEach, describe, expect, it } from 'vitest'
import type { Item } from '../types'
import { DEFAULT_FILTERS, filterItems } from './filter'
import { timeAgo } from './format'
import { getToken, removeToken, saveToken } from './tokens'

function item(overrides: Partial<Item>): Item {
  return {
    itemId: '1',
    title: 'Dompet hitam',
    description: 'Ada KTM di dalamnya',
    type: 'lost',
    location: 'Gedung C lantai 2',
    contact: '0812',
    status: 'open',
    createdAt: '2026-12-01T10:00:00.000Z',
    updatedAt: '2026-12-01T10:00:00.000Z',
    ...overrides,
  }
}

const items: Item[] = [
  item({ itemId: '1' }),
  item({ itemId: '2', title: 'Kunci motor', description: '', type: 'found', location: 'Parkiran', status: 'open' }),
  item({ itemId: '3', title: 'Payung biru', description: '', type: 'found', location: 'Kantin', status: 'claimed' }),
]

describe('filterItems', () => {
  it('shows only open items by default', () => {
    expect(filterItems(items, DEFAULT_FILTERS).map((i) => i.itemId)).toEqual(['1', '2'])
  })

  it('filters by type and status', () => {
    expect(filterItems(items, { query: '', type: 'found', status: 'all' }).map((i) => i.itemId)).toEqual(['2', '3'])
    expect(filterItems(items, { query: '', type: 'all', status: 'claimed' }).map((i) => i.itemId)).toEqual(['3'])
  })

  it('searches title, description and location case-insensitively', () => {
    const all = { ...DEFAULT_FILTERS, status: 'all' as const }
    expect(filterItems(items, { ...all, query: 'DOMPET' }).map((i) => i.itemId)).toEqual(['1'])
    expect(filterItems(items, { ...all, query: 'ktm' }).map((i) => i.itemId)).toEqual(['1'])
    expect(filterItems(items, { ...all, query: 'kantin' }).map((i) => i.itemId)).toEqual(['3'])
  })

  it('requires every word to match', () => {
    const all = { ...DEFAULT_FILTERS, status: 'all' as const }
    expect(filterItems(items, { ...all, query: 'dompet gedung' }).map((i) => i.itemId)).toEqual(['1'])
    expect(filterItems(items, { ...all, query: 'dompet parkiran' })).toEqual([])
  })
})

describe('timeAgo', () => {
  const now = new Date('2026-12-02T12:00:00.000Z')
  it('describes recent times in Indonesian', () => {
    expect(timeAgo('2026-12-02T11:59:40.000Z', now)).toBe('baru saja')
    expect(timeAgo('2026-12-02T11:55:00.000Z', now)).toBe('5 menit lalu')
    expect(timeAgo('2026-12-02T09:00:00.000Z', now)).toBe('3 jam lalu')
    expect(timeAgo('2026-11-30T12:00:00.000Z', now)).toBe('2 hari lalu')
  })
  it('returns the input for an unparseable date', () => {
    expect(timeAgo('not a date', now)).toBe('not a date')
  })
})

describe('tokens', () => {
  const store = new Map<string, string>()
  beforeEach(() => {
    store.clear()
    const fake = {
      getItem: (key: string) => store.get(key) ?? null,
      setItem: (key: string, value: string) => void store.set(key, value),
    }
    ;(globalThis as unknown as { window: { localStorage: typeof fake } }).window = { localStorage: fake }
  })

  it('saves, reads and removes a token per item', () => {
    expect(getToken('a')).toBeUndefined()
    saveToken('a', '  tok-a ')
    saveToken('b', 'tok-b')
    expect(getToken('a')).toBe('tok-a')
    expect(getToken('b')).toBe('tok-b')
    removeToken('a')
    expect(getToken('a')).toBeUndefined()
    expect(getToken('b')).toBe('tok-b')
  })

  it('survives corrupted storage', () => {
    store.set('foundit.tokens', '{not json')
    expect(getToken('a')).toBeUndefined()
    saveToken('a', 'tok')
    expect(getToken('a')).toBe('tok')
  })

  it('ignores a stored value of the wrong shape', () => {
    store.set('foundit.tokens', JSON.stringify(['x']))
    expect(getToken('0')).toBeUndefined()
  })
})
