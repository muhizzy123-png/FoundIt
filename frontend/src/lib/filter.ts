import type { Item, ItemStatus, ItemType } from '../types'

export interface Filters {
  query: string
  type: ItemType | 'all'
  status: ItemStatus | 'all'
}

export const DEFAULT_FILTERS: Filters = { query: '', type: 'all', status: 'open' }

/** Case-insensitive search over title, description and location, plus type and status filters. */
export function filterItems(items: Item[], filters: Filters): Item[] {
  const words = filters.query.toLowerCase().split(/\s+/).filter(Boolean)
  return items.filter((item) => {
    if (filters.type !== 'all' && item.type !== filters.type) return false
    if (filters.status !== 'all' && item.status !== filters.status) return false
    if (words.length === 0) return true
    const haystack = `${item.title} ${item.description} ${item.location}`.toLowerCase()
    return words.every((word) => haystack.includes(word))
  })
}
