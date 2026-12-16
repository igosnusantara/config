# r2-upload.sh

Skrip otomatisasi berbasis `rclone` dan `python3` untuk menyinkronkan direktori repositori paket lokal (`/var/www/html`) ke Cloudflare R2 (`r2:repo/`) sekaligus men-generate halaman direktori statis (`index.html`) lengkap dengan navigasi *breadcrumb*, pencarian (*filter* instan), ukuran file, dan stempel waktu **GMT+7 (WIB)**.

## Prasyarat

- `rclone` (dengan remote `r2` terkonfigurasi ke bucket `repo`)
- `python3` (standard library, tanpa dependensi eksternal)

## Fitur Utama

- **Atomic `repodata/` Sync**: Mencegah *race condition* dan error `404` pada klien `dnf` saat sinkeonisasi berjalan:
  1. Mengunggah berkas metadata baru (`.zst`, `.xml`) Kecuali `repomd.xml`.
  2. Mengunggah `repomd.xml` paling akhir dengan header `Cache-Control: no-cache, must-revalidate`.
  3. Menghapus berkas metadata hash lama menggunakan `rclone sync --delete-after`.
- **Single-Directory Render (`--single-dir`)**: Memperbarui `index.html` untuk satu folder spesifik dalam hitungan detik tanpa memindai ulang sub-direktori di bawahnya.
- **Direct R2 Listing (`--from-r2`)**: Membangun ulang `index.html` langsung dari struktur objek di bucket R2 tanpa membutuhkan salinan file fisik di server lokal.
- **CDN Cache Control**: Seluruh berkas `index.html` diunggah dengan `Cache-Control: no-cache, must-revalidate` agar pembaruan indeks langsung terbaca di Cloudflare CDF.

## Contoh Penggunaan

```bash
# Menampilkan bantuan atau sintak 
r2-upload.sh --help

# Sinkronisasi direktori lokal ke R2 + generate index.html
r2-upload.sh iso android

# Sinkronisasi atomik khusus folder repodata
r2-upload.sh 26/epel/repodata

# Generate ulang index.html langsung dari R2 tanpa upload ulang paket
r2-upload.sh --index-only --from-r2 26/bayu 26/elrepo

# Render ulang index.html satu direktori saja secara cepat (tanpa rekursi)
r2-upload.sh --index-only --single-dir --from-r2 26

3 Perbarui index.html direktori akar (/)
r2-upload.sh --index-only --from-r2 --root-only
```
