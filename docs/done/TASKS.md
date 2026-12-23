# Task yang sudah selesai

Dipindahkan dari [TASKS.md](../TASKS.md). Isi dan nomornya tidak diubah, jadi
rujukan seperti "T48" tetap berlaku. T34 masih sebagian, jadi tetap di TASKS.md.

---

## Fase 0 — Struktur

### [x] T0. Hapus prefix `Daylog` dari nama module
- `DaylogDomain` → `Domain`, `DaylogPersistence` → `Persistence`,
  `DaylogServices` → `Services`, `DaylogUI` → `UI`.
- Folder di `Sources/`, `Package.swift`, semua `import`, README, ARCHITECTURE.
- **Selesai jika:** tidak ada lagi `Daylog*` di nama module atau import; build dan test lulus.

---

## Fase 1 — Bug yang merusak data

### [x] T1. `EpochDay` bergeser saat zona waktu berubah
- **Lokasi:** `Sources/Domain/Support/TimeSource.swift` (`epochDay(for:)`, `date(from:)`)
- **Masalah:** titik acuan diambil dari `startOfDay(epoch 0)` di zona lokal. Di
  zona UTC− hasilnya 31 Des 1969, sehingga tanggal yang sama mendapat nomor hari
  berbeda di zona berbeda.
- **Perbaikan:** hitung dari komponen tahun/bulan/tanggal kalender Gregorian
  terhadap 1970-01-01 tetap. Ini sekaligus aman untuk kalender non-Gregorian.
- **Selesai jika:** test memastikan tanggal kalender yang sama menghasilkan
  `EpochDay` yang sama di Jakarta, Los Angeles, UTC, dan kalender Buddhist,
  serta `date(from:)` adalah kebalikan `epochDay(for:)`.
- **Catatan data lama:** pengguna di zona UTC+ (mis. Jakarta) tidak terdampak.
  Data yang pernah ditulis di zona UTC− akan bergeser satu hari; perlu migrasi
  sekali jalan kalau ada pengguna seperti itu.

### [x] T2. Jam terjadwal salah di hari pergantian DST
- **Lokasi:** `Sources/Domain/Support/TimeSource.swift` (`date(day:minutesFromMidnight:)`)
- **Masalah:** menambah menit absolut ke tengah malam. Di Berlin 2026-03-29,
  540 menit menjadi 10:00, bukan 09:00.
- **Perbaikan:** `date(bySettingHour:minute:second:of:matchingPolicy: .nextTime)`.
- **Selesai jika:** test DST Berlin (maju dan mundur) menghasilkan jam dinding yang benar.

### [x] T3. Migrasi tidak atomik
- **Lokasi:** `Sources/Persistence/SQLite/Migrations.swift:40-41`
- **Masalah:** `COMMIT` dulu, baru `user_version` di-set. Crash di antaranya
  membuat database tidak bisa dibuka; script gagal meninggalkan `BEGIN` terbuka.
- **Perbaikan:** `BEGIN IMMEDIATE; <sql>; PRAGMA user_version = N; COMMIT;` dan
  `ROLLBACK` di `catch`.
- **Selesai jika:** test migrasi yang gagal di tengah tidak mengubah `user_version`
  dan koneksi tetap bisa dipakai.

### [x] T4. Backup dan restore tidak aman
- **Lokasi:** `Sources/Persistence/BackupService.swift:19-47`, `SettingsView.swift:307`
- **Masalah:** restore menghapus DB aktif sebelum menyalin, file tidak divalidasi,
  store menunjuk ke koneksi tertutup. Backup bisa sobek karena checkpoint dan
  copy terpisah.
- **Perbaikan:** backup lewat `VACUUM INTO` ke file sementara lalu
  `replaceItemAt`. Restore: salin ke temp, buka, `integrity_check`, cek
  `user_version <= latest`, baru swap; minta app relaunch. UI hanya menampilkan
  sukses kalau restore benar-benar berhasil.
- **Selesai jika:** test restore file non-SQLite gagal tanpa menyentuh DB aktif;
  test backup → restore mengembalikan data.

### [x] T5. JSON archive tidak lengkap dan import tidak atomik
- **Lokasi:** `Sources/Persistence/BackupService.swift:63-133`
- **Perbaikan:** ekspor reminders, attachments, settings, decisions; satu batch
  transaksi untuk import; cek `archive.version`; kategori yang tidak dikenal di-null-kan.
- **Selesai jika:** round-trip export → import menghasilkan data identik.

### [x] T6. Encoding recurrence gagal disimpan sebagai NULL
- **Lokasi:** `Sources/Persistence/Stores/TaskStore.swift:110`, `TemplateStore.swift:94`
- **Perbaikan:** `upsert` jadi `throws`; template rusak di-log, bukan di-drop diam-diam.

