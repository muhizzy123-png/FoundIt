import type { ItemStatus, ItemType } from '../types'

export const TYPE_LABEL: Record<ItemType, string> = {
  lost: 'Hilang',
  found: 'Ditemukan',
}

export const STATUS_LABEL: Record<ItemStatus, string> = {
  open: 'Terbuka',
  claimed: 'Sudah diklaim',
}

const dateFormat = new Intl.DateTimeFormat('id-ID', {
  day: 'numeric',
  month: 'short',
  year: 'numeric',
  hour: '2-digit',
  minute: '2-digit',
})

/** "2 Des 2026, 14.05"; falls back to the raw text if the date cannot be parsed. */
export function formatDate(iso: string): string {
  const date = new Date(iso)
  return Number.isNaN(date.getTime()) ? iso : dateFormat.format(date)
}

/** "baru saja", "5 menit lalu", "3 jam lalu", "2 hari lalu", otherwise the date. */
export function timeAgo(iso: string, now: Date = new Date()): string {
  const date = new Date(iso)
  if (Number.isNaN(date.getTime())) return iso
  const seconds = Math.max(0, Math.round((now.getTime() - date.getTime()) / 1000))
  if (seconds < 60) return 'baru saja'
  const minutes = Math.floor(seconds / 60)
  if (minutes < 60) return `${minutes} menit lalu`
  const hours = Math.floor(minutes / 60)
  if (hours < 24) return `${hours} jam lalu`
  const days = Math.floor(hours / 24)
  if (days < 7) return `${days} hari lalu`
  return formatDate(iso)
}
