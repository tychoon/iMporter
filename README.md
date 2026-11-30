# iMporter

A native macOS app for browsing, filtering and importing photos and videos from a
connected iPhone over USB — built to fill the day-to-day gaps of Apple's Image Capture.

Apple's Image Capture gives you a flat thumbnail wall and an "Import All" button.
iMporter is meant for the part before that: look at what is on the phone, throw away
what you don't need, and only then copy.

## Features

- Auto-connect to the device and stream thumbnails into a waterfall grid
- Filter by media kind (photo / video), date range and device
- Single-click to preview, double-click / space for the full-screen viewer, inline
  video playback with AVKit
- Multi-select with ⌘-click and marquee (drag) selection
- Batch import with per-file progress, plus an import ledger that skips files already
  copied in a previous session
- Deletion requests are verified by reading bytes back from the device instead of
  trusting the callback, so a "success" is never reported when the file is still there
  (see limitations below)

## Requirements

- macOS 14 or later
- Xcode 15+ or the Swift 5.9 toolchain
- An iPhone/iPad connected over USB, unlocked and trusted

## Build

```bash
git clone <repo-url> iMporter
cd iMporter
swift build -c release
# or: open Package.swift
```

`Resources/Info.plist` holds the bundle metadata. To produce a standalone `.app`,
wrap the built executable in an app bundle and copy `assets/iMporter-AppIcon.icns`
into `Contents/Resources/`.

## Known limitations

All of the following were reproduced on macOS 27.2.1 (26B131) with an iPhone 12 Pro Max
and are **not** limitations of this app — they come from what ImageCaptureCore exposes
over USB/PTP. They have been reported to Apple.

| Area | Behaviour |
| --- | --- |
| Deleting on device | Deleting via ImageCaptureCore reports success but the asset is not removed from the iPhone; it reappears after reconnecting. Image Capture.app behaves identically, so the cause is on the iOS side of the PTP session. iMporter reads the file back to verify, and when the device refuses it offers to open Image Capture. |
| Albums | `ICCameraDevice.mediaFiles` is a flat list and `ICCameraFolder` only mirrors the DCIM directory layout. Albums from the Photos library, including user-created ones, are not reachable. |
| Live Photos | `ICCameraFile` exposes `sidecarFiles` and `pairedRawImage`, but no paired video. The motion component is generally not exposed, so Live Photos import as still images. |
| Media types | Screenshot / selfie / panorama / burst / slow-motion / time-lapse classification is not available; only coarse UTIs (JPEG, HEIC, MPEG-4) are provided. |

## Privacy

iMporter talks to the device exclusively through ImageCaptureCore. It makes no network
requests, collects no analytics and writes nothing outside the destination folder you
choose (plus an import ledger used to skip duplicates).

## Status

Personal project, developed iteratively. Issues and pull requests are welcome, but
expect the API and the UI to keep moving.

## License

MIT — see [LICENSE](LICENSE).
