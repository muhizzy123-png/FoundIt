# FoundIt - Kampus Lost & Found

Aplikasi web serverless di AWS untuk melaporkan dan mencari barang hilang atau ditemukan di lingkungan kampus.

- **Nama / NIM:** Muhammad Izzuddin Prakoso / 24/537712/TK/59618
- **Track:** C, Serverless (S3 + CloudFront, Lambda Function URL, Lambda, DynamoDB)
- **Video demo:** [Google Drive](https://drive.google.com/file/d/1tCdBLhvyIZKEHURQZiqbBpP9cB1l1X-m/view?usp=sharing)

Isi: [1. Latar belakang](#1-latar-belakang--fitur) · [2. Arsitektur](#2-arsitektur-as-built) · [3. Data](#3-data-entity-item) · [4. API](#4-api-endpoints) · [5. Security](#5-security--iam) · [6. Struktur repo](#6-struktur-repository) · [7. Deployment](#7-deployment) · [8. Cleanup](#8-cleanup) · [9. Pengujian & bukti](#9-pengujian--bukti) · [10. Frontend](#10-frontend) · [11. Progress](#11-progress) · [12. Keterbatasan](#12-keterbatasan)

## 1. Latar Belakang & Fitur
Barang yang hilang di kampus sering tidak kembali karena tidak ada tempat terpusat untuk melapor atau mencari. Laporan biasanya tersebar di grup chat dan papan pengumuman, sehingga cepat tenggelam. FoundIt menyediakan satu tempat untuk itu, tanpa perlu membuat akun.

Fitur:
- Melaporkan barang **hilang** atau **ditemukan**, lengkap dengan lokasi, ciri-ciri, dan kontak atau titik serah (misalnya pos satpam).
- Mencari laporan (nama, ciri-ciri, lokasi) dan menyaring berdasarkan jenis dan status.
- Pelapor dapat mengubah, menandai **sudah diklaim**, atau menghapus laporannya sendiri, dengan token pemilik yang diterima sekali saat melapor.
- Mode **moderator** untuk menghapus atau mengubah laporan apa pun, misalnya saat pelapor kehilangan token.
- Laporan **kedaluwarsa otomatis** (bawaan 90 hari setelah aktivitas terakhir).

## 2. Arsitektur (as-built)

![Architecture](docs/architecture.svg)

Ada dua alur:

```
Halaman web : Browser -> CloudFront (HTTPS) -> S3 (bucket privat, hanya CloudFront yang boleh membaca)
API         : Browser -> Lambda Function URL (HTTPS) -> Lambda (LabRole) -> DynamoDB
Log         : Lambda -> CloudWatch Logs
```

### Layanan AWS yang digunakan

| Layanan | Peran dalam FoundIt |
|---|---|
| Amazon S3 | Menyimpan hasil build frontend. Bucket **privat** (Block Public Access aktif). |
| Amazon CloudFront | Menyajikan frontend lewat HTTPS dengan cache. Origin access control (OAC) membuat hanya distribusi ini yang boleh membaca bucket. |
| AWS Lambda (Python 3.12) | Seluruh logika API: routing, validasi, otorisasi, CRUD. |
| Lambda Function URL | Pintu masuk HTTPS publik ke Lambda, dengan CORS dikunci ke situs CloudFront. |
| Amazon DynamoDB (`LostFoundItems`) | Penyimpanan laporan, mode on-demand, dengan TTL pada atribut `expiresAt`. |
| IAM (`LabRole`) | Execution role Lambda (Learner Lab tidak mengizinkan membuat role baru). |
| Amazon CloudWatch Logs | Log eksekusi Lambda untuk debugging. |

### Pilihan desain dan trade-off

| Keputusan | Alasan | Trade-off |
|---|---|---|
| **Lambda Function URL**, bukan API Gateway | API Gateway ditolak di Learner Lab (`apigateway:POST`). Function URL gratis dan cukup untuk CRUD. | Tidak ada throttling, usage plan, atau integrasi WAF bawaan. Routing dan otorisasi ditulis sendiri di `handler.py`. |
| **DynamoDB**, bukan RDS | Tanpa server untuk dikelola dan tanpa biaya saat idle. Pola aksesnya sederhana (kunci `itemId`). TTL tersedia bawaan. | Tidak ada query bebas atau join. Daftar memakai `Scan` (cukup untuk ratusan laporan, perlu GSI dan paginasi bila membesar). |
| **S3 + CloudFront**, bukan EC2 | Frontend hanya file statis: tanpa server, HTTPS, dan cache global. Bucket tetap privat lewat OAC. | Pembuatan distribusi butuh 5 sampai 15 menit, dan cache perlu di-invalidate saat update. Domain kustom tidak tersedia di sandbox. |
| **Owner token**, bukan akun (Cognito) | Tanpa pendaftaran: pelapor langsung bisa melapor. Server hanya menyimpan hash token. | Token yang hilang tidak bisa dipulihkan oleh pemiliknya. Jalan keluarnya: moderator atau kedaluwarsa otomatis. |
| **Moderator lewat `ADMIN_KEY`** | Satu kunci di environment variable Lambda, tanpa layanan identitas tambahan. | Kunci bersama: mengganti kunci berarti deploy ulang. |
| **TTL kedaluwarsa** | Laporan lama tidak relevan dan laporan dengan token hilang tidak menggantung selamanya. | Laporan lama terhapus otomatis (diperpanjang tiap kali diubah). |

## 3. Data Entity: `Item`

| Atribut | Tipe | Keterangan |
|---|---|---|
| `itemId` | String (PK) | UUID |
| `title` | String | Nama barang |
| `description` | String | Ciri-ciri barang (opsional) |
| `type` | String | `lost` atau `found` |
| `location` | String | Lokasi hilang / ditemukan |
| `contact` | String | Kontak pelapor atau titik serah |
| `status` | String | `open` atau `claimed` |
| `createdAt` | String | Timestamp ISO 8601 |
| `updatedAt` | String | Timestamp ISO 8601 |

Dua atribut internal disimpan di tabel tetapi **tidak pernah dikembalikan** oleh API: `ownerTokenHash` (SHA-256 dari token pemilik) dan `expiresAt` (epoch detik, dipakai TTL).

## 4. API Endpoints

| Method | Path | Deskripsi |
|---|---|---|
| POST | `/items` | Buat laporan baru (respons memuat `ownerToken`, hanya sekali) |
| GET | `/items` | Daftar laporan, filter `?status=open\|claimed` dan `?type=lost\|found` |
| GET | `/items/{id}` | Detail satu laporan |
| PUT | `/items/{id}` | Ubah data atau status (perlu `X-Owner-Token`) |
| DELETE | `/items/{id}` | Hapus laporan (perlu `X-Owner-Token`) |
| GET | `/health` | Uji koneksi Lambda ke DynamoDB |
| GET | `/moderator` | Periksa `X-Admin-Key` (200 benar, 401 tanpa kunci, 403 salah) |

Aturan input:
- `title`, `type`, `location`, `contact` wajib saat membuat laporan. `description` opsional.
- `type` hanya `lost` atau `found`. `status` hanya `open` atau `claimed` (otomatis `open` saat dibuat).
- Batas panjang: `title` 100, `contact` 100, `location` 200, `description` 500 karakter. Body maksimal 10 KB.
- `PUT` bersifat partial update. `itemId`, `createdAt`, `updatedAt`, dan field internal diatur server dan tidak dapat diubah.

Kode status: `200` (OK), `201` (dibuat), `400` (input tidak valid), `401` (token tidak dikirim), `403` (token salah), `404` (tidak ditemukan atau sudah kedaluwarsa), `405` (method tidak diizinkan), `413` (body terlalu besar), `500` (error server).

### Otorisasi (owner token)
Membaca data bersifat publik. Mengubah atau menghapus dibatasi ke pembuat laporan:

1. `POST /items` mengembalikan `ownerToken` **satu kali saja**. Server hanya menyimpan hash SHA-256 token itu.
2. `PUT` dan `DELETE` wajib mengirim header `X-Owner-Token: <token>`. Tanpa header: `401`. Token salah atau milik laporan lain: `403`. Urutan pengecekan: `404`, lalu `401`/`403`, lalu `400`.
3. Token yang hilang tidak dapat dipulihkan oleh pemiliknya. Jalan keluarnya: moderator menghapus laporan itu, laporan kedaluwarsa otomatis, atau pelapor membuat laporan baru.
4. Moderasi (opsional): jika Lambda di-deploy dengan `ADMIN_KEY`, request dengan header `X-Admin-Key: <ADMIN_KEY>` boleh mengubah atau menghapus laporan apa pun.

```bash
# buat laporan, simpan ownerToken dari respons
curl -X POST <FUNCTION_URL>/items \
  -H "Content-Type: application/json" \
  -d '{"title":"Dompet hitam","type":"lost","location":"Gedung C","contact":"Pos satpam Gedung C"}'

# tandai sudah diklaim (perlu token)
curl -X PUT <FUNCTION_URL>/items/<itemId> \
  -H "Content-Type: application/json" -H "X-Owner-Token: <ownerToken>" \
  -d '{"status":"claimed"}'
```

### Kedaluwarsa otomatis
Setiap laporan memiliki `expiresAt` sejauh `TTL_DAYS` hari ke depan (bawaan 90, `0` = tidak pernah). Membuat atau mengubah laporan memperpanjangnya. DynamoDB TTL (diaktifkan oleh `scripts/deploy.sh`) menghapus laporan yang lewat batas di latar belakang, biasanya dalam beberapa hari, dan API langsung menyembunyikan laporan yang sudah lewat batas (`404`). Atur lewat `TTL_DAYS` di `.env` atau shell saat deploy.

### CORS
Dikonfigurasi pada Function URL oleh `scripts/deploy.sh` (header yang diizinkan: `content-type`, `x-owner-token`, `x-admin-key`). Sebelum frontend di-host, semua origin diizinkan. Sesudahnya hanya situs CloudFront dan `http://localhost:5173` (server dev).

## 5. Security & IAM
- **HTTPS di seluruh jalur.** CloudFront mengalihkan HTTP ke HTTPS, dan Function URL hanya HTTPS.
- **Bucket S3 privat.** Block Public Access aktif, dan bucket policy hanya mengizinkan `cloudfront.amazonaws.com` untuk distribusi FoundIt (kondisi `AWS:SourceArn`). Akses langsung ke S3 menghasilkan `403`.
- **CORS dikunci** ke situs CloudFront (dan server dev lokal), origin lain tidak mendapat header izin.
- **Owner token:** acak 32 byte (`secrets.token_urlsafe`), hanya hash SHA-256 yang disimpan, dibandingkan dengan `hmac.compare_digest` (waktu konstan), dan hash tidak pernah dikembalikan.
- **Moderator:** `ADMIN_KEY` disimpan sebagai environment variable Lambda, tidak pernah di repository. Tanpa nilai itu, moderasi nonaktif. Di browser, kunci hanya disimpan di `sessionStorage` tab tersebut.
- **Validasi input** di Lambda sebelum menulis ke DynamoDB: field wajib, nilai yang diizinkan, batas panjang, batas body 10 KB, field read-only ditolak, dan ID harus berupa UUID.
- **Error bersih:** error tak terduga mengembalikan `500` generik, detailnya hanya ke CloudWatch Logs.
- **Tabel DynamoDB tidak diekspos langsung**, akses hanya lewat Lambda dengan `LabRole`.
- **Tidak ada credential di repository.** `.gitignore` memblokir `.env`, credential AWS, dan file rahasia. Hanya file contoh (`*.example`) berisi placeholder.
- Function URL bersifat publik (`AuthType NONE`), sehingga validasi input dan owner token di Lambda menjadi penjaga utama.

Keterbatasan keamanan yang diketahui: belum ada rate limiting atau WAF, kunci moderator bersifat bersama, `LabRole` lebih luas dari yang diperlukan (batasan Learner Lab), dan kontak pelapor tampil publik.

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
│   ├── evidence-api-test.txt
│   └── evidence-resilience.txt
├── lambda/
│   └── handler.py              API: CRUD, otorisasi, moderator, kedaluwarsa
├── events/                     contoh event untuk tab Test di console Lambda
│   ├── health.json
│   ├── create-item.json
│   └── list-items.json
├── scripts/
│   ├── deploy.sh               deploy backend dan frontend (idempoten), serta cleanup
│   ├── test_api.sh             uji seluruh endpoint
│   ├── test_resilience.sh      uji persistensi dan failure/recovery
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
└── screenshots/                bukti setup dan pengujian AWS (disamarkan)
    ├── week-12/                setup awal: tabel, Lambda, Function URL, log, uji CRUD
    └── week-14/                deployment final: aplikasi, S3, CloudFront, Lambda, DynamoDB, CloudWatch, pengujian
```

## 7. Deployment

Prasyarat: AWS Learner Lab yang aktif, AWS CLI, Python 3, Node.js 20 atau lebih baru, dan Bash (Git Bash di Windows).

**1. Credential.** Skrip memakai dua profile AWS CLI karena batasan lab: `default` (credential Learner Lab, untuk Lambda, S3, CloudFront) dan `iam` (IAM user lab, untuk membuat tabel DynamoDB). Nama profile dapat diubah lewat `LAMBDA_PROFILE` dan `DDB_PROFILE`. Credential disimpan di luar repository (`~/.aws/credentials`). Format file ada di `config/aws/credentials.example` dan `config/aws/config.example` (hanya placeholder: salin ke `~/.aws/`, hapus `.example`, lalu isi dengan credential sendiri). Credential `default` berganti tiap sesi lab, jadi perbarui setelah Start Lab.

**2. Pengaturan opsional.** Tulis di file `.env` di root repository (contoh: `config/env.example`), yang diabaikan git dan dibaca otomatis oleh skrip (hanya dibaca, tidak dijalankan, dan hanya kunci yang dikenal). Nilai yang sudah di-set di shell lebih diutamakan.

```
ADMIN_KEY=<16+ karakter: huruf, angka, - atau _>   # mengaktifkan mode moderator
TTL_DAYS=90                                         # lama laporan sebelum kedaluwarsa (0 = tidak pernah)
```

**3. Deploy:**

```bash
bash scripts/deploy.sh             # backend lalu frontend (akun lab baru atau habis reset)
bash scripts/deploy.sh backend     # hanya backend (DynamoDB, Lambda, Function URL)
bash scripts/deploy.sh frontend    # hanya frontend (build, S3, CloudFront)
```

Skrip bersifat **idempoten**: aman dijalankan ulang, dan kalau gagal di tengah (misalnya koneksi putus) cukup dijalankan lagi. Urutannya penting karena frontend dibangun terhadap Function URL yang dibuat oleh langkah backend.

Langkah backend: membuat tabel `LostFoundItems` (partition key `itemId` String, on-demand) dan mengaktifkan TTL, mengemas `lambda/handler.py` lalu membuat atau memperbarui fungsi Lambda (execution role `LabRole`), membuat Function URL (`AuthType NONE`) beserta CORS dan dua izin publiknya, menulis `frontend/.env.local`, lalu memeriksa `GET /health`.

Langkah frontend: membangun `frontend/` terhadap Function URL yang aktif, membuat bucket S3 **privat**, mengunggah build, membuat CloudFront (HTTPS) dengan origin access control, memasang bucket policy yang hanya mengizinkan distribusi itu, menunggu CloudFront aktif (5 sampai 15 menit), lalu mempersempit CORS Function URL ke situs itu. Hasilnya `Site: https://<id>.cloudfront.net`. Menjalankan lagi mengunggah build terbaru dan mengosongkan cache.

**4. Verifikasi:**

```bash
bash scripts/test_api.sh <FUNCTION_URL>
```

Contoh event untuk tab Test di console Lambda ada di folder `events/` (`health.json`, `create-item.json`, `list-items.json`).

## 8. Cleanup

Untuk menghapus seluruh resource yang dibuat oleh `deploy.sh` dan tidak meninggalkan sisa di akun:

```bash
bash scripts/deploy.sh cleanup --dry-run   # hanya menampilkan apa yang ditemukan
bash scripts/deploy.sh cleanup             # menghapus, setelah meminta ketik "hapus"
```

Yang dihapus: distribusi CloudFront (dinonaktifkan dulu, lalu dihapus setelah status `Deployed`, 5 sampai 15 menit) beserta origin access control, bucket S3 (isinya dikosongkan lebih dulu), fungsi Lambda beserta Function URL-nya, tabel DynamoDB `LostFoundItems` (**seluruh laporan ikut terhapus**), dan log group CloudWatch `/aws/lambda/LostFoundHandler`. File `frontend/.env.local` lokal juga dihapus.

Cleanup bersifat permanen: seluruh data hilang dan situs tidak lagi dapat diakses. Untuk membangun ulang, jalankan `bash scripts/deploy.sh`. Kedua profile AWS (`default` dan `iam`) harus aktif (credential lab belum kedaluwarsa). Setelah cleanup selesai, sesi lab dapat diakhiri (End Lab).

## 9. Pengujian & Bukti

### Uji otomatis

| Uji | Cara menjalankan | Cakupan |
|---|---|---|
| API end-to-end | `bash scripts/test_api.sh <FUNCTION_URL>` | 43 pengecekan: CRUD, validasi input (`400`), owner token (`401`/`403`), field yang tidak boleh bocor (`ownerTokenHash`, `expiresAt`), kunci moderator (`401`/`403`/`200`), routing (`404`/`405`), dan persistensi hasil update (baca ulang setelah tulis). Item uji dibuat lalu dihapus. |
| Persistensi dan failure/recovery | `bash scripts/test_resilience.sh` | 29 pengecekan dalam tiga skenario, lihat di bawah. **API sengaja dibuat gagal sekitar 2 menit**, lalu dipulihkan otomatis. |
| Unit frontend | `cd frontend && npm test` | 9 tes: filter, format waktu, penyimpanan token. |
| Build frontend | `cd frontend && npm run build` | Pemeriksaan tipe TypeScript dan build produksi. |

Hasil uji disimpan di `docs/evidence-api-test.txt` (API, 43 pengecekan) dan `docs/evidence-resilience.txt` (persistensi dan failure/recovery, 29 pengecekan). URL pada keduanya diganti `<FUNCTION_URL>`.

### Persistensi dan failure/recovery
`scripts/test_resilience.sh` menguji deployment yang sedang berjalan, dengan pengaman yang memulihkan layanan bila skrip terhenti:

| Skenario | Yang diuji | Hasil |
|---|---|---|
| **A. Persistensi** | Laporan dibuat, lalu Lambda **di-deploy ulang** (lingkungan eksekusi baru). Data harus sama, token pemilik masih berlaku, item ada di DynamoDB, hanya hash token yang tersimpan (token asli tidak), dan `expiresAt` terisi untuk TTL. | A1 sampai A11 lulus |
| **B. Failure** | Lambda diarahkan ke tabel yang tidak ada. API menjawab `500` generik tanpa membocorkan detail (traceback, ARN, nama tabel). Input tidak valid tetap `400` dan route asing tetap `404` karena tidak butuh database. Error tercatat di CloudWatch Logs. | B1 sampai B10 lulus |
| **C. Recovery** | `deploy.sh backend` memulihkan layanan (sekitar 1,5 menit). Data yang ditulis sebelum kegagalan utuh, dan penulisan baru berjalan lagi. | C1 sampai C7 lulus |

Pemulihan memakai skrip yang sama dengan deployment awal, sehingga pemulihan setelah kegagalan dan setelah lab di-reset adalah prosedur yang sama (satu perintah).

### Bukti deployment dan aplikasi

Catatan:
- Screenshot di repository ini disamarkan (ID akun AWS, Function URL, dan token contoh ditutup kotak hitam) karena repository bersifat publik.
- Folder `screenshots/week-14/` (bernomor 01 sampai 30) berasal dari deployment terbaru. Hasil uji (`docs/evidence-api-test.txt` dan `docs/evidence-resilience.txt`) berasal dari deployment yang sama. Folder `screenshots/week-12/` (bagian "Bukti setup awal") diambil pada sesi lab sebelumnya; setelah lab di-reset, akun AWS, ID akun, dan Function URL berganti dan seluruh resource dibangun ulang dengan `scripts/deploy.sh`.

**Deployment**

| Bukti | File |
|---|---|
| Hasil `deploy.sh`: tabel dan TTL, Lambda, Function URL, build, bucket S3 privat, CloudFront, dan bucket policy | `screenshots/week-14/01-terminal-deploy-proses.png` |
| Akhir `deploy.sh`: alamat situs dan pengecekan CORS (preflight 200) | `screenshots/week-14/02-terminal-deploy-hasil.png` |

**Aplikasi**

| Bukti | File |
|---|---|
| Daftar laporan dengan filter bawaan (masih terbuka) | `screenshots/week-14/03-app-daftar-semua-laporan.png` |
| Filter jenis: hilang | `screenshots/week-14/04-app-filter-hilang.png` |
| Filter jenis: ditemukan | `screenshots/week-14/05-app-filter-ditemukan.png` |
| Filter status: sudah diklaim | `screenshots/week-14/06-app-filter-sudah-diklaim.png` |
| Pencarian kata kunci | `screenshots/week-14/07-app-pencarian-kunci.png` |
| Form lapor barang (jenis, nama, lokasi, kontak atau titik serah, ciri-ciri) | `screenshots/week-14/08-app-form-lapor-barang.png` |
| Token pemilik yang hanya tampil sekali (token ditutup) | `screenshots/week-14/09-app-dialog-token-pemilik.png` |
| Detail laporan milik sendiri: tandai diklaim, ubah, hapus | `screenshots/week-14/10-app-detail-laporan-milik-sendiri.png` |
| Detail laporan orang lain: tombol "Saya pembuat laporan ini" | `screenshots/week-14/11-app-detail-laporan-orang-lain.png` |
| Token yang salah ditolak server | `screenshots/week-14/12-app-token-salah-ditolak.png` |
| Mode moderator aktif (lencana "Moderator") | `screenshots/week-14/13-app-mode-moderator-aktif.png` |
| Tampilan mobile | `screenshots/week-14/14-app-tampilan-mobile.png` |

**Infrastruktur di AWS Console**

| Bukti | File |
|---|---|
| Isi bucket S3 (`index.html`, `favicon.svg`, `assets/`) | `screenshots/week-14/15-s3-isi-bucket.png` |
| Block all public access: On | `screenshots/week-14/16-s3-block-public-access.png` |
| Bucket policy yang hanya mengizinkan distribusi CloudFront (OAC) | `screenshots/week-14/17-s3-bucket-policy-oac.png` |
| Origin distribusi CloudFront: bucket S3 dengan origin access control | `screenshots/week-14/18-cloudfront-origin-s3-oac.png` |
| Behavior: Redirect HTTP to HTTPS, cache policy CachingOptimized | `screenshots/week-14/19-cloudfront-behavior-redirect-https.png` |
| Lambda: runtime Python 3.12 dan handler | `screenshots/week-14/20-lambda-runtime-python312.png` |
| Lambda: execution role `LabRole` | `screenshots/week-14/21-lambda-execution-role-labrole.png` |
| Function URL (Auth type NONE) dan CORS: hanya situs CloudFront dan localhost | `screenshots/week-14/22-lambda-function-url-cors.png` |
| DynamoDB: tabel `LostFoundItems` Active, on-demand, partition key `itemId` | `screenshots/week-14/23-dynamodb-tabel-overview.png` |
| DynamoDB: TTL aktif pada atribut `expiresAt` | `screenshots/week-14/24-dynamodb-ttl-expiresat.png` |
| DynamoDB: item dengan `ownerTokenHash` dan `expiresAt` (token asli tidak disimpan) | `screenshots/week-14/25-dynamodb-item-ownertokenhash.png` |
| CloudWatch: log eksekusi normal (`START`, `END`, `REPORT`) | `screenshots/week-14/26-cloudwatch-log-normal.png` |
| CloudWatch: error saat uji kegagalan (`unhandled error: ResourceNotFoundException`) | `screenshots/week-14/27-cloudwatch-log-error-uji-kegagalan.png` |

**Pengujian**

| Bukti | File |
|---|---|
| Uji API: 43 pengecekan, semua lulus | `screenshots/week-14/28-terminal-test-api-43-pass.png`, `docs/evidence-api-test.txt` |
| Uji persistensi dan failure/recovery: 29 pengecekan, semua lulus | `screenshots/week-14/29-terminal-test-resilience-29-pass.png`, `docs/evidence-resilience.txt` |
| Uji unit frontend: 9 tes lulus | `screenshots/week-14/30-terminal-test-unit-frontend-9-pass.png` |

**Bukti setup awal (`screenshots/week-12/`, sesi lab sebelumnya)**

| Bukti | File |
|---|---|
| Tabel DynamoDB `LostFoundItems` berstatus Active (partition key `itemId`, on-demand) | `screenshots/week-12/dynamodb-table.png` |
| Fungsi Lambda `LostFoundHandler` dan Function URL | `screenshots/week-12/lambda-function-url.png` |
| Environment variable `TABLE_NAME` = `LostFoundItems` | `screenshots/week-12/lambda-env.png` |
| Execution role Lambda = `LabRole` | `screenshots/week-12/lambda-labrole.png` |
| Log group CloudWatch `/aws/lambda/LostFoundHandler` | `screenshots/week-12/cloudwatch-logs.png` |
| Uji koneksi end-to-end: `GET /health` mengembalikan `{"status":"ok","table":"LostFoundItems"}` | `screenshots/week-12/curl-health.png` |
| Log eksekusi Lambda (`START`, `END`, `REPORT`) lewat `aws logs tail` | `screenshots/week-12/logs-tail.png` |
| Uji end-to-end CRUD versi awal (22 pengecekan, semua lulus) | `screenshots/week-12/crud-test.png` |

Rantai yang terbukti: Browser -> CloudFront -> S3 (frontend), dan Browser -> Lambda Function URL -> Lambda (LabRole) -> DynamoDB, plus CloudWatch Logs.

## 10. Frontend

Aplikasi web satu halaman (React + Vite + TypeScript + Tailwind) di folder `frontend/` yang memanggil API di atas langsung dari browser.

Fitur: daftar laporan dengan pencarian, filter jenis (hilang/ditemukan) dan status, detail laporan, form lapor barang, serta mengubah, menandai sudah diklaim, dan menghapus laporan milik sendiri. Pembuat laporan menerima `ownerToken` sekali saja; token disimpan otomatis di `localStorage` browser dan dipakai untuk aksi ubah atau hapus. Laporan yang dibuat di browser lain dapat dikelola dengan menempelkan token lewat tombol "Saya pembuat laporan ini" (token dicek ke server dulu, token salah ditolak).

Menjalankan secara lokal (perlu Node.js 20 atau lebih baru):

```bash
cd frontend
npm install
npm run dev        # http://localhost:5173, membaca alamat API dari frontend/.env.local
```

- `bash scripts/deploy.sh` menulis `frontend/.env.local` (berisi `VITE_API_URL=<Function URL>`) secara otomatis. File itu diabaikan git. Contoh isinya ada di `frontend/env.example`.
- `npm run dev:mock` menjalankan API tiruan di memori beserta server Vite, untuk mencoba aplikasi tanpa AWS (laporan contoh sudah terisi; token contoh `demo-token-123` untuk laporan "Dompet hitam").
- `npm test` menjalankan uji unit, dan `npm run build` memeriksa tipe lalu membuat versi produksi di `frontend/dist`.

Mode moderator: buka `<alamat-app>/#moderator` dan masukkan `ADMIN_KEY`. Kunci dicek ke server (`GET /moderator`) dan hanya disimpan di tab itu (`sessionStorage`, hilang saat tab ditutup). Selama aktif, tombol ubah, klaim, dan hapus tersedia untuk semua laporan, dan lencana "Moderator" muncul di header. Tidak ada tautan ke mode ini di UI.

## 11. Progress

- [x] Pilih use case dan track
- [x] Design brief dan diagram
- [x] Tabel DynamoDB
- [x] Lambda handler dan Function URL
- [x] CRUD lengkap dan lulus uji end-to-end
- [x] Otorisasi owner token dan mode moderator
- [x] Kedaluwarsa otomatis (DynamoDB TTL)
- [x] Frontend web (React + Vite + TypeScript + Tailwind)
- [x] Hosting frontend (S3 privat + CloudFront) dan CORS dikunci
- [x] Deploy dan cleanup satu skrip (`scripts/deploy.sh`)
- [x] Uji persistensi dan failure/recovery (`scripts/test_resilience.sh`)
- [x] Screenshot bukti deployment, aplikasi, dan pengujian (`screenshots/week-14/`)
- [x] Video demo (tautan di bagian atas)

## 12. Keterbatasan
- Memakai AWS Learner Lab, sehingga resource mengikuti batas sesi lab. Setelah lab di-reset, semua resource (dan data) hilang, tetapi dapat dibangun ulang dengan `bash scripts/deploy.sh`.
- Region: us-east-1.
- DynamoDB tidak tercantum di daftar layanan sandbox. Tabel dibuat lewat IAM user bawaan lab (profile `iam`), yang menjadi alasan skrip memakai dua profile.
- Filter data (`?status=open`) dilakukan di Lambda setelah `Scan`, sehingga cocok untuk skala kecil.
- Belum ada rate limiting atau WAF di depan Function URL yang publik.
- Field `contact` tampil untuk semua pengunjung (aplikasi tanpa akun). Pelapor yang tidak ingin menaruh nomor pribadi dapat mengisinya dengan titik serah, misalnya "Titip di pos satpam Gedung C".
- Alamat situs berupa `*.cloudfront.net` yang dibuat otomatis. Domain kustom tidak tersedia di sandbox (Route 53 tidak dapat mendaftarkan domain, dan ACM tidak termasuk layanan yang diizinkan).
