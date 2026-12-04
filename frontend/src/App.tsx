import { useCallback, useEffect, useMemo, useState } from 'react'
import { ApiError, apiConfigured, createItem, deleteItem, describeError, listItems, updateItem, verifyAdminKey, type Credential } from './api'
import { ItemCard } from './components/ItemCard'
import { ItemDetail } from './components/ItemDetail'
import { ItemForm } from './components/ItemForm'
import { ModeratorDialog } from './components/ModeratorDialog'
import { SetupNotice } from './components/SetupNotice'
import { TokenDialog } from './components/TokenDialog'
import { DEFAULT_FILTERS, filterItems, type Filters } from './lib/filter'
import { getAdminKey, getToken, removeAdminKey, removeToken, saveAdminKey, saveToken } from './lib/tokens'
import type { Item, ItemInput, ItemStatus, ItemType } from './types'

const TYPE_TABS: { value: ItemType | 'all'; label: string }[] = [
  { value: 'all', label: 'Semua' },
  { value: 'lost', label: 'Hilang' },
  { value: 'found', label: 'Ditemukan' },
]

const STATUS_OPTIONS: { value: ItemStatus | 'all'; label: string }[] = [
  { value: 'open', label: 'Masih terbuka' },
  { value: 'claimed', label: 'Sudah diklaim' },
  { value: 'all', label: 'Semua status' },
]

