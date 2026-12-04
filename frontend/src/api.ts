import type { CreatedItem, Item, ItemInput, ItemStatus } from './types'

const BASE = (import.meta.env.VITE_API_URL ?? '').trim().replace(/\/+$/, '')

/** False when VITE_API_URL is missing, so the UI can show setup instructions instead of failing. */
export const apiConfigured = BASE.length > 0

export class ApiError extends Error {
  readonly status: number

  constructor(status: number, message: string) {
    super(message)
    this.name = 'ApiError'
    this.status = status
  }
}

interface RequestOptions {
  body?: unknown
  token?: string
}

async function request<T>(method: string, path: string, options: RequestOptions = {}): Promise<T> {
  const headers: Record<string, string> = {}
  if (options.body !== undefined) headers['Content-Type'] = 'application/json'
  if (options.token) headers['X-Owner-Token'] = options.token

  let response: Response
  try {
    response = await fetch(`${BASE}${path}`, {
      method,
      headers,
      body: options.body === undefined ? undefined : JSON.stringify(options.body),
    })
  } catch {
    throw new ApiError(0, 'Tidak dapat terhubung ke server. Periksa koneksi atau alamat API.')
  }

  let data: unknown = null
  try {
    data = await response.json()
  } catch {
    // an empty or non-JSON body is handled below
  }

  if (!response.ok) {
    const message =
      data && typeof data === 'object' && 'error' in data && typeof data.error === 'string'
        ? data.error
        : `Permintaan gagal (HTTP ${response.status}).`
    throw new ApiError(response.status, message)
  }
  return data as T
}

export async function listItems(): Promise<Item[]> {
  const data = await request<{ count: number; items: Item[] }>('GET', '/items')
  return data.items
}

export function createItem(input: ItemInput): Promise<CreatedItem> {
  return request<CreatedItem>('POST', '/items', { body: input })
}

export function updateItem(id: string, patch: Partial<ItemInput> & { status?: ItemStatus }, token: string): Promise<Item> {
  return request<Item>('PUT', `/items/${encodeURIComponent(id)}`, { body: patch, token })
}

export async function deleteItem(id: string, token: string): Promise<void> {
  await request<{ deleted: string }>('DELETE', `/items/${encodeURIComponent(id)}`, { token })
}

/**
 * Checks an owner token without changing anything. The API authorizes before it validates the
 * body, so a PUT carrying only a read-only field answers 403 for a wrong token and 400
 * (read-only field rejected, nothing written) for a correct one.
 */
export async function verifyToken(id: string, token: string): Promise<boolean> {
  try {
    await updateItem(id, { itemId: '' } as never, token)
    return true
  } catch (err) {
    if (err instanceof ApiError) {
      if (err.status === 400) return true
      if (err.status === 401 || err.status === 403) return false
    }
    throw err
  }
}

/** Turns an API error into a short message for the user. */
export function describeError(error: unknown): string {
  if (error instanceof ApiError) {
    if (error.status === 401) return 'Token pemilik diperlukan untuk tindakan ini.'
    if (error.status === 403) return 'Token pemilik tidak cocok dengan laporan ini.'
    if (error.status === 404) return 'Laporan tidak ditemukan (mungkin sudah dihapus).'
    return error.message
  }
  return 'Terjadi kesalahan yang tidak diketahui.'
}