### [x] T7. Panel detail membocorkan draft antar task
- **Lokasi:** `Sources/UI/Features/TaskDetail/TaskDetailView.swift:55`
- **Perbaikan:** `TaskDetailView(taskID: id).id(id)`; commit judul pakai
  `@FocusState` dengan `taskID` yang ditangkap.

---

## Fase 2 — Perilaku yang salah

### [x] T8. Hapus task tidak membatalkan notifikasi
- **Lokasi:** `Sources/Services/Tasks/TaskService.swift:138`, `Planning/RecurringService.swift:148`
- **Perbaikan:** `reminders.cancel(taskID:)` sebelum `tasks.delete`.
- **Selesai jika:** test `RecordingNotificationService.pending` kosong setelah delete.

### [x] T9. Notifikasi overdue terkirim berulang
- **Lokasi:** `Sources/Services/Notifications/ReminderScheduler.swift:98-116`
- **Perbaikan:** simpan (task, hari) yang sudah dinotifikasi sebagai `Reminder`
  dengan `deliveredAt`.

### [x] T10. Batas 2 task berjalan bisa dilanggar
- **Lokasi:** `Sources/Services/Tasks/TaskService.swift:191-214`
- **Perbaikan:** cek batas di dalam transaksi writer; validasi `stopping` ada di
  daftar yang berjalan; pause + start dalam satu commit; early-return hanya kalau
  sesi benar-benar ada.
- **Selesai jika:** test start bersamaan, `stopping:` tidak valid, dan task
  `.inProgress` tanpa sesi.

### [x] T11. `confirmPlan` dua write terpisah
- **Lokasi:** `Sources/Services/Planning/PlanningService.swift:173,183`
- **Perbaikan:** satu `commit` berisi plan, task, dan event; lalu reschedule reminder.

### [x] T12. Bentrok jadwal tiga arah tidak terdeteksi
- **Lokasi:** `Sources/Domain/Engines/WorkloadPlanner.swift:258-283`
- **Perbaikan:** pakai `ScheduleLanePacker` atau lacak `maxEndSoFar`.

### [x] T13. Lifecycle meninggalkan state yang tidak terlihat
- **Lokasi:** `Sources/Domain/Engines/TaskLifecycle.swift:61,109-139`
- **Perbaikan:** kosongkan `plannedDay` saat ke `.inbox`; `.planned` wajib punya
  hari; `reschedule` lewat `transition` dan hanya untuk task terbuka; reopen
  mereset `completionPercent`.

### [x] T14. Bucket "Unplanned high priority" menarik task masa depan
- **Lokasi:** `Sources/Domain/Engines/TodayPlanBuilder.swift:89-93`

### [x] T15. `deadlineRisks` tidak mengakumulasi estimasi
- **Lokasi:** `Sources/Domain/Engines/WorkloadPlanner.swift:285-302`

### [x] T16. Kategori otomatis cocok di tengah kata
- **Lokasi:** `Sources/Domain/Engines/TaskSuggestionEngine.swift:176`
- **Perbaikan:** tokenisasi ke `Set<String>` kata.

### [x] T17. UI: slider progress, load yang balapan, menu bar basi
- Slider simpan sekali di akhir drag (`TaskDetailView.swift:290`).
- Satu `.task(id:)` dengan debounce + `checkCancellation` (Inbox, Upcoming, Reports).
- Menu bar `.task(id: app.dataVersion)`; error saat window tertutup tetap terlihat.
- Rollback state optimistik kalau `perform` gagal.
- `hasRunningSession` hanya di-assign kalau berubah.

### [x] T18. Race di `RecordingNotificationService`
- **Lokasi:** `Sources/Services/Notifications/NotificationService.swift:145`

---

## Fase 3 — Design pattern dan polimorfisme

### [x] T19. `PersistenceWriting.commit(ChangeSet)`
- Ganti 8 parameter array dengan `struct ChangeSet`; hapus extension yang bisa
  rekursi tak hingga. Semua write service lewat jalur ini (Unit of Work).

### [x] T20. Semua perubahan status lewat `TaskLifecycle`
- `removeFromPlan`, `reschedule`, dan `TaskService.update(_:)` (ganti dengan patch struct).

### [x] T21. Tutup `AppEnvironment.stack` dari UI
- Jadikan `internal`; tambah method query di service (`task(id:)`, `inbox()`, `upcoming()`).

### [x] T22. Dependensi konkret menjadi protokol
- `AttachmentService` → `AttachmentStoring`, `ReminderScheduler` → `OverdueNotifying`.
  Seragamkan `any PersistenceWriting`.

