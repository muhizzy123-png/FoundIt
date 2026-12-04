# FoundIt - Kampus Lost & Found

Aplikasi serverless di AWS untuk melaporkan dan mencari barang hilang atau ditemukan di lingkungan kampus.

- **Nama / NIM:** Muhammad Izzuddin Prakoso / 24/537712/TK/59618
- **Track:** C, Serverless (Lambda Function URL + Lambda + DynamoDB)

## 1. Latar Belakang & Use Case
Barang yang hilang di kampus sering tidak kembali karena tidak ada tempat terpusat untuk melapor.
Aplikasi ini menyediakan REST API sederhana agar mahasiswa bisa melaporkan barang hilang,
melaporkan barang yang ditemukan, dan menandai barang yang sudah diklaim.

## 2. Arsitektur

![Architecture](docs/architecture.svg)

Alur request:
Client -> Lambda Function URL -> Lambda (LabRole) -> DynamoDB -> response JSON

| Komponen | Fungsi |
|---|---|
| Lambda Function URL | Pintu masuk HTTPS publik untuk Lambda (routing dilakukan di `handler.py`) |
| AWS Lambda (Python 3.x) | Logika CRUD dan validasi input |
| DynamoDB (`LostFoundItems`) | Penyimpanan data, on-demand |
| IAM (`LabRole`) | Execution role Lambda untuk akses DynamoDB |
| CloudWatch Logs | Log dan debugging |

## 3. Data Entity: `Item`

| Atribut | Tipe | Keterangan |
|---|---|---|
| `itemId` | String (PK) | UUID |
| `title` | String | Nama barang |
| `description` | String | Ciri-ciri barang |
| `type` | String | `lost` atau `found` |
| `location` | String | Lokasi hilang / ditemukan |
| `contact` | String | Kontak pelapor |
| `status` | String | `open` atau `claimed` |
| `createdAt` | String | Timestamp ISO 8601 |

## 4. API Endpoints

| Method | Path | Deskripsi |
|---|---|---|
| POST | `/items` | Buat laporan baru (respons memuat `ownerToken`, hanya sekali) |
| GET | `/items` | Daftar semua barang (opsional `?status=open`) |
| GET | `/items/{id}` | Detail satu barang |
| PUT | `/items/{id}` | Update data / ubah status (perlu header `X-Owner-Token`) |
| DELETE | `/items/{id}` | Hapus laporan (perlu header `X-Owner-Token`) |

Tambahan: `GET /health` untuk uji koneksi Lambda ke DynamoDB, `GET /moderator` untuk memeriksa `X-Admin-Key` (200 benar, 401 tanpa kunci, 403 salah), dan filter `?status=open|claimed` serta `?type=lost|found` pada `GET /items`.

Aturan input:
- `title`, `type`, `location`, `contact` wajib saat membuat laporan. `description` opsional.
- `type` hanya `lost` atau `found`. `status` hanya `open` atau `claimed` (otomatis `open` saat dibuat).
- Batas panjang: `title` 100, `contact` 100, `location` 200, `description` 500 karakter.
- `PUT` bersifat partial update. `itemId`, `createdAt`, dan `updatedAt` diatur server dan tidak dapat diubah.

Kode status: `200` (OK), `201` (dibuat), `400` (input tidak valid), `401` (token tidak dikirim), `403` (token salah), `404` (tidak ditemukan), `405` (method tidak diizinkan), `413` (body terlalu besar), `500` (error server).

### Otorisasi (owner token)
Membaca data bersifat publik. Mengubah atau menghapus dibatasi ke pembuat laporan:

1. `POST /items` mengembalikan field `ownerToken` **satu kali saja**. Server hanya menyimpan hash SHA-256 token itu, dan hash tidak pernah dikembalikan oleh endpoint mana pun.
2. `PUT` dan `DELETE` wajib mengirim header `X-Owner-Token: <token>`. Tanpa header: `401`. Token salah atau milik laporan lain: `403`.
3. Token yang hilang tidak dapat dipulihkan oleh pemiliknya. Jalan keluarnya: moderator menghapus laporan itu, atau laporan kedaluwarsa otomatis (lihat di bawah), atau pelapor membuat laporan baru.
4. Moderasi (opsional): jika Lambda di-deploy dengan `ADMIN_KEY`, request dengan header `X-Admin-Key: <ADMIN_KEY>` boleh mengubah atau menghapus laporan apa pun.

