# Task Kynora

Hanya berisi task yang belum selesai. Yang sudah selesai ada di
[done/TASKS.md](done/TASKS.md); ide fitur baru yang belum dipilih ada di
[FEATURES.md](FEATURES.md).

Dikerjakan satu per satu, sesuai urutan. Setiap task harus ditutup dengan
`swift build` bersih dan `./Scripts/test.sh` lulus, ditambah test baru untuk
perilaku yang berubah. Setelah itu, tandai `[x]` dan pindahkan ke `done/TASKS.md`.

Status: `[ ]` belum · `[~]` sebagian (lihat **Sisa**) · `[x]` selesai

---

## Kondisi sekarang

- Semua tahap (Tahap 1–10: T50–T86) sudah selesai dikerjakan, lihat [done/TASKS.md](done/TASKS.md).
- Berikutnya: Tahap 11, deteksi idle (T87–T90). Belum dikerjakan, menunggu perintah.
- Setelah itu: Tahap 12, catatan versi rilis (T91). Belum dikerjakan, menunggu perintah.
- T34 masih tersisa dan butuh Xcode.

### Belum dicoba langsung
Bagian ini memakai izin, akun, atau layar Mac Anda, jadi test otomatis tidak bisa membuktikannya:
- Tombol di notifikasi macOS (perlu izin notifikasi untuk Kynora).
- Restart atau logout sungguhan untuk auto-start.
- Shortcut Quick Add global di atas app lain.
- Screenshot berkala dengan izin Screen Recording.
- Pengiriman ringkasan lewat app Mail (macOS akan meminta izin Automation).
- Backup ke folder iCloud Drive, Google Drive, atau OneDrive yang asli, sampai selesai ter-upload.

### Yang ditunggu dari Anda
- Mencoba daftar di atas; semuanya bisa dimatikan lagi di Settings.
- **Logo "K" (T86):** icon sekarang adalah gambar ulang oleh Claude dari banner. File logo asli (SVG atau PNG 1024×1024) bisa menggantikannya kapan saja.

### Batasan
- Kynora hanya membaca kalender; terima/tolak undangan dilakukan di Calendar.app.
- Calendar.app punya alert sendiri, jadi meeting bisa diingatkan dua kali. Reminder meeting di Kynora bisa dimatikan.
- Event baru, screenshot, dan backup hanya berjalan selama Kynora terbuka (cukup di menu bar). Reminder yang sudah terjadwal tetap muncul walau app ditutup.
- Kynora hanya tahu backup sudah tersalin ke folder cloud, bukan bahwa upload-nya selesai.
- Kynora ditandatangani lokal (ad-hoc), jadi setelah install ulang macOS bisa meminta izin lagi.

---

## Tahap 11: deteksi idle (F16)

**Tujuan:** saat Mac tidak dipakai, waktunya otomatis tercatat sebagai **Idle** dan terlihat di Gantt, sehingga jelas mana waktu aktif dan mana yang tidak.

**Sudah diputuskan:**
- Batas tanpa aktivitas ada di Settings, awalnya **5 menit**.
- Idle tampil sebagai informasi di task yang sedang berjalan, dan bagian bar task itu berwarna **abu-abu** dengan kategori **Idle**.
- Setiap idle bisa diberi catatan, misalnya ambil air minum, ke toilet, atau diskusi.

### [ ] T87. Mendeteksi dan mencatat idle
- **Dianggap idle:** tidak ada input keyboard/mouse selama batas di Settings, screen saver menyala, layar terkunci, atau Mac tidur.
- **Waktu mulai** dihitung dari aktivitas terakhir, bukan dari saat batasnya tercapai. Contoh: berhenti 10.00 dengan batas 5 menit tercatat mulai 10.00, bukan 10.05.
- **Kapan dicatat:** di jam kerja, atau selama ada task berjalan. Idle yang melewati tengah malam dibagi per hari.
- **Penyimpanan:** tabel baru `idle_periods` (mulai, selesai, catatan) lewat migrasi v13. Idle tidak terikat ke satu task; bagian yang masuk ke sebuah task dihitung dari irisannya dengan sesi kerja, jadi tetap benar kalau ada dua task berjalan.
- **Wajib ikut:** arsip JSON, backup cloud, dan hapus data / factory reset.
- **Privasi:** tidak perlu izin tambahan. Kynora hanya membaca *berapa lama* tidak ada input, bukan apa yang diketik.
- **Batasan:** hanya berjalan selama Kynora terbuka (cukup di menu bar).

