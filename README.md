# mBoard Pad (Flutter)

Zero-latency diary whiteboard & wireless mobile slate companion for **Mphatic Gateway**.

## Highlights
- **Diary Canvas & Custom Painter (`lib/diary_painter.dart`, `pad_screen.dart`)** — responsive freehand ink rendering with page management.
- **Live WebSocket Sync (`lib/ws_client.dart`)** — mirrors mobile handwriting and board strokes directly to the desktop/Gateway board.
- **Offline SQLite Board Store & PDF Export (`lib/local_board_store.dart`, `mboard_pdf_generator.dart`)** — saves multi-page notebooks offline and exports portable PDFs.
- **QR Pairing & In-App Feedback (`lib/qr_scan_screen.dart`, `review_screen.dart`)** — instant LAN pairing via Gateway QR codes.

## Build & Test
```bash
flutter pub get
flutter test
flutter build apk --release
```

---

*Built by **Mphathisi Ndlovu** (`Teqmaster` / `Mphatic`) under **M.P.A.S** · [mphathisi.com](https://mphathisi.com) · [iDevMight29K](https://idevmight29k.vercel.app) · [@theteqmaster-cyber](https://github.com/theteqmaster-cyber)*
