# IGOS Nusantara 26 Configuration 🚀

Repositori ini berisi kumpulan konfigurasi standar (*dotfiles*) untuk lingkungan terminal **IGOS Nusantara 26**, yang juga kompatibel dengan distro Linux lainnya seperti Fedora, AlmaLinux, Ubuntu, dan Debian.

## 📋 Daftar Konfigurasi
- **Bash**: Prompt berwarna, alias praktis, dan optimasi shell.
- **Tmux**: Status bar kustom, dukungan mouse, dan navigasi panel yang mudah.
- **Fastfetch**: Logo ASCII resmi IGOS Nusantara.
- **Conky**: Pemantauan sistem ringan untuk desktop.

---

## 🛠️ Cara Instalasi Otomatis (Direkomendasikan)

Gunakan skrip instalasi untuk melakukan backup konfigurasi lama dan memasang konfigurasi baru secara otomatis:

```bash
dnf install curl tmux -y
curl -L s.id/ignconfig | bash

## Skrip Utilitas (`bin/`)

- **[`bin/r2-upload.sh`](bin/README.md)**: Skrip sinkronisasi repositori paket lokal ke Cloudflare R2 (`r2:repo/`) dan generator halaman direktori statis (`index.html`) dengan waktu GMT+7 (WIB) serta *atomic sync* untuk `repodata/`.
