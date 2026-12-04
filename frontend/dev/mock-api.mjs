// Local stand-in for the FoundIt API (lambda/handler.py): same routes, validation, status codes
// and owner-token rules, with data kept in memory. Lets the frontend be developed and tested
// without AWS (the Learner Lab session may be offline or reset).
//
//   npm run mock          starts only this API on http://localhost:8787
//   npm run dev:mock      starts this API and the Vite dev server wired to it
//
// Not for production: no persistence, no rate limiting.
import { createHash, randomBytes, randomUUID } from 'node:crypto'
import { createServer } from 'node:http'
import { pathToFileURL } from 'node:url'

const TYPES = new Set(['lost', 'found'])
const STATUSES = new Set(['open', 'claimed'])
const FIELDS = {
  title: { max: 100, required: true },
  type: { required: true },
  location: { max: 200, required: true },
  contact: { max: 100, required: true },
  description: { max: 500, required: false },
  status: { required: false },
}
const MAX_BODY_BYTES = 10_000
const ADMIN_KEY = process.env.ADMIN_KEY ?? ''
// Reports expire TTL_DAYS after the last activity (0 = never), like lambda/handler.py.
const TTL_DAYS = Number.parseInt(process.env.TTL_DAYS ?? '90', 10) || 0
const newExpiry = () => (TTL_DAYS ? Math.floor(Date.now() / 1000) + TTL_DAYS * 86400 : undefined)
const isExpired = (item) => item.expiresAt !== undefined && item.expiresAt <= Date.now() / 1000

const sha256 = (text) => createHash('sha256').update(text).digest('hex')

class ApiError extends Error {
  constructor(status, message) {
    super(message)
    this.status = status
  }
}

function seed(store) {
  const now = Date.now()
  const make = (minutesAgo, fields, token) => {
    const created = new Date(now - minutesAgo * 60_000).toISOString()
    const item = {
      itemId: randomUUID(),
      description: '',
      status: 'open',
      ...fields,
      createdAt: created,
      updatedAt: created,
      ownerTokenHash: sha256(token ?? randomBytes(16).toString('hex')),
      ...(newExpiry() ? { expiresAt: newExpiry() } : {}),
    }
    store.set(item.itemId, item)
  }
  make(12, { title: 'Dompet hitam', type: 'lost', location: 'Gedung C lantai 2', contact: '0812-0000-0001', description: 'Ada KTM atas nama Rani di dalamnya.' }, 'demo-token-123')
  make(95, { title: 'Kunci motor Honda', type: 'found', location: 'Parkiran Barat', contact: '0812-0000-0002', description: 'Gantungan kunci berbentuk beruang.' })
  make(60 * 26, { title: 'Payung biru', type: 'found', location: 'Kantin Pusat', contact: 'budi@example.com', status: 'claimed' })
  make(60 * 50, { title: 'Botol minum stainless', type: 'lost', location: 'Perpustakaan lantai 3', contact: '0812-0000-0004', description: 'Warna hijau toska, ada stiker kucing.' })
}

function validate(data, creating) {
  const errors = []
  const unknown = Object.keys(data).filter((key) => !(key in FIELDS)).sort()
  if (unknown.length) errors.push(`unknown or read-only field(s): ${unknown.join(', ')}`)
  const clean = {}
  for (const [name, rule] of Object.entries(FIELDS)) {
    if (!(name in data)) {
      if (creating && rule.required) errors.push(`${name} is required`)
      continue
    }
    let value = data[name]
    if (typeof value !== 'string') {
      errors.push(`${name} must be a string`)
      continue
    }
    value = value.trim()
    if (name !== 'description' && !value) {
      errors.push(`${name} must not be empty`)
      continue
    }
    if (rule.max && value.length > rule.max) {
      errors.push(`${name} must be at most ${rule.max} characters`)
      continue
    }
    if (name === 'type' && !TYPES.has(value)) {
      errors.push('type must be one of: found, lost')
      continue
    }
    if (name === 'status' && !STATUSES.has(value)) {
      errors.push('status must be one of: claimed, open')
      continue
    }
    clean[name] = value
  }
  if (!creating && Object.keys(clean).length === 0 && errors.length === 0) errors.push('no updatable fields provided')
  if (errors.length) throw new ApiError(400, errors.join('; '))
  return clean
}

const publicItem = ({ ownerTokenHash: _hash, expiresAt: _expires, ...rest }) => rest

function authorize(headers, item) {
  const admin = (headers['x-admin-key'] ?? '').trim()
  if (ADMIN_KEY && admin && admin === ADMIN_KEY) return
  const token = (headers['x-owner-token'] ?? '').trim()
  if (!token) throw new ApiError(401, 'owner token required (X-Owner-Token header)')
  if (!item.ownerTokenHash || sha256(token) !== item.ownerTokenHash) throw new ApiError(403, 'invalid owner token')
}

