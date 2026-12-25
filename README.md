# TikCam

Aplikasi kamera iPhone khusus rekam video.

## Isi versi ini

- Rekam video dengan suara stereo, tersimpan otomatis ke Photos
- Kamera depan dan belakang
- 4K atau HD, 60 atau 30 fps, HDR atau SDR
- Zoom (tombol lensa dan cubit), ketuk untuk fokus

## Mengambil file IPA

1. Buka tab **Actions**, lalu pilih build teratas yang bertanda centang hijau.
2. Gulir ke bagian **Artifacts** dan klik `TikCam.ipa`.
3. Buka file itu di Sideloadly dan install ke iPhone.

IPA ini tidak ditandatangani. Sideloadly yang menandatanganinya dengan Apple ID kamu.

## Untuk pengembang

Proyek Xcode dibuat dari `project.yml` dengan [XcodeGen](https://github.com/yonaskolb/XcodeGen): jalankan `xcodegen generate`.

Setiap frame kamera melewati `AVCaptureVideoDataOutput` lalu `MovieRecorder` (AVAssetWriter), sehingga filter bisa disisipkan di antaranya.
