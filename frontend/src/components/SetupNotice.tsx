/** Shown instead of the app when VITE_API_URL is not configured. */
export function SetupNotice() {
  return (
    <div className="mx-auto max-w-xl rounded-2xl border border-amber-200 bg-amber-50 p-6 text-sm text-amber-900">
      <h2 className="text-base font-semibold">Alamat API belum diatur</h2>
      <p className="mt-2">
        Buat file <code className="rounded bg-white px-1.5 py-0.5 font-mono text-xs">frontend/.env.local</code> berisi alamat Lambda Function URL, lalu jalankan ulang
        server pengembangan:
      </p>
      <pre className="mt-3 overflow-x-auto rounded-lg bg-white p-3 font-mono text-xs text-slate-800">VITE_API_URL=https://xxxxxxxx.lambda-url.us-east-1.on.aws</pre>
      <p className="mt-3">
        <code className="rounded bg-white px-1.5 py-0.5 font-mono text-xs">bash scripts/deploy.sh</code> menulis file itu otomatis. Untuk mencoba tanpa AWS, jalankan{' '}
        <code className="rounded bg-white px-1.5 py-0.5 font-mono text-xs">npm run dev:mock</code>.
      </p>
    </div>
  )
}