### [x] T23. `ConcurrencyPolicy` sebagai Strategy yang di-inject
- Value type atau `AppSettings.maxRunningTasks`; `RunningLimitReached` masuk ke
  `DomainError`; aturan `canStart` murni di Domain dan dites.
- **Keputusan:** batas sekarang `AppSettings.maxRunningTasks` (Settings → Workday, 1–5). `RunningLimitReached` sengaja tetap error bertipe sendiri karena membawa daftar task yang berjalan untuk dialog "stop salah satu".

### [x] T24. `enum TaskCommand` di UI
- Satukan logika start/pause/complete/reopen yang tersalin di 4 view.

### [x] T25. `TableMapping` generik di Persistence
- Hilangkan duplikasi `init`/`upsert`/`map` di 10 store; helper `Row.decode`.

### [x] T26. Pecah `AppModel`
- `Router`, `ErrorPresenter`, `RunningClock`, helper aktivasi window.

### [x] T27. Komponen UI generik
- `TaskList<Trailing>`; `Card<Accessory: View>` tanpa `AnyView`.

### [x] T28. Nilai per-prioritas di `Priority`
- Pengali reminder, `schedulingWeight`; warna pindah ke `Theme` di UI.

### [x] T29. Parser sebagai daftar `TokenRecognizer`
- Perbaiki juga: nama hari selalu ditelan, `13pm` diterima.

---

## Fase 4 — Performa dan kebersihan

### [x] T30. Query N+1
- Method batch `tasks(ids:)`, `sessions(taskIDs:)`; dipakai di `runningTasks`,
  export, Workload, archive.

### [x] T31. SQLite hardening
- Cek hasil PRAGMA; cache prepared statement; escape LIKE; `scalarInt` per index;
  index parsial `ended_at IS NULL`.

### [x] T32. XLSX edge cases
- `ExcelDate` pakai Gregorian; NaN/inf jadi sel kosong; escape `"` di formula;
  potong teks > 32.767 karakter.

### [x] T33. Formatter dan locale
- Cache formatter / `Date.FormatStyle`; locale tetap untuk export.

### [x] T35. Teks yang masih menyebut "Daylog"
- String yang dilihat user (welcome, nama file backup/archive, judul export,
  pesan error) masih "Daylog", padahal produk bernama Kynora.

### [x] T36. Restore/import langsung aktif tanpa relaunch
- `AppEnvironment.restoreBackup` / `importArchive` memuat ulang settings, reminder, dan occurrence berulang.

### [x] T37. Settings lama tidak lagi ter-reset
- `AppSettings` didekode per key dengan default; sebelumnya satu key yang hilang membuat semua settings kembali ke default.

### [x] T38. Data dan identitas brand Kynora
- Rename DaylOk → Kynora, bundle id `com.kynora.app`, pemindahan folder data lama (`LegacyDataMigration`).

### [x] T39. Fitur Trash untuk hapus task
- Hapus = pindah ke Trash (banner *Undo*), bisa restore, hapus permanen, atau kosongkan Trash; otomatis terhapus setelah 30 hari. Schema v4 (`tasks.deleted_at`).

### [x] T40. Upcoming sebagai kalender + sinkron Calendar
- Tampilan bulan: task (chip dengan checkbox) dibedakan dari event kalender (garis warna kalender), ikon undangan dan bentrok per hari.
- Sinkron baca-saja lewat EventKit, pilih kalender yang tampil, event bisa di-*Add as task*; bentrok task–meeting terlihat di detail hari. Schema v5 (`tasks.calendar_event_id`).

### [x] T41. Gabung Workload + Today Planning menjadi Today
- Today menampilkan ajakan "Plan your day" sampai rencana hari itu dikonfirmasi; setelah itu menjadi workload (Gantt task + meeting, task berjalan, rencana).
- Today Planning menjadi modal: bucket (carry over & yang masih berjalan dari hari sebelumnya, due today, high priority, recurring, Inbox, deadline) di kiri; Gantt hari ini + pilih jam dari slot kosong di kanan. Modal muncul otomatis saat task dipindah ke hari ini.

### [x] T42. Gantt satu baris per task: plan vs actual, progres, velocity
- Setiap task (dan meeting) punya baris sendiri: bar plan (garis luar) dan bar actual (padat) yang hanya terbentuk dari Start/Pause/Complete — jeda terlihat sebagai celah, tidak bisa digeser.
- Tiap baris menampilkan actual/plan dan %; task selesai menampilkan lebih cepat/lebih lama dari rencana.
- Story points per task (task detail & modal planning), velocity poin per hari kerja, dan peringatan bila rencana hari ini jauh di atas velocity. Schema v6 (`tasks.points`).

