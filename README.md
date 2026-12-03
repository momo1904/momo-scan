# MomoScan

A document scanner app for Android, built with Flutter. Photograph paper
documents with your phone camera (or import images from the gallery),
clean them up with filters, and save everything as one multi-page PDF
you can share anywhere.

Original code and design, inspired by the general category of mobile
document scanners.

## Features

### Done in v0.1

- [x] Camera capture with live preview
- [x] Import pages from the photo gallery
- [x] Multi-page scanning: scan a page, tap **Add page**, scan the next
- [x] Page reordering in the edit screen (move page earlier / later)
- [x] Rotate pages
- [x] Filters: Original, Grayscale, Black & White, Enhanced contrast
- [x] **One PDF per document** — all pages combined in order, one image per page
- [x] Local document library with thumbnails, name, date, and page count
- [x] Rename documents (button in document view, or long-press in the list)
- [x] Share the PDF via the system share sheet
- [x] Delete documents
- [x] OCR: extract text from a page (ML Kit, Latin script) with copy button
- [x] Reserved 50dp space at the bottom of the home screen for a future ads banner (no ads SDK yet)

### Planned

- [ ] Automatic edge detection and cropping
- [ ] Perspective correction
- [ ] Arabic-script OCR option
- [ ] Cloud sync (e.g. Google Drive)
- [ ] Search inside documents (searchable PDFs)
- [ ] Ads banner integration (placeholder space already reserved)

## Build

Requirements: Flutter (stable channel) and an Android SDK for local builds.

```bash
flutter pub get
flutter build apk --release
```

The APK is produced at `build/app/outputs/flutter-apk/app-release.apk`.

### CI

Every push to `main` triggers the GitHub Actions workflow in
`.github/workflows/build-apk.yml`, which analyzes the code, builds a
release APK, and uploads it as the `momo-scan-apk` artifact. Download it
from the workflow run page on GitHub, install it on an Android phone
(you may need to allow "install from unknown sources"), and test.

## How it works

- Documents are stored locally in the app documents directory under
  `scans/<id>/` (page JPEGs + `document.pdf`), with a JSON index at
  `scans/index.json`.
- Image filters and rotation run off the UI thread via `compute()`.
- PDFs are generated with the `pdf` package, one A4 page per scan.