export default function App() {
  const [items, setItems] = useState<Item[]>([])
  const [loading, setLoading] = useState(apiConfigured)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [filters, setFilters] = useState<Filters>(DEFAULT_FILTERS)

  const [selectedId, setSelectedId] = useState<string | null>(null)
  const [creating, setCreating] = useState(false)
  const [editing, setEditing] = useState<Item | null>(null)
  const [created, setCreated] = useState<{ title: string; token: string } | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [adminKey, setAdminKey] = useState<string | undefined>(getAdminKey)
  const [moderatorDialog, setModeratorDialog] = useState(() => window.location.hash === '#moderator')
  // Bumped whenever the stored tokens change so token-dependent UI re-renders.
  const [, setTokenVersion] = useState(0)
  const bumpTokens = () => setTokenVersion((v) => v + 1)

  const load = useCallback(async () => {
    setLoading(true)
    setLoadError(null)
    try {
      setItems(await listItems())
    } catch (err) {
      setLoadError(describeError(err))
    } finally {
      setLoading(false)
    }
  }, [])

  useEffect(() => {
    if (apiConfigured) void load()
  }, [load])

  // Typing /#moderator into an already open page only changes the hash (no reload), so listen for it.
  useEffect(() => {
    const onHashChange = () => {
      if (window.location.hash === '#moderator') setModeratorDialog(true)
    }
    window.addEventListener('hashchange', onHashChange)
    return () => window.removeEventListener('hashchange', onHashChange)
  }, [])

  useEffect(() => {
    if (!notice) return
    const timer = window.setTimeout(() => setNotice(null), 4000)
    return () => window.clearTimeout(timer)
  }, [notice])

  const visible = useMemo(() => filterItems(items, filters), [items, filters])
  const selected = items.find((item) => item.itemId === selectedId) ?? null

  /**
   * Runs an owner-only call with the report's token, or with the moderator key when there is no token.
   * A rejected credential (403, or 401 for the key) is wrong, so it is forgotten.
   */
  async function withCredential<T>(item: Item, call: (credential: Credential) => Promise<T>): Promise<T> {
    const token = getToken(item.itemId)
    const credential: Credential | null = token ? { kind: 'owner', token } : adminKey ? { kind: 'admin', key: adminKey } : null
    if (!credential) throw new ApiError(401, 'credential missing')
    try {
      return await call(credential)
    } catch (err) {
      if (err instanceof ApiError && (err.status === 403 || (credential.kind === 'admin' && err.status === 401))) {
        if (credential.kind === 'owner') {
          removeToken(item.itemId)
          bumpTokens()
        } else {
          leaveModerator()
          setNotice('Kunci moderator ditolak server, mode moderator dimatikan.')
        }
      }
      throw err
    }
  }

  function leaveModerator() {
    removeAdminKey()
    setAdminKey(undefined)
  }

  function closeModeratorDialog() {
    setModeratorDialog(false)
    if (window.location.hash === '#moderator') window.history.replaceState(null, '', window.location.pathname + window.location.search)
  }

  /** Checks the key with the API (GET /moderator), then keeps it for this tab. Never switches on unchecked. */
  async function enterModerator(key: string): Promise<string | null> {
    try {
      if (!(await verifyAdminKey(key))) return 'Kunci moderator tidak cocok.'
    } catch (err) {
      if (err instanceof ApiError && err.status === 404) return 'Server belum mendukung mode moderator. Deploy ulang dengan "bash scripts/deploy.sh".'
      return describeError(err)
    }
    saveAdminKey(key)
    setAdminKey(key)
    closeModeratorDialog()
    setNotice('Mode moderator aktif.')
    return null
  }

  async function handleCreate(input: ItemInput) {
    const result = await createItem(input)
    saveToken(result.itemId, result.ownerToken)
    bumpTokens()
    setCreating(false)
    setCreated({ title: result.title, token: result.ownerToken })
    await load()
  }

  async function handleEdit(input: ItemInput) {
    if (!editing) return
    const target = editing
    await withCredential(target, (credential) => updateItem(target.itemId, input, credential))
    setEditing(null)
    setNotice('Laporan diperbarui.')
    await load()
  }

  async function handleToggleStatus(item: Item) {
    const next: ItemStatus = item.status === 'claimed' ? 'open' : 'claimed'
    await withCredential(item, (credential) => updateItem(item.itemId, { status: next }, credential))
    setNotice(next === 'claimed' ? 'Laporan ditandai sudah diklaim.' : 'Laporan dibuka kembali.')
    await load()
  }

  async function handleDelete(item: Item) {
    await withCredential(item, (credential) => deleteItem(item.itemId, credential))
    removeToken(item.itemId)
    bumpTokens()
    setSelectedId(null)
    setNotice('Laporan dihapus.')
    await load()
  }

  const filtersActive = filters.query.trim() !== '' || filters.type !== 'all' || filters.status !== DEFAULT_FILTERS.status

  return (
    <div className="min-h-screen">
      <header className="border-b border-slate-200 bg-white">
        <div className="mx-auto flex max-w-5xl items-center justify-between gap-4 px-4 py-4">
          <div className="flex items-center gap-3">
            <img src="/favicon.svg" alt="" className="h-9 w-9" />
            <div>
              <h1 className="text-lg font-bold leading-tight text-slate-900">FoundIt</h1>
              <p className="text-xs text-slate-500">Kampus Lost &amp; Found</p>
            </div>
          </div>
          {adminKey && (
            <button
              type="button"
              onClick={() => {
                leaveModerator()
                setNotice('Mode moderator dimatikan.')
              }}
              className="ml-auto rounded-full bg-amber-100 px-3 py-1 text-xs font-semibold text-amber-800 hover:bg-amber-200"
              title="Klik untuk keluar dari mode moderator"
            >
              Moderator · Keluar
            </button>
          )}
          {apiConfigured && (
            <button
              type="button"
              onClick={() => setCreating(true)}
              className="rounded-lg bg-indigo-600 px-4 py-2 text-sm font-semibold text-white shadow-sm hover:bg-indigo-500 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-indigo-600"
            >
              Lapor barang
            </button>
          )}
        </div>
      </header>

      <main className="mx-auto max-w-5xl px-4 py-6">
        {!apiConfigured ? (
          <SetupNotice />
        ) : (
          <>
            <section aria-label="Cari dan saring laporan" className="flex flex-col gap-3 sm:flex-row sm:items-center">
              <div className="relative flex-1">
                <svg viewBox="0 0 20 20" className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-slate-400" fill="currentColor" aria-hidden="true">
                  <path fillRule="evenodd" d="M9 3.5a5.5 5.5 0 1 0 3.4 9.8l3.1 3.1a.75.75 0 1 0 1.06-1.06l-3.1-3.1A5.5 5.5 0 0 0 9 3.5ZM5 9a4 4 0 1 1 8 0 4 4 0 0 1-8 0Z" clipRule="evenodd" />
                </svg>
                <input
                  type="search"
                  value={filters.query}
                  onChange={(e) => setFilters({ ...filters, query: e.target.value })}
                  placeholder="Cari nama barang, ciri-ciri, atau lokasi"
                  aria-label="Cari laporan"
                  className="block w-full rounded-lg border border-slate-300 bg-white py-2 pl-9 pr-3 text-sm shadow-sm placeholder:text-slate-400 focus:border-indigo-500 focus:outline-2 focus:outline-indigo-500/30"
                />
              </div>
              <div role="group" aria-label="Jenis laporan" className="flex rounded-lg border border-slate-300 bg-white p-0.5 shadow-sm sm:inline-flex">
                {TYPE_TABS.map((tab) => (
                  <button
                    key={tab.value}
                    type="button"
                    aria-pressed={filters.type === tab.value}
                    onClick={() => setFilters({ ...filters, type: tab.value })}
                    className={`flex-1 rounded-md px-3 py-1.5 text-sm font-medium transition sm:flex-none ${
                      filters.type === tab.value ? 'bg-indigo-600 text-white' : 'text-slate-600 hover:bg-slate-100'
                    }`}
                  >
                    {tab.label}
                  </button>
                ))}
              </div>
              <select
                value={filters.status}
                onChange={(e) => setFilters({ ...filters, status: e.target.value as Filters['status'] })}
                aria-label="Status laporan"
                className="rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm shadow-sm focus:border-indigo-500 focus:outline-2 focus:outline-indigo-500/30"
              >
                {STATUS_OPTIONS.map((option) => (
                  <option key={option.value} value={option.value}>
                    {option.label}
                  </option>
                ))}
              </select>
            </section>

            <div className="mt-4 flex items-center justify-between text-sm text-slate-500" aria-live="polite">
              <span>{loading ? 'Memuat laporan...' : `${visible.length} laporan`}</span>
              <button type="button" onClick={() => void load()} disabled={loading} className="font-medium text-indigo-600 hover:text-indigo-500 disabled:opacity-50">
                Muat ulang
              </button>
            </div>

            {loadError && (
              <div role="alert" className="mt-3 flex flex-wrap items-center justify-between gap-3 rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">
                <span>Gagal memuat laporan: {loadError}</span>
                <button type="button" onClick={() => void load()} className="rounded-lg bg-white px-3 py-1.5 font-medium text-rose-700 ring-1 ring-rose-200 hover:bg-rose-100">
                  Coba lagi
                </button>
              </div>
            )}

            {loading && items.length === 0 ? (
              <ul className="mt-3 grid gap-4 sm:grid-cols-2 lg:grid-cols-3" aria-hidden="true">
                {[0, 1, 2].map((n) => (
                  <li key={n} className="h-40 animate-pulse rounded-2xl bg-slate-200/70" />
                ))}
              </ul>
            ) : visible.length > 0 ? (
              <ul className="mt-3 grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
                {visible.map((item) => (
                  <li key={item.itemId}>
                    <ItemCard item={item} mine={getToken(item.itemId) !== undefined} onOpen={(i) => setSelectedId(i.itemId)} />
                  </li>
                ))}
              </ul>
            ) : (
              !loadError && (
                <div className="mt-3 rounded-2xl border border-dashed border-slate-300 bg-white px-6 py-12 text-center">
                  <p className="font-medium text-slate-700">{items.length === 0 ? 'Belum ada laporan' : 'Tidak ada laporan yang cocok'}</p>
                  <p className="mt-1 text-sm text-slate-500">
                    {items.length === 0 ? 'Jadilah yang pertama melaporkan barang hilang atau ditemukan.' : 'Coba ubah kata kunci atau filter.'}
                  </p>
                  <div className="mt-4 flex justify-center gap-2">
                    {filtersActive && (
                      <button type="button" onClick={() => setFilters({ ...DEFAULT_FILTERS, status: 'all' })} className="rounded-lg px-3 py-2 text-sm font-medium text-slate-600 ring-1 ring-slate-300 hover:bg-slate-50">
                        Tampilkan semua
                      </button>
                    )}
                    <button type="button" onClick={() => setCreating(true)} className="rounded-lg bg-indigo-600 px-3 py-2 text-sm font-semibold text-white hover:bg-indigo-500">
                      Lapor barang
                    </button>
                  </div>
                </div>
              )
            )}
          </>
        )}
      </main>

      <div className="pb-10" />

      {moderatorDialog && <ModeratorDialog onSubmit={enterModerator} onClose={closeModeratorDialog} />}
      {creating && <ItemForm onSubmit={handleCreate} onClose={() => setCreating(false)} />}
      {editing && <ItemForm item={editing} onSubmit={handleEdit} onClose={() => setEditing(null)} />}
      {created && <TokenDialog title={created.title} token={created.token} onClose={() => setCreated(null)} />}
      {selected && !editing && (
        <ItemDetail
          item={selected}
          token={getToken(selected.itemId)}
          moderator={adminKey !== undefined}
          onClose={() => setSelectedId(null)}
          onEdit={() => setEditing(selected)}
          onToggleStatus={() => handleToggleStatus(selected)}
          onDelete={() => handleDelete(selected)}
          onSaveToken={(token) => {
            saveToken(selected.itemId, token)
            bumpTokens()
          }}
        />
      )}

      {notice && (
        <div role="status" className="fixed bottom-4 left-1/2 z-[60] -translate-x-1/2 rounded-lg bg-slate-900 px-4 py-2 text-sm text-white shadow-lg">
          {notice}
        </div>
      )}
    </div>
  )
}