### [x] T43. Modal Today Planning: tab Today's plan dan Today's Gantt
- Sisi kanan modal dipisah menjadi dua tab. Klik baris di Gantt membuka tab plan dan menyorot task itu untuk diatur jamnya.

### [x] T44. Inbox menjadi Backlog; tanggal di Quick Add
- Semua tampilan dan kode memakai "Backlog" (nilai tersimpan status tetap `"inbox"` agar data lama terbaca).
- Quick Add punya baris **Date** yang selalu terlihat: Backlog / Today / Tomorrow / tanggal lain, plus deadline di *Add details*.

### [x] T45. Upcoming jadi satu section kalender + panel kanan
- Detail hari tidak lagi di bawah kalender: klik tanggal membuka panel di sisi kanan berisi bentrok, jadwal, task tanpa jam, dan deadline hari itu. Klik tanggal yang sama lagi (atau ✕ / Esc) menutupnya.
- Klik task di panel membuka task detail di panel yang sama, dengan tombol kembali ke daftar hari itu — kalender tidak pernah tertutup.
- Tombol **+** di panel membuka Quick Add dengan tanggal hari itu. *Add details* di Quick Add terbuka secara default.
- Task Backlog yang punya deadline tampil di tanggal deadline-nya (🚩, garis putus-putus) dengan tombol *Plan*; deadline sebelum bulan ini tetap dalam kartu kecil.
- Task selesai diringkas menjadi "✓ N done" di sel; sel otomatis ringkas (tanpa jam) saat kolom sempit.

### [x] T46. Today: tab Today's plan dan Today's Gantt
- Setelah hari di-plan, halaman Today memakai dua tab seperti modal planning: **Today's plan** (Progress + daftar task plan) dan **Today's Gantt** (plan vs actual + meeting). Task berjalan dan *Watch out* tetap di atas tab.

### [x] T47. Gantt penuh + jam kerja per hari (telat / lembur)
- Gantt di tab Today dan di modal planning mengisi seluruh tinggi area (garis jam dan garis *now* sampai bawah; baris di-scroll di dalam bila banyak).
- Sumbu jam melebar otomatis mengikuti plan, actual, meeting dan *now*; di luar jam kerja diredupkan, lembur diberi pita kuning.
- Tombol jam kerja di Today dan modal planning: geser jam mulai (hari ikut bergeser, mis. 10–19), ubah jam selesai, lembur 0–2 jam, atau kembali ke jam biasa. Hanya berlaku untuk hari itu; kapasitas, sisa waktu hari ini, dan saran slot ikut menyesuaikan. Schema v7 (`daily_plans.workday_start`, `workday_end`, `overtime_minutes`).

### [x] T48. Task wajib di-Start sebelum Complete
- State machine: `backlog`/`planned` tidak bisa langsung ke `completed` — hanya dari `inProgress`/`paused` (`TaskStatus.hasStarted`), dengan pesan "Start … before completing it".
- Satu aturan tombol untuk semua tampilan (`TaskCommand.actions(for:)`): belum mulai → **Start**; berjalan → **Pause + Complete**; dijeda → **Resume + Complete**; selesai/batal → **Reopen** saja. Start dan Complete tidak pernah muncul bersamaan.
- Checkbox di daftar (`CompletionToggle`): lingkaran putus-putus tidak aktif sebelum di-start; bisa diklik untuk complete setelah di-start; reopen setelah selesai. Panel hari Upcoming mendapat tombol Start/Pause.
- Toolbar Today otomatis menjadi ikon saja saat ruang sempit (panel detail terbuka).

### [x] T49. Trash dipindah menjadi tab di Backlog
- Item Trash dihapus dari sidebar; halaman Backlog punya tab **Backlog (n) | Trash (n)**. ⌘7 tetap membuka tab Trash, dan sidebar menyorot Backlog saat tab Trash aktif.

---

## Reminder, lonceng, dan auto-start (Tahap 1–3)

### [x] T50. Notifikasi macOS lengkap
- Banner juga muncul saat app di depan, ada tombol aksi, dan klik membuka task, planning, atau lonceng. Jadwal dihitung ulang saat Mac bangun, ganti hari, atau jam kerja diubah.

### [x] T51. Settings → Reminders
- Tiap jenis punya saklar dan menit sendiri, dengan pilihan cepat (0, 5, 10, 15, 30, 60) atau angka bebas:
  - Daily planning: 0 menit sebelum jam kerja, ulang tiap 30 menit, maksimal 2 kali
  - Mulai task: 0 menit sebelum (High 5, Critical 10)
  - Task terlewat: 10 menit setelah jam mulai, ulang setelah 30 menit
  - Melebihi estimasi: 0 menit setelah durasi plan habis
  - Meeting: 5 menit sebelum, plus saklar "saat mulai"
  - Deadline: 30 menit sebelum (sudah ada)
  - Snooze: 10 menit