```bash
# buat laporan, simpan ownerToken dari respons
curl -X POST https://<function-url-id>.lambda-url.us-east-1.on.aws/items \
  -H "Content-Type: application/json" \
  -d '{"title":"Dompet hitam","type":"lost","location":"Gedung C","contact":"08xx"}'

# tandai sudah diklaim (perlu token)
curl -X PUT https://<function-url-id>.lambda-url.us-east-1.on.aws/items/<itemId> \
  -H "Content-Type: application/json" -H "X-Owner-Token: <ownerToken>" \
  -d '{"status":"claimed"}'
```

### Kedaluwarsa otomatis
Setiap laporan memiliki atribut internal `expiresAt` (epoch detik) sejauh `TTL_DAYS` hari ke depan (bawaan 90, `0` = tidak pernah kedaluwarsa). Membuat atau mengubah laporan memperpanjangnya. DynamoDB TTL (diaktifkan oleh `scripts/deploy.sh`) menghapus laporan yang lewat batas di latar belakang, biasanya dalam beberapa hari, dan API langsung menyembunyikan laporan yang sudah lewat batas (`404`). `expiresAt` tidak pernah dikembalikan oleh API. Atur lewat `TTL_DAYS` di `.env` atau shell saat deploy.

CORS untuk klien browser dikonfigurasi pada Function URL oleh `scripts/deploy.sh` (header yang diizinkan: `content-type`, `x-owner-token`, `x-admin-key`).

## 5. Security & IAM
- Lambda memakai `LabRole` (Learner Lab tidak mengizinkan pembuatan role baru).
- Input divalidasi di Lambda sebelum ditulis ke DynamoDB.
- Tabel DynamoDB tidak diekspos langsung, akses hanya lewat Lambda dengan LabRole.
- Tidak ada credential di dalam repo.
- API Gateway tidak tersedia di Learner Lab (ditolak `apigateway:POST`), sehingga Lambda Function URL dipakai sebagai entry point.
- Function URL bersifat publik (`AuthType NONE`), sehingga validasi input dan owner token di Lambda menjadi penjaga utama (lihat bagian Otorisasi).
- `ADMIN_KEY` (opsional) disimpan sebagai environment variable Lambda, tidak pernah di repository. Isi lewat `ADMIN_KEY=<nilai> bash scripts/deploy.sh`; deploy tanpa nilai itu menonaktifkan moderasi.

## 6. Struktur Repository

```
kampus-lostfound-aws/
├── README.md
├── .gitignore
├── .gitattributes
├── config/                     contoh konfigurasi (hanya placeholder, tanpa credential)
│   ├── env.example             contoh file .env (ADMIN_KEY, TTL_DAYS, dll.)
│   └── aws/
│       ├── credentials.example
│       └── config.example
├── docs/
│   ├── architecture.svg
│   ├── architecture.drawio
│   ├── design-brief.md
│   ├── design-brief.pdf
│   └── evidence-api-test.txt
├── lambda/
│   └── handler.py              API: CRUD, otorisasi, moderator, kedaluwarsa
├── events/                     contoh event untuk tab Test di console Lambda
│   ├── health.json
│   ├── create-item.json
│   └── list-items.json
├── scripts/
│   ├── deploy.sh               deploy backend dan frontend (idempoten): all | backend | frontend
│   ├── test_api.sh             uji seluruh endpoint
│   └── load_env.sh             membaca .env
├── frontend/                   aplikasi web FoundIt (React + Vite + TypeScript + Tailwind)
│   ├── package.json
│   ├── vite.config.ts
│   ├── tsconfig.json
│   ├── index.html
│   ├── env.example             contoh frontend/.env.local (VITE_API_URL)
│   ├── public/
│   │   └── favicon.svg
│   ├── dev/                    API tiruan lokal untuk pengembangan tanpa AWS
│   │   ├── mock-api.mjs
│   │   └── dev-mock.mjs
│   └── src/
│       ├── main.tsx
│       ├── App.tsx             halaman utama: daftar, filter, alur lapor
│       ├── api.ts              klien API (token pemilik dan kunci moderator)
│       ├── types.ts
│       ├── index.css
│       ├── vite-env.d.ts
│       ├── components/
│       │   ├── ItemCard.tsx
│       │   ├── ItemDetail.tsx
│       │   ├── ItemForm.tsx
│       │   ├── TokenDialog.tsx
│       │   ├── ModeratorDialog.tsx
│       │   ├── Modal.tsx
│       │   ├── Badges.tsx
│       │   └── SetupNotice.tsx
│       └── lib/
│           ├── tokens.ts       penyimpanan token (localStorage) dan kunci moderator (sessionStorage)
│           ├── filter.ts
│           ├── format.ts
│           └── lib.test.ts
└── screenshots/                bukti setup AWS (disamarkan)
```

