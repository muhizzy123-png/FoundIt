import { useEffect, useState, type FormEvent } from 'react'
import { describeError } from '../api'
import { TYPE_LABEL } from '../lib/format'
import { LIMITS, type Item, type ItemInput, type ItemType } from '../types'
import { Modal } from './Modal'

interface ItemFormProps {
  /** When set, the form edits this item instead of creating a new one. */
  item?: Item
  onSubmit: (input: ItemInput) => Promise<void>
  onClose: () => void
}

const TYPES: ItemType[] = ['lost', 'found']

const inputClass =
  'mt-1 block w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-sm text-slate-900 shadow-sm placeholder:text-slate-400 focus:border-indigo-500 focus:outline-2 focus:outline-indigo-500/30 disabled:bg-slate-50'

function Counter({ value, max }: { value: string; max: number }) {
  return (
    <span className={`text-xs ${value.length > max ? 'text-rose-600' : 'text-slate-400'}`}>
      {value.length}/{max}
    </span>
  )
}

export function ItemForm({ item, onSubmit, onClose }: ItemFormProps) {
  const editing = item !== undefined
  const [type, setType] = useState<ItemType>(item?.type ?? 'lost')
  const [title, setTitle] = useState(item?.title ?? '')
  const [location, setLocation] = useState(item?.location ?? '')
  const [contact, setContact] = useState(item?.contact ?? '')
  const [description, setDescription] = useState(item?.description ?? '')
  const [error, setError] = useState<string | null>(null)
  const [submitting, setSubmitting] = useState(false)

  // A previous error is stale as soon as the user edits something.
  useEffect(() => {
    setError(null)
  }, [type, title, location, contact, description])

  async function handleSubmit(event: FormEvent) {
    event.preventDefault()
    const input: ItemInput = {
      type,
      title: title.trim(),
      location: location.trim(),
      contact: contact.trim(),
      description: description.trim(),
    }
    const missing = (['title', 'location', 'contact'] as const).filter((key) => !input[key])
    if (missing.length > 0) {
      setError('Judul, lokasi, dan kontak atau titik serah wajib diisi.')
      return
    }
    for (const key of ['title', 'location', 'contact', 'description'] as const) {
      if (input[key].length > LIMITS[key]) {
        setError(`Isian terlalu panjang (maksimal ${LIMITS[key]} karakter).`)
        return
      }
    }

    setSubmitting(true)
    setError(null)
    try {
      await onSubmit(input)
    } catch (err) {
      setError(describeError(err))
      setSubmitting(false)
    }
  }

  return (
    <Modal title={editing ? 'Ubah laporan' : 'Lapor barang'} onClose={onClose}>
      <form onSubmit={handleSubmit} noValidate className="space-y-4">
        <fieldset>
          <legend className="text-sm font-medium text-slate-700">Jenis laporan</legend>
          <div className="mt-1 grid grid-cols-2 gap-2">
            {TYPES.map((value) => (
              <label
                key={value}
                className={`flex cursor-pointer items-center justify-center rounded-lg border px-3 py-2 text-sm font-medium transition has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-indigo-500 ${
                  type === value
                    ? value === 'lost'
                      ? 'border-rose-300 bg-rose-50 text-rose-700'
                      : 'border-emerald-300 bg-emerald-50 text-emerald-700'
                    : 'border-slate-300 bg-white text-slate-600 hover:bg-slate-50'
                }`}
              >
                <input
                  type="radio"
                  name="type"
                  value={value}
                  checked={type === value}
                  onChange={() => setType(value)}
                  className="sr-only"
                />
                {value === 'lost' ? 'Saya kehilangan' : 'Saya menemukan'} ({TYPE_LABEL[value].toLowerCase()})
              </label>
            ))}
          </div>
        </fieldset>

        <div>
          <div className="flex items-baseline justify-between">
            <label htmlFor="title" className="text-sm font-medium text-slate-700">
              Nama barang
            </label>
            <Counter value={title} max={LIMITS.title} />
          </div>
          <input id="title" value={title} onChange={(e) => setTitle(e.target.value)} placeholder="Contoh: Dompet hitam" className={inputClass} autoComplete="off" />
        </div>

        <div>
          <div className="flex items-baseline justify-between">
            <label htmlFor="location" className="text-sm font-medium text-slate-700">
              {type === 'lost' ? 'Lokasi terakhir terlihat' : 'Lokasi ditemukan'}
            </label>
            <Counter value={location} max={LIMITS.location} />
          </div>
          <input id="location" value={location} onChange={(e) => setLocation(e.target.value)} placeholder="Contoh: Gedung C lantai 2" className={inputClass} autoComplete="off" />
        </div>

        <div>
          <div className="flex items-baseline justify-between">
            <label htmlFor="contact" className="text-sm font-medium text-slate-700">
              Kontak atau titik serah
            </label>
            <Counter value={contact} max={LIMITS.contact} />
          </div>
          <input id="contact" value={contact} onChange={(e) => setContact(e.target.value)} placeholder="WhatsApp, email, atau titik serah (mis. Pos satpam Gedung C)" className={inputClass} autoComplete="off" />        </div>

        <div>
          <div className="flex items-baseline justify-between">
            <label htmlFor="description" className="text-sm font-medium text-slate-700">
              Ciri-ciri <span className="font-normal text-slate-400">(opsional)</span>
            </label>
            <Counter value={description} max={LIMITS.description} />
          </div>
          <textarea
            id="description"
            value={description}
            onChange={(e) => setDescription(e.target.value)}
            rows={3}
            placeholder="Warna, merek, isi, atau tanda khusus (jangan tulis data pribadi yang sensitif)"
            className={inputClass}
          />
        </div>

        {error && (
          <p role="alert" className="rounded-lg bg-rose-50 px-3 py-2 text-sm text-rose-700">
            {error}
          </p>
        )}

        <div className="flex justify-end gap-2 pt-1">
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            className="rounded-lg px-4 py-2 text-sm font-medium text-slate-600 hover:bg-slate-100 disabled:opacity-50"
          >
            Batal
          </button>
          <button
            type="submit"
            disabled={submitting}
            className="rounded-lg bg-indigo-600 px-4 py-2 text-sm font-semibold text-white shadow-sm hover:bg-indigo-500 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-indigo-600 disabled:opacity-60"
          >
            {submitting ? 'Menyimpan...' : editing ? 'Simpan perubahan' : 'Kirim laporan'}
          </button>
        </div>
      </form>
    </Modal>
  )
}