### [x] T52. Kirim contoh notifikasi
- Tombol di Settings untuk mencoba notifikasi, plus status izin macOS.

### [x] T53. Lonceng di bar atas
- Di kanan tulisan **Kynora**, terlihat di semua halaman. Ada angka jumlah item yang belum dilihat; tanpa angka jika kosong.

### [x] T54. Isi lonceng
- Klik membuka popover dengan tiga bagian, dan bagian yang kosong tidak ditampilkan:
  - **Reminder task:** harus dimulai, terlewat, melebihi estimasi, atau mendekati deadline. Tombol: **Start**, **Snooze**, **Pindah ke besok**, atau **Complete** sesuai status.
  - **Perlu di-plan hari ini:** hanya item bertanggal hari ini, yaitu task hari ini yang belum punya jam, task Backlog dengan deadline hari ini, dan pengingat jika plan hari ini belum dikonfirmasi. Tombol: **Plan**, membuka modal planning pada task itu.
  - **Event masuk:** hanya event yang benar-benar baru. Tombol: **Add as task**, **Abaikan**.

### [x] T55. Aturan angka
- Membuka lonceng menandai item sudah dilihat dan angkanya hilang. Item tetap ada di daftar sampai ditangani, lalu hilang sendiri (misalnya setelah di-Start atau di-plan). Ada **Tandai semua sudah dilihat**.

### [x] T56. Daily planning
- Di awal jam kerja, berhenti begitu plan dikonfirmasi. Isi: jumlah carry over, deadline, dan meeting hari ini. Tombol: **Plan sekarang**, **Snooze**.

### [x] T57. Task harus dimulai
- Muncul pada jam mulai task, sesuai menit di Settings. Tombol: **Start**, **Snooze**.

### [x] T58. Task terlewat
- Jam mulai lewat tetapi belum di-Start. Tombol: **Start**, **Snooze**, **Pindah ke besok**.

### [x] T59. Melebihi estimasi
- Task berjalan melewati durasi plan. Tombol: **Complete**, **Pause**, **Lanjut**.

### [x] T68. Tawarkan auto-start
- Sekali saja saat Kynora dibuka: "Buka Kynora otomatis saat Mac menyala?" dengan **Aktifkan** / **Nanti**. Tidak diaktifkan diam-diam; tetap bisa diubah di Settings.

### [x] T69. Mulai diam-diam di menu bar
- Saat login, reminder, sync kalender, dan timer langsung aktif tanpa membuka jendela. Pilihan di Settings: **Hanya menu bar** (nilai awal) atau **Buka jendela**. Jika ikon menu bar dimatikan, jendela tetap dibuka supaya Kynora tidak tersembunyi. Membuka Kynora sendiri selalu menampilkan jendela.

### [x] T70. Susulan setelah login
- Reminder yang terlewat saat Mac mati digabung menjadi satu notifikasi dan masuk ke lonceng. Jika jam kerja sudah mulai dan plan belum dikonfirmasi, reminder planning langsung muncul.

**Catatan pelaksanaan**
- Reminder meeting di T51 dikerjakan bersama T64, dan bagian Event masuk di T54 bersama T61.
- Reminder pagi 08:30 diganti reminder planning di awal jam kerja hari itu.
- Tawaran auto-start (T68) digabung dengan tawaran backup (F3) dalam satu jendela, sekali saja.
- Klik asli pada tombol notifikasi dan restart Mac perlu dicoba langsung oleh pengguna.

### [x] T71. Bersihkan data contoh dan reset data
- Settings → Data → **Clean up**: hapus hanya task contoh yang dulu tercampur di database utama, atau **Reset** (task dan riwayat saja, atau factory reset).
- Backup lengkap selalu dibuat dulu; jika backup gagal, tidak ada yang dihapus.

### [x] T72. Backlog sinkron dengan Upcoming
- Tab di halaman Backlog: **Backlog**, **Scheduled**, **Done**, **All**, **Trash**, masing-masing dengan jumlahnya. Semua task di Upcoming, termasuk yang selesai, juga ada di sini pada tanggal yang sama.
- Task selesai tidak dihapus dan tetap tampil di Upcoming.

---

## Calendar dan reminder lanjutan (Tahap 4–5)

