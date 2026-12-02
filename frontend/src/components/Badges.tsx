import { STATUS_LABEL, TYPE_LABEL } from '../lib/format'
import type { ItemStatus, ItemType } from '../types'

const TYPE_STYLE: Record<ItemType, string> = {
  lost: 'bg-rose-50 text-rose-700 ring-rose-600/20',
  found: 'bg-emerald-50 text-emerald-700 ring-emerald-600/20',
}

const STATUS_STYLE: Record<ItemStatus, string> = {
  open: 'bg-amber-50 text-amber-800 ring-amber-600/20',
  claimed: 'bg-slate-100 text-slate-600 ring-slate-500/20',
}

const base = 'inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-medium ring-1 ring-inset'

export function TypeBadge({ type }: { type: ItemType }) {
  return <span className={`${base} ${TYPE_STYLE[type]}`}>{TYPE_LABEL[type]}</span>
}

export function StatusBadge({ status }: { status: ItemStatus }) {
  return <span className={`${base} ${STATUS_STYLE[status]}`}>{STATUS_LABEL[status]}</span>
}