### [ ] T88. Setting idle
- Settings → Workday → **Idle**: aktif/nonaktif, dan batas 3, 5, 10, 15 menit atau angka bebas (5).
- Daftar catatan cepat yang bisa diubah: Ambil air minum, Toilet, Diskusi, Makan, Ibadah, Telepon.

### [ ] T89. Idle di Gantt dan detail task
- Bar Actual task: bagian idle berwarna abu-abu, dengan jam, durasi, dan catatannya saat disorot. Legenda mendapat "Idle".
- Berlaku di Today's Gantt dan di Gantt pada sheet Today Planning.
- Klik bagian abu-abu untuk mengisi catatan: pilih catatan cepat atau tulis sendiri. Bisa diubah lagi kapan saja.
- **Bukan idle:** menghapus tanda idle, misalnya saat membaca dokumen atau berdiskusi di meja.
- Detail task: waktu **aktif** dan **idle** terpisah, serta daftar idle dengan catatannya.

### [ ] T90. Ringkasan idle
- Today: total idle hari ini dan daftar idle yang belum diberi catatan.
- Reports: total idle per periode dan rinciannya per catatan; kolom idle di export Excel.

### Perlu keputusan sebelum dikerjakan
1. **Waktu task:** idle tetap dihitung ke total waktu task, atau dikurangi? Usulan: total tidak diubah, tetapi aktif dan idle selalu ditampilkan terpisah.
2. **Tidak ada task berjalan:** idle tetap ditampilkan? Usulan: ya, di baris "Idle" tersendiri di Gantt.
3. **Meeting di kalender:** waktunya dikecualikan dari idle? Usulan: ya, karena saat meeting sering tidak ada input.
4. **Saat kembali aktif:** perlu notifikasi "Anda idle 35 menit, tambahkan catatan?" Usulan: ya, bisa dimatikan di Settings.
5. **Screenshot berkala:** ikut berhenti selama idle? Usulan: ya.

---

## Tahap 12: catatan versi rilis

### [ ] T91. Melacak versi rilis
- **Manfaat:** jelas apa yang berubah di setiap versi, dan versi mana yang sedang terpasang.
- **Keadaan sekarang:** versi 0.3.2 (build 13), belum pernah dirilis. Nomornya hanya ada di `Scripts/package.sh`, dan belum ada git tag.
- **`CHANGELOG.md`** di root project, dalam **bahasa Inggris** (sudah diputuskan): satu bagian per versi berisi tanggal dan perubahan (Added, Changed, Fixed), ditambah bagian "Unreleased" di atas. Isi awalnya dari `docs/done/` dan riwayat git.
- **Satu sumber nomor versi:** file `VERSION` yang dibaca `package.sh`. Nomor build selalu naik dan tidak pernah di-reset.
- **Aturan nomor** selama belum rilis: `0.x.0` untuk fitur baru, `0.x.y` untuk perbaikan. `1.0.0` dipakai untuk rilis pertama.
- **Script rilis:** memastikan test lulus dan versi itu ada di changelog, membuat paket, lalu menyiapkan git tag `v0.x.y`. Commit, tag, dan push hanya dijalankan atas perintah Anda.
- **Di app:** nomor versi di Settings → General, dengan tombol **What's New** yang menampilkan catatan versi itu.

**Perlu keputusan:**
1. Paket rilis juga diunggah ke GitHub Releases? Usulan: nanti saat 1.0.0; sekarang cukup changelog dan tag.
2. Syarat untuk disebut 1.0.0? Usulan: Tahap 11 selesai, dan daftar "Belum dicoba langsung" sudah dicoba semua.

---

## Sisa dari code review

### [~] T34. Aksesibilitas dan lokalisasi
- `accessibilityLabel` di tombol ikon; `LocalizedStringKey`; plural via String Catalog.
- **Sisa:** belum ada String Catalog (`.xcstrings`); plural memakai `formatTaskCount()` / inflection Foundation.
