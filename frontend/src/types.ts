export type ItemType = 'lost' | 'found'
export type ItemStatus = 'open' | 'claimed'

/** An item as returned by the API (never includes the owner token or its hash). */
export interface Item {
  itemId: string
  title: string
  description: string
  type: ItemType
  location: string
  contact: string
  status: ItemStatus
  createdAt: string
  updatedAt: string
}

/** The POST /items response: the item plus the one-time owner token. */
export interface CreatedItem extends Item {
  ownerToken: string
}

/** Fields a user can set when creating or editing a report. */
export interface ItemInput {
  title: string
  type: ItemType
  location: string
  contact: string
  description: string
}

/** Field limits, kept in sync with lambda/handler.py. */
export const LIMITS = {
  title: 100,
  location: 200,
  contact: 100,
  description: 500,
} as const
