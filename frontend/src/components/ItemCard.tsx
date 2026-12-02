import { timeAgo } from '../lib/format'
import type { Item } from '../types'
import { StatusBadge, TypeBadge } from './Badges'

interface ItemCardProps {
  item: Item
  /** True when this browser holds the owner token for the item. */
  mine: boolean
  onOpen: (item: Item) => void
}

export function ItemCard({ item, mine, onOpen }: ItemCardProps) {
  const claimed = item.status === 'claimed'
  return (
    <button
      type="button"
      onClick={() => onOpen(item)}
      className={`group flex h-full w-full flex-col rounded-2xl border bg-white p-4 text-left shadow-sm transition hover:-translate-y-0.5 hover:shadow-md focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-indigo-500 ${
        claimed ? 'border-slate-200 opacity-75' : 'border-slate-200'
      }`}
    >
      <div className="flex flex-wrap items-center gap-1.5">
        <TypeBadge type={item.type} />
        <StatusBadge status={item.status} />
        {mine && (
          <span className="inline-flex items-center rounded-full bg-indigo-50 px-2.5 py-0.5 text-xs font-medium text-indigo-700 ring-1 ring-inset ring-indigo-600/20">
            Laporan saya
          </span>
        )}
      </div>
      <h3 className="mt-3 text-base font-semibold text-slate-900 group-hover:text-indigo-700">{item.title}</h3>
      {item.description && <p className="mt-1 line-clamp-2 text-sm text-slate-600">{item.description}</p>}
      <dl className="mt-auto space-y-1 pt-4 text-sm text-slate-500">
        <div className="flex items-center gap-2">
          <dt className="sr-only">Lokasi</dt>
          <svg viewBox="0 0 20 20" className="h-4 w-4 shrink-0 text-slate-400" fill="currentColor" aria-hidden="true">
            <path fillRule="evenodd" d="M10 18s6-5.2 6-9.5A6 6 0 0 0 4 8.5C4 12.8 10 18 10 18Zm0-7a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Z" clipRule="evenodd" />
          </svg>
          <dd className="truncate">{item.location}</dd>
        </div>
        <div className="flex items-center gap-2">
          <dt className="sr-only">Dilaporkan</dt>
          <svg viewBox="0 0 20 20" className="h-4 w-4 shrink-0 text-slate-400" fill="currentColor" aria-hidden="true">
            <path fillRule="evenodd" d="M10 18a8 8 0 1 0 0-16 8 8 0 0 0 0 16Zm.75-12.25a.75.75 0 0 0-1.5 0v4.5c0 .2.08.39.22.53l2.5 2.5a.75.75 0 1 0 1.06-1.06l-2.28-2.28V5.75Z" clipRule="evenodd" />
          </svg>
          <dd>{timeAgo(item.createdAt)}</dd>
        </div>
      </dl>
    </button>
  )
}
