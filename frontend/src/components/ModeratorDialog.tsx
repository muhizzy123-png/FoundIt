import { useState } from 'react'
import { Modal } from './Modal'

interface ModeratorDialogProps {
  /** Resolves to an error message, or null when the key was accepted. */
  onSubmit: (key: string) => Promise<string | null>
  onClose: () => void
}

/** Entry point for moderators (opened from the URL hash #moderator, not linked in the UI). */
export function ModeratorDialog({ onSubmit, onClose }: ModeratorDialogProps) {
  const [key, setKey] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  return (
    <Modal title="Mode moderator" onClose={onClose} widthClass="max-w-md">
      <form
        className="space-y-3"
        onSubmit={(event) => {
          event.preventDefault()
          const candidate = key.trim()
          if (!candidate || busy) return
          void (async () => {
            setBusy(true)
            setError(null)
            const problem = await onSubmit(candidate)
            setBusy(false)
            if (problem) setError(problem)
          })()
        }}
      >
        <p className="text-sm text-slate-600">
          Moderator dapat mengubah atau menghapus laporan apa pun, misalnya saat pelapor kehilangan token. Kunci hanya disimpan di tab ini dan hilang saat tab ditutup.
        </p>
        <div>
          <label htmlFor="admin-key" className="text-sm font-medium text-slate-700">
            Kunci moderator
          </label>
          <input
            id="admin-key"
            type="password"
            value={key}
            onChange={(e) => {
              setKey(e.target.value)
              setError(null)
            }}
            autoComplete="off"
            spellCheck={false}
            className="mt-1 block w-full rounded-lg border border-slate-300 px-3 py-2 font-mono text-sm focus:border-indigo-500 focus:outline-2 focus:outline-indigo-500/30"
          />
        </div>
        {error && (
          <p role="alert" className="rounded-lg bg-rose-50 px-3 py-2 text-sm text-rose-700">
            {error}
          </p>
        )}
        <div className="flex justify-end gap-2">
          <button type="button" onClick={onClose} className="rounded-lg px-4 py-2 text-sm font-semibold text-slate-600 hover:bg-slate-100">
            Batal
          </button>
          <button
            type="submit"
            disabled={!key.trim() || busy}
            className="rounded-lg bg-indigo-600 px-4 py-2 text-sm font-semibold text-white hover:bg-indigo-500 disabled:opacity-60"
          >
            {busy ? 'Memeriksa...' : 'Masuk'}
          </button>
        </div>
      </form>
    </Modal>
  )
}
