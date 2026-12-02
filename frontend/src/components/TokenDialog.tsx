import { useState } from 'react'
import { Modal } from './Modal'

interface TokenDialogProps {
  title: string
  token: string
  onClose: () => void
}

/** Shown once after a report is created: the API never returns the owner token again. */
export function TokenDialog({ title, token, onClose }: TokenDialogProps) {
  const [copied, setCopied] = useState(false)

  async function copy() {
    try {
      await navigator.clipboard.writeText(token)
      setCopied(true)
    } catch {
      setCopied(false)
    }
  }

  return (
    <Modal title="Laporan terkirim" onClose={onClose}>
      <p className="text-sm text-slate-700">
        Laporan <span className="font-semibold">{title}</span> sudah dipublikasikan.
      </p>

      <div className="mt-4 rounded-xl border border-amber-200 bg-amber-50 p-4">
        <p className="text-sm font-semibold text-amber-900">Simpan token pemilik ini</p>
        <p className="mt-1 text-sm text-amber-800">
          Token hanya ditampilkan sekali dan dibutuhkan untuk mengubah atau menghapus laporan. Token sudah disimpan otomatis di browser ini. Salin juga ke tempat
          lain jika Anda ingin mengelola laporan dari perangkat berbeda.
        </p>
        <div className="mt-3 flex items-stretch gap-2">
          <code className="min-w-0 flex-1 select-all break-all rounded-lg bg-white px-3 py-2 font-mono text-xs text-slate-800 ring-1 ring-amber-200">{token}</code>
          <button
            type="button"
            onClick={() => void copy()}
            className="shrink-0 rounded-lg bg-amber-600 px-3 text-sm font-semibold text-white hover:bg-amber-500 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-amber-600"
          >
            {copied ? 'Tersalin' : 'Salin'}
          </button>
        </div>
      </div>

      <div className="mt-5 flex justify-end">
        <button
          type="button"
          onClick={onClose}
          className="rounded-lg bg-indigo-600 px-4 py-2 text-sm font-semibold text-white hover:bg-indigo-500 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-indigo-600"
        >
          Sudah saya simpan
        </button>
      </div>
    </Modal>
  )
}
