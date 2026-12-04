import { useState } from 'react'
import { describeError, verifyCredential } from '../api'
import { formatDate } from '../lib/format'
import type { Item } from '../types'
import { StatusBadge, TypeBadge } from './Badges'
import { Modal } from './Modal'

interface ItemDetailProps {
  item: Item
  /** The owner token held by this browser for the item, if any. */
  token: string | undefined
  /** True while moderator mode is on: owner actions are available without a token. */
  moderator: boolean
  onClose: () => void
  onEdit: () => void
  onToggleStatus: () => Promise<void>
  onDelete: () => Promise<void>
  /** Stores a token the user pasted (for reports created in another browser). */
  onSaveToken: (token: string) => void
}

const buttonBase =
  'rounded-lg px-4 py-2 text-sm font-semibold focus-visible:outline-2 focus-visible:outline-offset-2 disabled:opacity-60'

export function ItemDetail({ item, token, moderator, onClose, onEdit, onToggleStatus, onDelete, onSaveToken }: ItemDetailProps) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [confirmingDelete, setConfirmingDelete] = useState(false)
  const [enteringToken, setEnteringToken] = useState(false)
  const [tokenInput, setTokenInput] = useState('')
  const claimed = item.status === 'claimed'

  async function run(action: () => Promise<void>) {
    setBusy(true)
    setError(null)
    try {
      await action()
    } catch (err) {
      setError(describeError(err))
    } finally {
      setBusy(false)
      setConfirmingDelete(false)
    }
  }

  return (
    <Modal title="Detail laporan" onClose={onClose}>
      <div className="flex flex-wrap items-center gap-1.5">
        <TypeBadge type={item.type} />
        <StatusBadge status={item.status} />
      </div>
      <h3 className="mt-3 text-xl font-semibold text-slate-900">{item.title}</h3>

      <dl className="mt-4 space-y-3 text-sm">
        <div>
          <dt className="font-medium text-slate-500">{item.type === 'lost' ? 'Lokasi terakhir terlihat' : 'Lokasi ditemukan'}</dt>
          <dd className="mt-0.5 text-slate-900">{item.location}</dd>
        </div>
        {item.description && (
          <div>
            <dt className="font-medium text-slate-500">Ciri-ciri</dt>
            <dd className="mt-0.5 whitespace-pre-line text-slate-900">{item.description}</dd>
          </div>
        )}
        <div>
          <dt className="font-medium text-slate-500">Kontak atau titik serah</dt>
          <dd className="mt-0.5 break-words text-slate-900">{item.contact}</dd>
        </div>
        <div className="flex flex-wrap gap-x-6 gap-y-1 text-xs text-slate-500">
          <div>Dilaporkan {formatDate(item.createdAt)}</div>
          {item.updatedAt !== item.createdAt && <div>Diperbarui {formatDate(item.updatedAt)}</div>}
        </div>
      </dl>

      {error && (
        <p role="alert" className="mt-4 rounded-lg bg-rose-50 px-3 py-2 text-sm text-rose-700">
          {error}
        </p>
      )}

      <div className="mt-6 border-t border-slate-100 pt-4">
        {token || moderator ? (
          confirmingDelete ? (
            <div className="rounded-lg bg-rose-50 p-3">
              <p className="text-sm text-rose-800">Hapus laporan ini? Tindakan ini tidak bisa dibatalkan.</p>
              <div className="mt-3 flex justify-end gap-2">
                <button type="button" disabled={busy} onClick={() => setConfirmingDelete(false)} className={`${buttonBase} text-slate-600 hover:bg-white`}>
                  Batal
                </button>
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => void run(onDelete)}
                  className={`${buttonBase} bg-rose-600 text-white hover:bg-rose-500 focus-visible:outline-rose-600`}
                >
                  {busy ? 'Menghapus...' : 'Ya, hapus'}
                </button>
              </div>
            </div>
          ) : (
            <div className="space-y-3">
              <p className="text-sm font-medium text-slate-700">{token ? 'Laporan ini milik Anda' : 'Mode moderator'}</p>
              <div className="flex flex-wrap gap-2">
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => void run(onToggleStatus)}
                  className={`${buttonBase} bg-indigo-600 text-white hover:bg-indigo-500 focus-visible:outline-indigo-600`}
                >
                  {busy ? 'Memproses...' : claimed ? 'Buka kembali' : 'Tandai sudah diklaim'}
                </button>
                <button type="button" disabled={busy} onClick={onEdit} className={`${buttonBase} border border-slate-300 text-slate-700 hover:bg-slate-50 focus-visible:outline-indigo-500`}>
                  Ubah
                </button>
                <button type="button" disabled={busy} onClick={() => setConfirmingDelete(true)} className={`${buttonBase} text-rose-600 hover:bg-rose-50 focus-visible:outline-rose-600`}>
                  Hapus
                </button>
              </div>
            </div>
          )
        ) : enteringToken ? (
          <form
            className="space-y-2"
            onSubmit={(event) => {
              event.preventDefault()
              const candidate = tokenInput.trim()
              if (!candidate || busy) return
              void (async () => {
                setBusy(true)
                setError(null)
                try {
                  if (await verifyCredential(item.itemId, { kind: 'owner', token: candidate })) {
                    onSaveToken(candidate)
                    setTokenInput('')
                    setEnteringToken(false)
                  } else {
                    setError('Token tidak cocok dengan laporan ini.')
                  }
                } catch (err) {
                  setError(describeError(err))
                } finally {
                  setBusy(false)
                }
              })()
            }}
          >
            <label htmlFor="owner-token" className="text-sm font-medium text-slate-700">
              Token pemilik
            </label>
            <input
              id="owner-token"
              value={tokenInput}
              onChange={(e) => setTokenInput(e.target.value)}
              autoComplete="off"
              spellCheck={false}
              placeholder="Tempel token yang Anda terima saat melapor"
              className="block w-full rounded-lg border border-slate-300 px-3 py-2 font-mono text-sm focus:border-indigo-500 focus:outline-2 focus:outline-indigo-500/30"
            />
            <div className="flex justify-end gap-2">
              <button type="button" onClick={() => setEnteringToken(false)} className={`${buttonBase} text-slate-600 hover:bg-slate-100`}>
                Batal
              </button>
              <button type="submit" disabled={!tokenInput.trim() || busy} className={`${buttonBase} bg-indigo-600 text-white hover:bg-indigo-500 focus-visible:outline-indigo-600`}>
                {busy ? 'Memeriksa...' : 'Simpan token'}
              </button>
            </div>
          </form>
        ) : (
          <div className="flex flex-wrap items-center justify-between gap-2">
            <p className="text-sm text-slate-500">
              {item.type === 'lost' ? 'Hubungi kontak atau datangi titik serah di atas jika Anda menemukan barang ini.' : 'Hubungi kontak atau datangi titik serah di atas jika barang ini milik Anda.'}
            </p>
            <button type="button" onClick={() => setEnteringToken(true)} className="text-sm font-medium text-indigo-600 hover:text-indigo-500">
              Saya pembuat laporan ini
            </button>
          </div>
        )}
      </div>
    </Modal>
  )
}