function handle(store, method, url, headers, rawBody) {
  const path = url.pathname.replace(/\/+$/, '') || '/'
  const parts = path.split('/').filter(Boolean)
  const parseBody = () => {
    if (!rawBody) throw new ApiError(400, 'request body is required')
    if (Buffer.byteLength(rawBody) > MAX_BODY_BYTES) throw new ApiError(413, 'request body too large')
    let data
    try {
      data = JSON.parse(rawBody)
    } catch {
      throw new ApiError(400, 'request body must be valid JSON')
    }
    if (!data || typeof data !== 'object' || Array.isArray(data)) throw new ApiError(400, 'request body must be a JSON object')
    return data
  }
  const load = (id) => {
    const item = store.get(id)
    if (!item || isExpired(item)) throw new ApiError(404, 'item not found')
    return item
  }

  if (parts.length === 1 && parts[0] === 'health') {
    if (method !== 'GET') throw new ApiError(405, 'method not allowed')
    return [200, { status: 'ok', table: 'mock (in memory)' }]
  }

  if (parts.length === 1 && parts[0] === 'moderator') {
    if (method !== 'GET') throw new ApiError(405, 'method not allowed')
    const admin = (headers['x-admin-key'] ?? '').trim()
    if (!admin) throw new ApiError(401, 'admin key required (X-Admin-Key header)')
    if (!ADMIN_KEY || admin !== ADMIN_KEY) throw new ApiError(403, 'invalid admin key')
    return [200, { moderator: true }]
  }

  if (parts.length === 1 && parts[0] === 'items') {
    if (method === 'POST') {
      const fields = validate(parseBody(), true)
      const now = new Date().toISOString()
      const token = randomBytes(32).toString('base64url')
      const item = { itemId: randomUUID(), description: '', status: 'open', ...fields, createdAt: now, updatedAt: now, ownerTokenHash: sha256(token), ...(newExpiry() ? { expiresAt: newExpiry() } : {}) }
      store.set(item.itemId, item)
      return [201, { ...publicItem(item), ownerToken: token }]
    }
    if (method === 'GET') {
      const status = url.searchParams.get('status')
      const type = url.searchParams.get('type')
      if (status !== null && !STATUSES.has(status)) throw new ApiError(400, 'status must be one of: claimed, open')
      if (type !== null && !TYPES.has(type)) throw new ApiError(400, 'type must be one of: found, lost')
      let items = [...store.values()].filter((item) => !isExpired(item))
      if (status) items = items.filter((item) => item.status === status)
      if (type) items = items.filter((item) => item.type === type)
      items.sort((a, b) => b.createdAt.localeCompare(a.createdAt))
      return [200, { count: items.length, items: items.map(publicItem) }]
    }
    throw new ApiError(405, 'method not allowed')
  }

  if (parts.length === 2 && parts[0] === 'items') {
    const id = parts[1]
    if (method === 'GET') return [200, publicItem(load(id))]
    if (method === 'PUT') {
      const item = load(id)
      authorize(headers, item)
      const fields = validate(parseBody(), false)
      Object.assign(item, fields, { updatedAt: new Date().toISOString() }, newExpiry() ? { expiresAt: newExpiry() } : {})
      return [200, publicItem(item)]
    }
    if (method === 'DELETE') {
      const item = load(id)
      authorize(headers, item)
      store.delete(id)
      return [200, { deleted: id }]
    }
    throw new ApiError(405, 'method not allowed')
  }

  throw new ApiError(404, 'not found')
}

export function startMockApi({ port = 8787, latencyMs = 150, quiet = false } = {}) {
  const store = new Map()
  seed(store)

  const server = createServer((req, res) => {
    const cors = {
      'Access-Control-Allow-Origin': req.headers.origin ?? '*',
      'Access-Control-Allow-Headers': 'content-type,x-owner-token,x-admin-key',
      'Access-Control-Allow-Methods': 'GET,POST,PUT,DELETE',
      'Access-Control-Max-Age': '3600',
      Vary: 'Origin',
    }
    if (req.method === 'OPTIONS') {
      res.writeHead(204, cors).end()
      return
    }
    const chunks = []
    req.on('data', (chunk) => chunks.push(chunk))
    req.on('end', () => {
      const url = new URL(req.url ?? '/', `http://${req.headers.host ?? 'localhost'}`)
      let status, body
      try {
        ;[status, body] = handle(store, req.method ?? 'GET', url, req.headers, Buffer.concat(chunks).toString('utf8'))
      } catch (err) {
        if (err instanceof ApiError) [status, body] = [err.status, { error: err.message }]
        else {
          console.error(err)
          ;[status, body] = [500, { error: 'internal server error' }]
        }
      }
      if (!quiet) console.log(`${req.method} ${url.pathname}${url.search} -> ${status}`)
      setTimeout(() => res.writeHead(status, { ...cors, 'Content-Type': 'application/json' }).end(JSON.stringify(body)), latencyMs)
    })
  })

  return new Promise((resolve) => {
    server.listen(port, () => {
      if (!quiet) {
        console.log(`Mock FoundIt API on http://localhost:${port}  (${store.size} sample reports, in memory)`)
        console.log('Sample owner token for "Dompet hitam": demo-token-123')
      }
      resolve(server)
    })
  })
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await startMockApi({ port: Number(process.env.MOCK_PORT ?? 8787) })
}
