/**
 * Owner tokens are shown by the API exactly once (in the POST /items response).
 * They are kept in this browser's localStorage, keyed by itemId, so the person who
 * created a report can later edit or delete it from the same browser.
 */
const STORAGE_KEY = 'foundit.tokens'

type TokenMap = Record<string, string>

function read(): TokenMap {
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY)
    const parsed: unknown = raw ? JSON.parse(raw) : {}
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return {}
    const clean: TokenMap = {}
    for (const [id, token] of Object.entries(parsed)) {
      if (typeof token === 'string' && token) clean[id] = token
    }
    return clean
  } catch {
    return {}
  }
}

function write(map: TokenMap): void {
  try {
    window.localStorage.setItem(STORAGE_KEY, JSON.stringify(map))
  } catch {
    // storage may be full or blocked (private mode); the token is still shown to the user once
  }
}

export function getToken(itemId: string): string | undefined {
  return read()[itemId]
}

export function saveToken(itemId: string, token: string): void {
  const map = read()
  map[itemId] = token.trim()
  write(map)
}

export function removeToken(itemId: string): void {
  const map = read()
  delete map[itemId]
  write(map)
}

/**
 * Moderator key (the API's ADMIN_KEY). Kept in sessionStorage only, so it disappears when the tab
 * is closed and is never written to disk by the app.
 */
const ADMIN_STORAGE_KEY = 'foundit.admin'

export function getAdminKey(): string | undefined {
  try {
    return window.sessionStorage.getItem(ADMIN_STORAGE_KEY) || undefined
  } catch {
    return undefined
  }
}

export function saveAdminKey(key: string): void {
  try {
    window.sessionStorage.setItem(ADMIN_STORAGE_KEY, key.trim())
  } catch {
    // storage blocked: moderator mode just will not persist across reloads
  }
}

export function removeAdminKey(): void {
  try {
    window.sessionStorage.removeItem(ADMIN_STORAGE_KEY)
  } catch {
    // nothing to do
  }
}
