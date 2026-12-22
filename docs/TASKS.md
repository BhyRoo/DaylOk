# Backlog perbaikan dari code review

Dikerjakan satu per satu, sesuai urutan. Setiap task harus ditutup dengan
`swift build` bersih dan `swift test` lulus, ditambah test baru yang disebut
di bagian **Selesai jika**.

Status: `[ ]` belum · `[~]` sebagian (lihat **Sisa**) · `[x]` selesai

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

### [~] T34. Aksesibilitas dan lokalisasi
- `accessibilityLabel` di tombol ikon; `LocalizedStringKey`; plural via String Catalog.
- **Sisa:** belum ada String Catalog (`.xcstrings`); plural memakai `formatTaskCount()` / inflection Foundation.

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