## 7. Deployment Plan

1. Buat tabel DynamoDB `LostFoundItems` (partition key `itemId` String, on-demand, region us-east-1).
2. Buat fungsi Lambda, upload `lambda/handler.py`, set execution role ke `LabRole`.
3. Aktifkan Function URL (`AuthType NONE`) pada fungsi Lambda, dan implementasikan routing sesuai tabel endpoint di `handler.py`.
4. Catat Function URL dari konfigurasi Lambda.
5. Uji dengan `curl` / Postman.

Semua langkah di atas dapat dijalankan ulang sekaligus (idempoten) dengan:

```bash
bash scripts/deploy.sh
```

Skrip memakai dua profile AWS CLI: `default` (credential Learner Lab, untuk Lambda dan Function URL) dan `iam` (IAM user, untuk membuat tabel DynamoDB). Nama profile dapat diubah lewat `LAMBDA_PROFILE` dan `DDB_PROFILE`. Credential disimpan di luar repository (`~/.aws/credentials`). Contoh format file ada di `config/aws/credentials.example` dan `config/aws/config.example` (hanya placeholder: salin ke `~/.aws/`, hapus `.example`, lalu isi dengan credential sendiri).

Pengaturan opsional seperti `ADMIN_KEY` dapat ditulis di file `.env` di root repository (contoh: `config/env.example`). File itu diabaikan git dan dibaca otomatis oleh `deploy.sh` dan `test_api.sh` (hanya dibaca, tidak dijalankan, dan hanya kunci yang dikenal). Nilai yang sudah di-set di shell lebih diutamakan daripada isi `.env`.

### Deploy backend dan frontend dengan satu skrip

```bash
bash scripts/deploy.sh             # backend lalu frontend (akun lab baru atau habis reset)
bash scripts/deploy.sh backend     # hanya backend (DynamoDB, Lambda, Function URL)
bash scripts/deploy.sh frontend    # hanya frontend (build, S3, CloudFront)
```

Urutannya penting karena frontend dibangun terhadap Function URL yang dibuat oleh langkah backend. Setelah perubahan kecil, cukup jalankan bagian yang relevan. Seluruh langkah idempoten, jadi kalau gagal di tengah (misalnya koneksi putus) jalankan ulang saja.

### Hosting frontend (S3 + CloudFront)

Langkah `frontend` pada skrip di atas melakukan hosting.

Langkah ini membangun `frontend/` terhadap Function URL yang aktif, membuat bucket S3 **privat** (semua akses publik diblokir), menaruh CloudFront (HTTPS) di depannya dengan origin access control, dan hanya mengizinkan distribusi itu membaca bucket. CloudFront biasanya butuh 5 sampai 15 menit. Setelah aktif, skrip mempersempit CORS Function URL ke alamat situs itu (ditambah `http://localhost:5173` untuk pengembangan). Langkah backend mengenali distribusi tersebut dan mempertahankan CORS yang sama saat dijalankan ulang. Menjalankan lagi mengunggah build terbaru dan mengosongkan cache CloudFront.

Rantai lengkap: Browser -> CloudFront -> S3 (frontend), dan Browser -> Lambda Function URL -> Lambda -> DynamoDB (API).

Uji seluruh endpoint CRUD (membuat satu item sementara lalu menghapusnya):

```bash
bash scripts/test_api.sh https://<function-url-id>.lambda-url.us-east-1.on.aws
```

Contoh event untuk tab Test di console Lambda ada di folder `events/` (`health.json`, `create-item.json`, `list-items.json`).

## 8. Bukti Setup AWS (Week 12)

Catatan:
- Screenshot di repository ini disamarkan (ID akun AWS dan Function URL ditutup kotak hitam). Versi asli dikirim langsung ke dosen.
- Screenshot diambil pada sesi lab sebelumnya. Lab kemudian di-reset sehingga akun AWS, ID akun, dan Function URL berganti, dan seluruh resource dibangun ulang dengan `scripts/deploy.sh`. Hasil uji CRUD (`screenshots/crud-test.png` dan `docs/evidence-api-test.txt`) berasal dari akun yang aktif sekarang.