### [x] T60. Sync otomatis di seluruh app
- Perubahan kalender dipantau selama Kynora berjalan, termasuk di menu bar. Upcoming, Today, dan Gantt ikut diperbarui.

### [x] T61. Daftar "Event masuk"
- Di lonceng. Hanya event yang baru muncul sejak sync terakhir; hanya untuk 14 hari ke depan. Event lama, yang sudah lewat, sudah di-add, atau diabaikan tidak ditampilkan di daftar. **Abaikan** hanya menghapus dari daftar; event tetap ada di Upcoming. Tiap baris: judul, waktu, kalender, dan tanda bentrok.

### [x] T62. Kalender baru = satu baris
- Contoh: "Kalender baru: Tim Ops · 24 event" dengan **Lihat** / **Sembunyikan kalender**. Event-nya langsung tampil di Upcoming, tetapi di lonceng cukup satu baris, bukan 24.

### [x] T63. Satu notifikasi ringkas
- Event yang masuk berdekatan digabung: "3 event baru, 1 bentrok hari ini". Klik membuka lonceng. Jeda penggabungan bisa diatur (awal: 5 menit).

### [x] T64. Reminder meeting
- Tombol: **Join** (jika ada link), **Snooze**. Meeting yang digeser atau batal ikut mengubah reminder-nya dan tercatat di daftar.

### [x] T65. Lupa Pause/Complete
- Ingatkan jika timer masih jalan saat jam kerja (termasuk lembur) habis.

### [x] T66. Review sore
- Mengikuti jam kerja hari itu, menit bisa diatur.

### [x] T67. Jeda semua reminder
- 1 jam dari menu bar, dan jam tenang di luar jam kerja.

**Keputusan**
1. Semua event, termasuk dari kalender baru, tetap langsung muncul di Upcoming.
2. Daftar event masuk di lonceng hanya untuk 14 hari ke depan.

---

## Fitur (Tahap 6–10)

### [x] T73. Checklist di dalam task (F1)
- **Manfaat:** task besar dipecah jadi langkah kecil, dan progress jadi lebih jujur.
- **Isi:** tambah, centang, urutkan, dan hapus langkah di task detail. Progress % dihitung dari langkah yang selesai; task tanpa checklist tetap memakai slider.
- **Catatan:** perlu tabel baru di database.
- **Hasil:** tabel `checklist_items` (schema v9). Daftar yang ditempel menjadi banyak langkah sekaligus.

### [x] T74. Quick Add global (F2)
- **Manfaat:** mencatat task dari app mana pun tanpa berpindah ke Kynora. Sekarang ⌘N hanya berfungsi saat Kynora aktif.
- **Isi:** satu shortcut yang bisa diatur di Settings, membuka jendela Quick Add kecil di atas app lain.
- **Catatan:** Kynora harus berjalan (cukup di menu bar).
- **Hasil:** nilai awal ⌃⌥N, bisa diubah atau dimatikan di Settings → General.

### [x] T75. Pencarian global (⌘K) (F12)
- **Isi:** cari task dan catatan dari halaman mana pun, lalu langsung buka hasilnya.

### [x] T76. Habits dan streak (F8)
- **Manfaat:** paling cocok dengan tagline, dan sudah tertulis di banner README tetapi belum ada di app.
- **Isi:** kebiasaan harian atau mingguan, centang per hari, streak, dan ringkasan bulanan. Terpisah dari task supaya tidak memengaruhi kapasitas dan velocity.
- **Hasil:** halaman Habits (⌘8), schema v10.

### [x] T77. Focus mode (F9)
- **Isi:** timer 25/50 menit untuk satu task dengan pengingat istirahat, tercatat sebagai sesi kerja.
- **Hasil:** lama fokus dan istirahat diatur di Settings → Workday.

### [x] T78. Insight pribadi (F10)
- **Isi:** jam paling produktif, kategori yang selalu melebihi estimasi, dan alasan penundaan tersering.

### [x] T79. Drag & drop di Upcoming (F4)
- **Isi:** seret task ke tanggal lain untuk memindahkannya. Event kalender tidak bisa digeser karena Kynora hanya membaca kalender.

### [x] T80. Indikator beban per hari (F5)
- **Isi:** tanda longgar, penuh, atau overload di tiap tanggal, dari estimasi task dan meeting dibanding jam kerja hari itu.

### [x] T81. Saran estimasi dari waktu actual (F6)
- **Sudah ada:** Quick Add mengisi estimasi otomatis dari **estimasi** task serupa sebelumnya.
- **Isi:** pakai waktu **actual** task serupa yang sudah selesai, dan beri tahu jika estimasi yang ditulis jauh berbeda: "Task seperti ini biasanya 1 jam 20 menit".

