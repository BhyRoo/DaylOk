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
- Yang tersisa hanya T34, dan itu butuh Xcode.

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

## Sisa dari code review

### [~] T34. Aksesibilitas dan lokalisasi
- `accessibilityLabel` di tombol ikon; `LocalizedStringKey`; plural via String Catalog.
- **Sisa:** belum ada String Catalog (`.xcstrings`); plural memakai `formatTaskCount()` / inflection Foundation.
