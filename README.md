# iMporter

<p align="center">
  <img src="assets/iMporter-iM-icon-1024.png" width="120" alt="iMporter icon">
</p>

**English** | [简体中文](README.zh-CN.md)

A native macOS app for browsing, filtering and importing photos and videos from an
iPhone connected over USB — built to fill the gaps Apple's Image Capture leaves in the
day-to-day workflow.

Image Capture gives you a flat thumbnail wall and an "Import All" button. iMporter is
about the step before that: look at what is actually on the phone, throw away what you
don't need, and only then copy.

> ## ⚠️ Read this first: four things iMporter cannot do
>
> iMporter is built entirely on `ImageCaptureCore`. Over a USB/PTP connection that
> framework does not expose the following, so these are **framework-level limitations,
> not bugs waiting for a pull request**:
>
> 1. **Deleting files on the iPhone has no effect.** The delete call reports success,
>    the asset stays on the device and comes back after reconnecting. iMporter therefore
>    reads the file back to verify and never claims a deletion that did not happen — to
>    actually delete, use Image Capture or the phone itself.
> 2. **Media type cannot be read from the device.** The only information available is
>    the file extension / coarse UTI (JPEG, HEIC, MOV, MP4). Whether something is a
>    screenshot, selfie, panorama, burst, slow-motion clip or time-lapse is not exposed,
>    so filtering by media kind is **extension-based only**.
> 3. **Albums created on the iPhone are not reachable.** `ICCameraDevice.mediaFiles` is a
>    flat list and `ICCameraFolder` only mirrors the DCIM directory tree. Albums in the
>    Photos library — including ones you created yourself — cannot be listed.
> 4. **Live Photos arrive without the motion component.** `ICCameraFile` exposes
>    `sidecarFiles` and `pairedRawImage` but no paired-video property, so a Live Photo
>    imports as a still image.
>
> All four were reproduced on a real device; environment and detail are in
> [Known limitations](#known-limitations).

## Download

Grab the DMG from [Releases](https://github.com/tychoon/iMporter/releases), drag
`iMporter.app` into `/Applications` and launch it.

The build is **universal (Apple Silicon + Intel)** and signed ad-hoc, not notarized, so the
first launch needs one extra step: right-click the app → **Open**, or clear the
quarantine flag in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/iMporter.app
```

## Screenshots

**Browse what is on the phone** — thumbnails stream in as a waterfall grid, with the
filter sidebar on the left.

![Waterfall grid of the connected iPhone](docs/screenshot-grid.jpg)

**Pick a batch, then import** — ⌘-click or drag to select, the detail panel shows what
is queued.

![Multi-selection with the detail panel](docs/screenshot-selection.jpg)

## Features

- Auto-connects to the device and streams thumbnails into a waterfall grid
- Filter by media kind (photo / video), date range and device
- Single click to preview, double click or space for the full-screen viewer, inline
  video playback with AVKit
- Multi-select with ⌘-click and marquee (drag) selection
- Batch import with per-file progress, plus an import ledger that skips files already
  copied in a previous session
- Deletion requests are verified by reading bytes back from the device instead of
  trusting the callback, so a "success" is never reported while the file is still there

## Requirements

- macOS 12 (Monterey) or later, on Apple Silicon or Intel — the release is a universal binary
- On macOS 12 the sidebar is a plain split view: no collapsible sidebar, no material background
- Xcode 15+ or the Swift 5.9 toolchain
- An iPhone/iPad connected over USB, unlocked and trusted

## Build

```bash
git clone <repo-url> iMporter
cd iMporter
swift build -c release
# or: open Package.swift
```

Ship a universal binary with `swift build -c release --arch arm64 --arch x86_64`.

`Resources/Info.plist` holds the bundle metadata. To produce a standalone `.app`, wrap
the built executable in an app bundle and copy `assets/iMporter-AppIcon.icns` into
`Contents/Resources/`.

## Known limitations

### 1. Deleting on the device does not work

A delete request sent through `ImageCaptureCore` either gets silently dropped or only
removes the DCIM entry without updating `Photos.sqlite`, so the asset reconnects back
into existence. Apple's own Image Capture behaves identically, which points at the iOS
side of the PTP session rather than at client code. iMporter does not trust the
completion callback: it re-reads the file from the device to confirm, and when the
device refuses, offers to open Image Capture instead.

### 2. Media type is inferred from the file extension

The framework hands out coarse UTIs only. Screenshot / selfie / panorama / burst /
slow-motion / time-lapse classification is unavailable, so grouping and filtering by
"media type" in iMporter works off the extension and is therefore approximate. (Known
future gap: a HEIC screenshot and a HEIC photo are indistinguishable at this layer.)

### 3. Only the DCIM tree, never the album structure

`ICCameraDevice.mediaFiles` returns a flat list of files; `ICCameraFolder` can walk the
DCIM hierarchy but nothing above it. Albums defined in the Photos library — albums you
created, smart albums, shared albums — are outside what the USB session exposes.

### 4. No paired video for Live Photos

`ICCameraFile` has `sidecarFiles` and `pairedRawImage`, but no counterpart to the
`pairedVideo` concept the Photos framework has. The motion component is generally not
delivered over this path, so a Live Photo ends up on the Mac as a single still.

All of the above were reproduced on macOS 27.2.1 (26B131) with an iPhone 12 Pro Max,
and have been reported to Apple via Feedback Assistant.

## Privacy

iMporter talks to the device exclusively through ImageCaptureCore. It makes no network
requests, collects no analytics, and writes nothing outside the destination folder you
choose (plus a small import ledger used to skip duplicates).

## Status

Personal project, developed iteratively. Issues and pull requests are welcome, but
expect the API and the UI to keep moving.

## License

MIT — see [LICENSE](LICENSE).