### [x] T82. Weekly planning & review (F7)
- **Isi:** ringkasan minggu lalu, velocity, task yang sering tertunda, lalu susun minggu depan.
- **Hasil:** ⇧⌘W atau tombol di halaman Reports.

### [x] T83. Screenshot berkala untuk laporan ke atasan (F14)
- **Manfaat:** bukti kerja otomatis per task, sehingga atasan bisa melihat progres tanpa laporan manual.
- **Interval:** tiap 10 atau 20 menit, dipilih di Settings. Awalnya mati.
- **Settings → Screenshots** (tab baru; nilai awal dalam kurung):
  - **Umum:** aktif/nonaktif (mati), status izin Screen Recording dengan tombol buka System Settings, dan tombol **Ambil contoh** untuk melihat hasil serta ukuran filenya.
  - **Waktu:** interval 10, 20, 30 menit atau angka bebas minimal 5 (10); hanya saat jam kerja (ya); ikut merekam saat lembur (tidak).
  - **Yang direkam:** layar utama, semua layar, atau jendela aktif saja (layar utama); daftar app yang dikecualikan.
  - **Kualitas:** Hemat, Standar, atau Tajam (Standar).
  - **Penyimpanan:** batas ruang (500 MB), lama simpan (30 hari), ruang terpakai, buka folder, dan hapus semua.
  - **Pemberitahuan:** notifikasi tiap screenshot (ya), dengan atau tanpa suara (tanpa). Tanda di menu bar selalu tampil dan tidak bisa dimatikan.
  - **Report:** sertakan screenshot di report dan Excel (ya).
  - **Email:** aktif/nonaktif (mati), alamat atasan, akun pengirim, jadwal kirim per jam atau per hari (per hari), tinjau sebelum dikirim (ya), dan tombol **Kirim email tes**.
- **Ada task berjalan:** screenshot disimpan ke task itu, lengkap dengan jam, dan masuk ke report (galeri per task dan export Excel).
- **Tidak ada task berjalan:** kirim ke email atasan yang diatur di Settings, digabung per jam atau per hari supaya tidak membanjiri inbox.
- **Terbuka bagi yang dipantau:** harus disetujui dan diaktifkan oleh pemilik Mac. Ikon menu bar berubah selama perekaman aktif, dan ada notifikasi tiap screenshot diambil. Tidak ada mode tersembunyi.
- **Kontrol pengguna:** jeda, lihat dan hapus screenshot sebelum dikirim (penghapusan tercatat di report), daftar app yang dikecualikan (password manager, bank, chat pribadi), dan tidak merekam di luar jam kerja, saat layar terkunci, atau saat istirahat.
- **Ukuran file (wajib hemat):**
  - Simpan sebagai HEIC, sisi terpanjang 1600 px, kualitas 60%. PNG asli tidak pernah disimpan.
  - Target maksimal 150 KB per gambar; jika lebih, kualitas lalu ukuran diturunkan otomatis.
  - Layar yang tidak berubah sejak screenshot terakhir tidak disimpan ulang, cukup dicatat "tidak berubah".
  - Tingkat kualitas: Hemat 1280 px, Standar 1600 px, Tajam 2048 px.
  - Email dan Excel memakai thumbnail JPEG kecil, karena HEIC tidak selalu bisa dibuka di sana.
- **Batas penyimpanan:** maksimal 500 MB dan terhapus otomatis setelah 30 hari; yang tertua dihapus lebih dulu. File tetap lokal kecuali yang dikirim ke email.
- **Perkiraan ruang** (8 jam kerja, 1 layar, batas atas 150 KB): tiap 10 menit sekitar 7 MB per hari atau 160 MB per bulan; tiap 20 menit setengahnya.
- **Hasil uji awal:** 3 gambar contoh ukuran layar Retina, PNG 0,6–4,7 MB menjadi HEIC 57–83 KB; JPEG setara 121–152 KB. Layar kerja asli yang padat teks bisa lebih besar, jadi perlu diuji ulang, termasuk keterbacaan teksnya.
- **Catatan teknis:**
  - Perlu izin Screen Recording di macOS, yang bisa diminta ulang secara berkala.
  - Pengiriman email perlu akun SMTP (password di Keychain) atau lewat Mail.app.
  - README sekarang menulis "no network"; kalimat itu harus diubah jika fitur ini dibuat.
- **Keputusan yang dipakai:**
  1. Saat tidak ada task berjalan, tidak ada screenshot. Yang dikirim hanya teks, misalnya "tidak ada task berjalan 10:20–11:00".
  2. Untuk diri sendiri. Jika nanti dipakai untuk tim, perlu persetujuan tertulis karyawan dan pengecekan aturan perusahaan serta UU Perlindungan Data Pribadi.
