# Framed MVP (Android Auto-Framing Camera)

MVP aplikasi kamera Android berbasis Flutter dengan mekanisme **auto-framing / aimbot** ala Framed:
- **Scan (Sparkle Button)** → Countdown `3..2..1` → Deteksi objek real-time via **Google ML Kit**.
- **Lock (Kotak Kuning)** → Panduan arah gerak real-time (`Geser kanan →`, `← Geser kiri`, `Arahkan sedikit ke bawah ↓`, `↑ Arahkan sedikit ke atas`).
- **Aligned (Kotak Hijau + Auto-Zoom)** → Otomatis memanggil `setZoomLevel()` agar subjek mengisi ~60% lebar layar, lalu auto-shutter.
- **Developing Lab** → Tab **Looks** (`Clean`, `Gold 200`, `Portra 400`, `Cine 800T`, `Tri-X 400`), **Adjust** (`Warmth`, `Contrast`), **Effects** (`Grain`, `Vignette`), **Frames** (`None`, `Border`, `Instant`, `Film`), Before/After, dan simpan ke galeri.

## Cara Menjalankan (Windows 11 / VS Code)

1. Ekstrak zip ini ke folder lokal, lalu buka folder tersebut di **VS Code**.
2. Jalankan perintah berikut untuk melengkapi struktur Android bawaan Flutter (jika belum ada `gradlew`/folder `res`):
   ```bash
   flutter create . --platforms=android
   ```
3. Ambil semua package:
   ```bash
   flutter pub get
   ```
4. Pastikan HP Android (USB Debugging aktif) terhubung, lalu jalankan:
   ```bash
   flutter run
   ```

## Catatan Tuning
- Threshold toleransi tengah ada di `lib/screens/camera_screen.dart` (`const threshold = 42.0;`).
- Target lebar subjek saat auto-zoom bisa diatur di baris `final targetZoom = (screenSize.width * 0.60) / objectBox.width;`.
- Processing crop & filter sudah dijalankan di isolate (`compute`) agar UI tetap mulus di HP Android.
