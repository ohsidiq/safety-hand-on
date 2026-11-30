# Safety On Hand: catatan untuk agen

## Tentang proyek

Proyek portofolio: platform kesiapan kerja (Workforce Readiness) dan kepatuhan keselamatan untuk operasi 24 jam.
Pertanyaan inti: **"Siapkah pekerja ini bekerja hari ini?"** Nama resmi **Safety On Hand** (nama lama "Safety Hand On"
tidak dipakai lagi). Cakupan yang sudah ada di `main`: M0 fondasi, M1 auth/audit/notifikasi/dashboard per role,
M2 struktur organisasi, data pekerja, impor kontraktor, M3 kompetensi, izin kerja, SIMPER, medis, pengingat kedaluwarsa,
M4 mesin kesiapan dan paspor QR. Riwayat lengkap: `git log --merges`.

## Tech stack

- Monorepo pnpm 10 (`pnpm-workspace.yaml`), Node 22+, TypeScript 5, ESM.
- `apps/api` (`@soh/api`): Core API dengan Hono 4 + `@hono/zod-openapi` (Zod 4, OpenAPI 3.1), `@hono/node-server`,
  `jose` (verifikasi JWT), `web-push`.
- `apps/web` (`@soh/web`): PWA Next.js 16 + React 19, `@supabase/supabase-js` (login), `qrcode` (paspor).
- `apps/worker` (`@soh/worker`): pemroses outbox (`SKIP LOCKED`, handler idempoten).
- `packages/db` (`@soh/db`): akses PostgreSQL lewat `pg`, helper `withUser` (RLS per transaksi) dan `withWorker`.
- Database: PostgreSQL 15+ dengan RLS, migrasi SQL di `db/migrations/`. Staging: Supabase (Auth, Postgres, Storage privat).
- Tooling: Biome (lint + format), Vitest (uji), tsx (dev). Kontrak API di `openapi/v1.yaml`. Deploy staging di Vercel.
- CI: `.github/workflows/ci.yml`, skema staging: `.github/workflows/staging-schema.yml`.

## Menjalankan dev server

```bash
pnpm install
cp .env.example .env.local   # hanya jika .env.local belum ada; isi DATABASE_URL
pnpm dev:api                 # Core API: http://localhost:8788/api/v1/health/live
pnpm dev:web                 # Web: http://localhost:3000
pnpm dev:worker              # worker outbox
```

- Port API dev lokal **8788**: `API_PORT=8788` dan `NEXT_PUBLIC_API_BASE_URL=http://localhost:8788` di `.env.local`.
  Bawaan kode dan `.env.example` adalah 8787. Skrip `dev` API harus memuat `.env.local`
  (`tsx watch --env-file-if-exists=../../.env.local ...`); tanpa itu API jalan di 8787.
- Database uji dari nol (MENGHAPUS database `m0test`): `PGHOST=localhost PGUSER=postgres bash scripts/test-db.sh`.

## Aturan kerja agen

- Selalu balas dan jelaskan dalam **Bahasa Indonesia**. Nama produk: Safety On Hand.
- **Jangan mengubah, membuat, atau menghapus file lain tanpa izin pemilik.** Tanyakan dulu, sebutkan file mana dan alasannya.
- **Jelaskan setiap perubahan**: file apa yang diubah, apa yang berubah, dan kenapa.
- Sumber kebenaran: vault `docs/` (Decision Baseline > SRS > PRD). Dokumen menang atas kode kecuali pemilik mengubahnya.
- Arsitektur ADR-001 Opsi B. Aturan wajib: ARCH-001 (klien tidak akses tabel), ARCH-002 (kueri bisnis hanya lewat
  `withUser` dari `@soh/db`, RLS tidak boleh dimatikan), ARCH-005/006 (efek samping lewat outbox, handler idempoten),
  ARCH-008 (skema hanya lewat `db/migrations/NNNN_*.sql` berurutan; jangan ubah migrasi yang sudah ada, buat yang baru).
- Kebijakan RLS: nilai konstan ditulis `(select fungsi(...))`; jangan panggil fungsi izin dengan kolom per baris.
- Data sintetis saja (B-24). Jangan pernah memasukkan data pekerja nyata, NIK, atau detail medis nyata.
- Rahasia tidak pernah masuk repo. Hanya nama variabel di `.env.example`; jangan tampilkan isi `.env.local`.
- Setelah mengubah rute API: `pnpm --filter @soh/api openapi`.
- PR yang menambah migrasi: judul memuat `[MIGRASI NNNN]` (dicek workflow) dan `EXPECTED_SCHEMA` di
  `apps/api/src/schema-version.ts` dinaikkan (dicek uji). Setelah merge, terapkan ke staging segera; workflow
  `staging-schema.yml` menandai merah bila database tertinggal dari kode ter-deploy.
- Sebelum menyatakan selesai: `pnpm lint && pnpm typecheck && pnpm test` dan `bash scripts/test-db.sh` + uji integrasi
  dengan `DATABASE_URL`. Status TESTED hanya bila uji benar-benar dijalankan.

## Alat dan skill proyek

- Rambu izin ada di `.claude/settings.json`: `.env.local` dan perintah Supabase yang mengubah/menghapus diblokir;
  `execute_sql` selalu ditanyakan. Jangan melonggarkan rambu ini tanpa izin pemilik.
- **Supabase:** hanya proyek `soh-staging` (ref `dyhxwejxitlkxpnudkuc`). Proyek lama `safety hand on` tidak boleh
  disentuh. Lewat MCP hanya membaca (SELECT, log, advisor); perubahan skema tetap lewat migrasi (ARCH-008).
- **Vercel:** proyek `soh-web` dan `soh-api`. Kirim perubahan lewat branch/PR agar ada link preview; jangan promosi
  ke produksi tanpa persetujuan pemilik.
- **GitHub:** `ohsidiq/safety-hand-on`. Jangan push langsung ke `main`; satu branch per pekerjaan.
- **Dokumentasi pustaka:** pakai Context7 (`.mcp.json`) untuk Next.js, React, Hono, Zod, Supabase, Expo.
- **Obsidian:** konektor `obsidian` (`.mcp.json`, hanya baca) lewat plugin Local REST API; butuh aplikasi Obsidian
  terbuka. API key hanya di variabel lingkungan Windows `OBSIDIAN_API_KEY`, tidak pernah di file proyek atau chat.
  Mengubah catatan vault tetap lewat file biasa dengan izin pemilik.
- **Cek tampilan:** buka preview dengan Chrome DevTools MCP dan ambil screenshot untuk pemilik.
- **Skill utama:** `safety-on-hand-build` (membangun fitur proyek ini), `superpowers:brainstorming` (merancang),
  `superpowers:writing-plans` (rencana), `superpowers:test-driven-development` (uji dulu), `/code-review` (cek kode).
- Pemilik awam: jelaskan hasil dengan bahasa sederhana dan sertakan link preview atau screenshot, bukan diff.
