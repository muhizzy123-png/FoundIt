# Design Brief: FoundIt (Kampus Lost & Found, AWS Serverless)

**Nama / NIM:** Muhammad Izzuddin Prakoso / 24/537712/TK/59618
**Track:** C, Serverless (S3 + CloudFront, Lambda Function URL, Lambda, DynamoDB)

## 1. Use Case
Barang yang hilang di lingkungan kampus sering tidak kembali ke pemiliknya karena tidak ada
tempat terpusat untuk melapor atau mencari. Laporan biasanya tersebar di grup chat dan papan
pengumuman, sehingga sulit dicari dan cepat tenggelam.

FoundIt adalah aplikasi web tanpa akun agar mahasiswa dapat:
- melaporkan barang yang hilang atau ditemukan,
- mencari dan menyaring daftar laporan,
- menandai barang sebagai sudah diklaim, mengubah, atau menghapus laporan miliknya,
dengan moderator sebagai jalan keluar bila pelapor kehilangan token, dan kedaluwarsa otomatis untuk laporan lama.

## 2. Arsitektur
Dua alur:

- **Halaman web:** Browser -> CloudFront (HTTPS) -> S3 (bucket privat)
- **API:** Browser -> Lambda Function URL (HTTPS) -> Lambda -> DynamoDB, dengan log ke CloudWatch

| Komponen | Peran |
|---|---|
| S3 + CloudFront | Menyajikan frontend statis (React) lewat HTTPS. Bucket privat, hanya CloudFront yang boleh membaca (OAC). |
| Lambda Function URL | Endpoint HTTPS publik yang langsung memanggil Lambda, CORS dikunci ke situs CloudFront. Routing dilakukan di kode Lambda. |
| AWS Lambda (Python 3.12) | Logika CRUD, validasi input, dan otorisasi. |
| DynamoDB `LostFoundItems` | Menyimpan laporan (on-demand), dengan TTL pada `expiresAt`. |
| IAM `LabRole` | Execution role Lambda untuk DynamoDB dan CloudWatch Logs. |
| CloudWatch Logs | Log eksekusi Lambda untuk debugging. |

Filter data dilakukan di Lambda setelah `Scan`, sehingga cocok untuk skala kecil (ratusan item).

![Architecture](architecture.svg)

Diagram sumber (dapat diedit di draw.io): `docs/architecture.drawio`.

## 3. Data Entity: `Item`

| Atribut | Tipe | Keterangan |
|---|---|---|
| `itemId` | String (partition key) | UUID, dibuat oleh Lambda |
| `title`, `description` | String | Nama dan ciri-ciri barang |
| `type` | String | `lost` atau `found` |
| `location` | String | Lokasi hilang / ditemukan |
| `contact` | String | Kontak pelapor atau titik serah |
| `status` | String | `open` atau `claimed` |
| `createdAt`, `updatedAt` | String | Timestamp ISO 8601 |

Atribut internal yang tidak pernah dikembalikan API: `ownerTokenHash` dan `expiresAt` (TTL).

## 4. Endpoint

| Method | Path | Deskripsi |
|---|---|---|
| POST | `/items` | Buat laporan, respons memuat `ownerToken` (hanya sekali) |
| GET | `/items`, `/items/{id}` | Daftar (filter `status`, `type`) dan detail |
| PUT, DELETE | `/items/{id}` | Ubah atau hapus, perlu `X-Owner-Token` (atau `X-Admin-Key` untuk moderator) |
| GET | `/health`, `/moderator` | Uji koneksi ke DynamoDB, dan periksa kunci moderator |

Format JSON. Kode status: 200, 201, 400 (input tidak valid), 401 (token tidak dikirim), 403 (token salah),
404, 405, 413, 500.

## 5. IAM dan Security
- **Owner token:** diberikan sekali saat melapor, hanya hash SHA-256 yang disimpan (dibandingkan waktu konstan). Mengubah atau menghapus tanpa token yang cocok ditolak (401/403).
- **Moderator:** `ADMIN_KEY` sebagai environment variable Lambda, tidak ada di repository.
- **S3 privat** (Block Public Access, hanya distribusi CloudFront yang boleh membaca), **HTTPS** di seluruh jalur, dan **CORS** dikunci ke situs.
- Input divalidasi di Lambda (field wajib, nilai yang diizinkan, batas panjang, batas body 10 KB, field read-only ditolak).
- Lambda memakai **LabRole** (Learner Lab tidak mengizinkan membuat role). Tabel tidak diekspos langsung. Tidak ada credential di repository.
- API Gateway tidak digunakan karena ditolak di Learner Lab (`apigateway:POST`), sehingga Function URL menjadi entry point publik dan validasi di Lambda menjadi penjaga utama. Belum ada rate limiting.

## 6. Deployment
Satu skrip idempoten, `bash scripts/deploy.sh` (opsi `backend` atau `frontend` untuk deploy sebagian):
tabel DynamoDB dan TTL, Lambda dengan LabRole, Function URL, lalu build frontend, bucket S3 privat, dan CloudFront.
`bash scripts/deploy.sh cleanup` menghapus semuanya setelah bukti dan demo selesai.
Idempoten penting karena resource lab dapat hilang saat sesi di-reset.

**Status implementasi:** seluruh fitur berjalan di AWS. Uji end-to-end `scripts/test_api.sh` (43 pengecekan:
CRUD, validasi, otorisasi, kebocoran data, moderator) dan hasilnya di `docs/evidence-api-test.txt`.
