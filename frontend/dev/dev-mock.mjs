// Starts the in-memory mock API and the Vite dev server wired to it:  npm run dev:mock
import { createServer } from 'vite'
import { startMockApi } from './mock-api.mjs'

const apiPort = Number(process.env.MOCK_PORT ?? 8787)
await startMockApi({ port: apiPort })

// Vite exposes process.env.VITE_* to the app, and this beats any frontend/.env.local value.
process.env.VITE_API_URL = `http://localhost:${apiPort}`

const server = await createServer()
await server.listen()
server.printUrls()
