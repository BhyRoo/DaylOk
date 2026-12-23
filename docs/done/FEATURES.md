# Fitur yang sudah selesai

Fitur dari [FEATURES.md](../FEATURES.md) dipindahkan ke sini setelah selesai, dengan nomor yang sama.

### [x] F3. Backup otomatis lokal
- **Manfaat:** semua data hanya ada di Mac ini, dan backup masih manual.
- **Prinsip:** pengguna yang memutuskan. Backup otomatis mati sampai diaktifkan; Kynora menawarkannya sekali dengan **Aktifkan**, **Atur dulu**, atau **Nanti**.
- **Settings → Backup** (nilai awal setelah diaktifkan dalam kurung):
  - **Jadwal:** harian, mingguan, atau manual saja (harian), dan jamnya (akhir jam kerja). Jika Mac mati saat itu, backup dibuat saat Kynora berikutnya terbuka.
  - **Lokasi:** folder di Mac ini, bisa diganti.
  - **Data yang di-backup:** semua data Kynora (selalu); file lampiran (ya).
  - **Lama simpan:** 7 hari, 14 hari, 1 bulan, 3 bulan, 1 tahun, selamanya, atau angka bebas (1 bulan).
  - **Batas ruang:** opsional (tanpa batas).
  - **Status:** backup terakhir, jumlah salinan, ruang terpakai, dan peringatan jika gagal.
  - **Tombol:** **Backup sekarang**, **Pulihkan**, **Buka folder**.
- **Aturan hapus otomatis:** salinan lama baru dihapus setelah backup baru berhasil dan lolos pemeriksaan. Minimal 1 salinan terbaru selalu disimpan, dan hanya file buatan backup otomatis yang dihapus.
- **Kondisi sekarang (dari kode):** backup dan restore manual sudah ada, tetapi hanya berisi database. File lampirannya belum ikut, hanya catatannya.
- **Lanjutan:** backup ke cloud, lihat F15 di bawah.
- **Hasil:** satu backup adalah folder `.kynorabackup` berisi database, lampiran, dan manifest. Restore menambahkan file lampiran tanpa menghapus yang sudah ada.

## Selesai sebagai task

Rinciannya ada di [TASKS.md](TASKS.md) pada nomor task yang sama.

| Ide | Fitur | Task |
|---|---|---|
| [x] F1 | Checklist di dalam task | T73 |
| [x] F2 | Quick Add global | T74 |
| [x] F4 | Drag & drop di Upcoming | T79 |
| [x] F5 | Indikator beban per hari | T80 |
| [x] F6 | Saran estimasi dari waktu actual | T81 |
| [x] F7 | Weekly planning & review | T82 |
| [x] F8 | Habits dan streak | T76 |
| [x] F9 | Focus mode | T77 |
| [x] F10 | Insight pribadi | T78 |
| [x] F11 | Project / goal | T85 |
| [x] F12 | Pencarian global (⌘K) | T75 |
| [x] F13 | Tampilan sesuai banner dan logo "K" | T86 |
| [x] F14 | Screenshot berkala untuk laporan ke atasan | T83 |
| [x] F15 | Advanced backup: iCloud Drive, Google Drive, atau OneDrive | T84 |