| Bukti | File |
|---|---|
| Tabel DynamoDB `LostFoundItems` berstatus Active (partition key `itemId`, on-demand) | `screenshots/dynamodb-table.png` |
| Fungsi Lambda `LostFoundHandler` dan Function URL | `screenshots/lambda-function-url.png` |
| Environment variable `TABLE_NAME` = `LostFoundItems` | `screenshots/lambda-env.png` |
| Execution role Lambda = `LabRole` | `screenshots/lambda-labrole.png` |
| Log group CloudWatch `/aws/lambda/LostFoundHandler` | `screenshots/cloudwatch-logs.png` |
| Uji koneksi end-to-end: `GET /health` mengembalikan `{"status":"ok","table":"LostFoundItems"}` | `screenshots/curl-health.png` |
| Log eksekusi Lambda (`START`, `END`, `REPORT`) lewat `aws logs tail` | `screenshots/logs-tail.png` |
| Uji end-to-end seluruh endpoint CRUD (22 pengecekan, semua lulus) | `screenshots/crud-test.png`, `docs/evidence-api-test.txt` |

Rantai yang terbukti: Client -> Lambda Function URL -> Lambda (LabRole) -> DynamoDB, plus CloudWatch Logs.

## 9. Progress

- [x] Pilih use case dan track
- [x] Design brief dan diagram
- [x] Tabel DynamoDB
- [x] Lambda handler dasar (`/health`)
- [x] Function URL aktif dan routing pertama (`GET /health`)
- [x] CRUD lengkap (create, list, get, update, delete) dan lulus uji end-to-end

## 10. Frontend (aplikasi web FoundIt)

Aplikasi web satu halaman (React + Vite + TypeScript + Tailwind) di folder `frontend/` yang memanggil API di atas langsung dari browser.

Fitur: daftar laporan dengan pencarian, filter jenis (hilang/ditemukan) dan status, detail laporan, form lapor barang, serta mengubah, menandai sudah diklaim, dan menghapus laporan milik sendiri. Pembuat laporan menerima `ownerToken` sekali saja; token disimpan otomatis di `localStorage` browser dan dipakai untuk aksi ubah atau hapus. Laporan yang dibuat di browser lain dapat dikelola dengan menempelkan token lewat tombol "Saya pembuat laporan ini".

Menjalankan (perlu Node.js 20 atau lebih baru):

```bash
cd frontend
npm install
npm run dev        # http://localhost:5173, membaca alamat API dari frontend/.env.local
```

- `bash scripts/deploy.sh` menulis `frontend/.env.local` (berisi `VITE_API_URL=<Function URL>`) secara otomatis. File itu diabaikan git. Contoh isinya ada di `frontend/env.example`.
- `npm run dev:mock` menjalankan API tiruan di memori beserta server Vite, untuk mencoba aplikasi tanpa AWS (laporan contoh sudah terisi; token contoh `demo-token-123` untuk laporan "Dompet hitam").
- `npm test` menjalankan uji unit, dan `npm run build` memeriksa tipe lalu membuat versi produksi di `frontend/dist`.

Mode moderator: buka `<alamat-app>/#moderator` dan masukkan `ADMIN_KEY`. Kunci dicek ke server dan hanya disimpan di tab itu (`sessionStorage`, hilang saat tab ditutup). Selama aktif, tombol ubah, klaim, dan hapus tersedia untuk semua laporan, dan lencana "Moderator" muncul di header. Tidak ada tautan ke mode ini di UI.

Hosting di AWS dijelaskan di bagian 7 (`bash scripts/deploy.sh frontend`). Sebelum frontend di-host, CORS di Function URL mengizinkan semua origin; sesudahnya hanya situs CloudFront dan server dev lokal.

## 11. Catatan & Keterbatasan
- Memakai AWS Learner Lab, sehingga resource mengikuti batas sesi lab.
- Region: us-east-1.
- Filter data (`?status=open`) dilakukan di Lambda setelah `Scan`, sehingga cocok untuk skala kecil.
- Field `contact` tampil untuk semua pengunjung (aplikasi tanpa akun). Pelapor yang tidak ingin menaruh nomor pribadi dapat mengisinya dengan titik serah, misalnya "Titip di pos satpam Gedung C".
- Alamat situs berupa `*.cloudfront.net` yang dibuat otomatis. Domain kustom tidak tersedia di sandbox (Route 53 tidak dapat mendaftarkan domain, dan ACM tidak termasuk layanan yang diizinkan).