- **Hasil:** catatan di tabel `screen_captures` (schema v12), gambar sebagai file HEIC di folder sendiri. Email dikirim lewat app Mail, jadi Kynora tidak menyimpan password email. Restore backup tidak pernah menyalakan fitur ini.

### [x] T84. Advanced backup: iCloud Drive, Google Drive, atau OneDrive (F15)
- **Lanjutan dari F3** (backup lokal, sudah selesai).
- **Manfaat:** data tetap aman walau Mac rusak atau hilang.
- **Settings → Backup → Advanced** (awalnya mati; punya pengaturan sendiri, terpisah dari backup lokal):
  - **Tujuan:** iCloud Drive, Google Drive, OneDrive, atau folder lain.
  - **Jadwal:** setiap backup lokal, mingguan, atau manual (setiap backup lokal).
  - **Data yang di-backup:** **Lengkap** atau **Pilih sendiri** (Lengkap). Pilihannya:
    - Task, beserta kategori, sesi kerja, dan riwayatnya. Selalu ikut, karena data lain bergantung padanya.
    - Rencana harian dan jam kerja
    - Catatan
    - Task berulang
    - Reminder
    - Settings
    - File lampiran
  - **Rentang data:** semua, atau hanya 1, 3, 6, atau 12 bulan terakhir (semua). Task yang belum selesai selalu ikut, berapa pun umurnya.
  - **Lama simpan:** pilihan yang sama dengan backup lokal (1 bulan).
  - **Enkripsi password:** opsional. Jika password lupa, backup itu tidak bisa dibuka.
  - **Status:** salinan terakhir, ruang terpakai, dan tombol **Tes tujuan**.
- **Cara memulihkan:**
  - **Lengkap:** menggantikan seluruh data, seperti restore sekarang.
  - **Pilih sendiri atau rentang terbatas:** digabungkan ke data yang ada, seperti import arsip JSON sekarang. Tidak ada data yang dihapus. Sebelum disimpan, Kynora memberi tahu bahwa backup ini tidak lengkap.
- **Cara yang diusulkan:** menyalin ke folder sinkron milik app cloud yang sudah ter-install. Kynora tidak perlu login atau menyimpan password akun; upload dilakukan oleh app cloud itu.
- **Alternatif:** login langsung ke Google/Microsoft dari Kynora. Tidak perlu app cloud, tetapi perlu pendaftaran app, penyimpanan token, dan akses jaringan.
- **Aturan:**
  - Cloud hanya salinan tambahan. Jika cloud gagal, backup lokal tidak terpengaruh dan muncul peringatan.
  - Yang disalin hanya file backup yang sudah jadi, bukan database yang sedang dipakai, karena sinkron database aktif bisa merusaknya.
  - Aturan hapus otomatis sama dengan F3.
  - Ini backup, bukan sinkron antar-Mac.
- **Catatan:** Kynora hanya bisa memastikan file sudah tersalin ke folder, belum tentu sudah selesai ter-upload.
- **Keputusan yang dipakai:** password bersifat opsional, dan backup disalin ke folder milik app cloud yang ter-install (bukan login langsung).
- **Hasil:** salinan masuk ke subfolder `Kynora Backups`; password disimpan di Keychain. Pilihan data juga mencakup Habits.

### [x] T85. Project / goal (F11)
- **Isi:** kelompokkan task ke dalam project dengan progress dan target tanggal sendiri.
- **Hasil:** halaman Projects (⌘9), schema v11. Menghapus project tidak menghapus task-nya.

### [x] T86. Tampilan sesuai banner dan logo "K" (F13)
- **Sudah ada:** app mengikuti mode terang/gelap macOS.
- **Isi:** pilihan Terang / Gelap / Ikuti sistem di Settings, warna ungu-biru seperti banner README, dan icon "K".
- **Catatan:** perlu file logo terpisah (SVG atau PNG 1024×1024).
- **Hasil:** pilihan tampilan di Settings → General, warna ungu-biru di seluruh app, dan icon "K".
- **Icon:** digambar ulang oleh Claude mengikuti bentuk di banner, bukan file logo asli. Jika file aslinya (SVG atau PNG 1024×1024) ada, ganti `Resources/icon.svg` lalu jalankan `Scripts/make-icon.sh`.

**Permintaan tambahan yang dikerjakan bersama tahap ini**
- Backlog: pilih banyak task sekaligus (pilih semua, jadwalkan, ubah prioritas atau kategori, selesaikan, buang ke Trash, pulihkan, hapus permanen).
- Lonceng dipindah ke sisi paling kanan title bar.
