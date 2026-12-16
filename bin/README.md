# r2-upload.sh

Skrip otomatisasi berbasis `rclone` dan `python3` untuk menyinkronkan direktori repositori paket lokal (default: `/var/www/html`) ke Cloudflare R2 (default: `r2:repo`) sekaligus men-generate halaman direktori statis (`index.html`).

## Prasyarat

- `rclone` (dengan remote `r2` terkonfigurasi ke bucket target)
- `python3` (standard library, tanpa dependensi eksternal)

## Fitur Utama Sinkronisasi

- **Atomic `repodata/` Sync**: Mencegah *race condition* dan error `404` pada klien `dnf` saat sinkronisasi berjalan:
  1. Mengunggah berkas metadata baru (`.zst`, `.xml`) kecuali `repomd.xml`.
  2. Mengunggah `repomd.xml` paling akhir dengan header `Cache-Control: no-cache, must-revalidate`.
  3. Menghapus berkas metadata hash lama menggunakan `rclone sync --delete-after`.
- **Single-Directory Render (`--single-dir`)**: Memperbarui `index.html` untuk satu folder spesifik dalam hitungan detik tanpa memindai ulang sub-direktori di bawahnya.
- **Direct R2 Listing (`--from-r2`)**: Membangun ulang `index.html` langsung dari struktur objek di bucket R2 tanpa membutuhkan salinan file fisik di server lokal.
- **Path & Bucket Fleksibel (`--local-dir` & `--bucket`)**: Memungkinkan target direktori lokal dan bucket R2 diubah langsung melalui argumen CLI tanpa mengedit isi skrip.
- **CDN Cache Control**: Seluruh berkas `index.html` diunggah dengan `Cache-Control: no-cache, must-revalidate` agar pembaruan indeks langsung terbaca di Cloudflare CDN.

## Fitur Halaman Direktori (`index.html`)

Karena Cloudflare R2 tidak menyediakan *directory listing* bawaan, skrip men-generate `index.html` statis yang mencakup:

- **Stempel Tanggal & Jam GMT+7 (WIB)**: Seluruh waktu modifikasi berkas dikonversi dari UTC ke zona waktu Indonesia Barat (`12/16/2026, 21:19 GMT+7`).
- **Pencarian / Filter Instan**: Kotak input di bagian atas halaman untuk menyaring nama file atau folder secara *real-time* di sisi klien (JavaScript murni, tanpa beban server).
- **Navigasi Breadcrumb & Parent Link (`../`)**: Judul halaman bisa diklik per segmen path (`repo / 26 / bayu`) ditambah tautan `../` untuk kembali ke direktori induk.
- **Ukuran File Ringkas**: Menampilkan ukuran file dalam format ringkas (`B`, `K`, `M`, `G`) serta memisahkan urutan folder di atas dan file di bawah.
- **Pengecualian Folder Internal Flatpak/OSTree**: Otomatis mengabaikan sub-direktori objek internal repositori Flatpak (`objects`, `deltas`, `delta-indexes`, `state`, `tmp`) agar proses indeksing tetap cepat.

## Contoh Penggunaan

```bash
# Sinkronisasi direktori lokal (/var/www/html/iso) ke R2 + generate index.html
r2-upload.sh iso android

# Sinkronisasi atomik khusus folder repodata
r2-upload.sh 26/epel/repodata

# Generate ulang index.html langsung dari R2 tanpa upload ulang paket
r2-upload.sh --index-only --from-r2 26/bayu 26/elrepo

# Render ulang index.html satu direktori saja secara cepat (tanpa rekursi)
r2-upload.sh --index-only --single-dir --from-r2 26

# Perbarui index.html direktori akar (/)
r2-upload.sh --index-only --from-r2 --root-only

# Gunakan direktori lokal dan bucket R2 kustom
r2-upload.sh --local-dir /srv/repo --bucket r2:staging-repo 26/bayu
```
