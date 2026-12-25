# TikCam

Aplikasi kamera iPhone khusus rekam video.

## Isi versi ini

- Rekam video dengan suara stereo, tersimpan otomatis ke Photos
- Kamera depan dan belakang
- 1080p 60 fps, HDR atau SDR
- Timer 3, 5, atau 10 detik dengan bunyi dan angka besar di layar
- Durasi 15, 30, 60 detik, atau atur sendiri sampai 10 menit, dengan sisa waktu dan berhenti otomatis
- Autofocus terus-menerus, ketuk untuk fokus ke satu titik
- Zoom (tombol lensa dan cubit)

## Mengambil file IPA

1. Buka tab **Actions**, lalu pilih build teratas yang bertanda centang hijau.
2. Gulir ke bagian **Artifacts** dan klik `TikCam.ipa`.
3. Buka file itu di Sideloadly dan install ke iPhone.

IPA ini tidak ditandatangani. Sideloadly yang menandatanganinya dengan Apple ID kamu.

## Untuk pengembang

Proyek Xcode dibuat dari `project.yml` dengan [XcodeGen](https://github.com/yonaskolb/XcodeGen): jalankan `xcodegen generate`.

Setiap frame kamera melewati `AVCaptureVideoDataOutput` lalu `MovieRecorder` (AVAssetWriter), sehingga filter bisa disisipkan di antaranya.
