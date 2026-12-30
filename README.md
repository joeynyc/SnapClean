<div align="center">

<img src="SnapClean/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" alt="SnapClean app icon">

# SnapClean

**Snap it. Mark it up. Ship it.**<br>
A fast, native macOS screenshot and screen recording tool that lives in your menu bar.

[![CI](https://github.com/joeynyc/SnapClean/actions/workflows/ci.yml/badge.svg)](https://github.com/joeynyc/SnapClean/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white)
![Dependencies](https://img.shields.io/badge/dependencies-zero-6E56CF)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

<img src="docs/images/editor.png" width="820" alt="The SnapClean editor with an arrow and a box drawn on a captured chart">

</div>

## ✨ What it does

|  |  |
| --- | --- |
| 🎯 **Capture anything** | A region, a single window, or the whole screen, using ScreenCaptureKit. |
| ✏️ **Mark it up** | Arrows, text, boxes, ovals, lines, freehand, plus blur and pixelate for anything private. |
| ↩️ **Change your mind** | Full undo and redo while you annotate. |
| 📥 **Lands in Downloads** | Saves go straight to `~/Downloads` and never overwrite an existing file. |
| 🕘 **History** | Browse screenshots and recordings together, or filter by type. Click to pin a screenshot or edit a recording. |
| 📌 **Pin to screen** | Float a screenshot above every app while you work from it. |
| ⌨️ **Your shortcuts** | Record your own global hotkeys in Preferences. |
| ⏱️ **Timer or instant** | Use a 3, 5, or 10-second countdown for full-screen shots, or turn it off. |

<div align="center">
<img src="docs/images/welcome.png" width="560" alt="The SnapClean welcome window with region, window, and screen capture buttons">
</div>

## Screen recording

Choose **Record Screen…** in the welcome window or menu bar. Choose **Quick Record** for a ready-to-share MP4 or **Studio** for an editable project. Enable microphone or system audio if needed. Both default to off. For window recordings, system audio includes the entire selected app. For region and display recordings, sounds from outside the visible area can be recorded.

Drag a region within one display, click a window, or click a display. Press Escape during selection or the three-second countdown to cancel. The floating controls show elapsed recording time and let you pause, resume, or stop. A dashed outline marks a selected region. While paused, capture devices stay active, but SnapClean omits that interval from the file. You can also use **Stop and Save** in the SnapClean menu bar. Choose **Show Last Recording in Finder** to locate the MP4 in Downloads.

Quick recordings include the pointer. Choose 30 or 60 fps and H.264 or HEVC. Native targets the source pixel dimensions, capped at 4096 pixels on the long edge for H.264 or 7680 for HEVC, subject to encoder support. The 1080p, 1440p, and 4K options fit the selection within that resolution without enlarging it. Capture frame rate varies with screen activity.

The countdown shows source pixels, recording size, and target bitrate. For sharp 2× zooms in 1080p landscape video, aim for at least 3840 × 2160 source pixels. When working remotely, check the Mac’s actual resolution. If Jump Desktop changes it, use **Display → Resolution → Same as remote computer** in your connection settings.

When both audio sources are enabled, allow extra time and disk space for the final mix. History shows a video thumbnail and duration. Click the thumbnail to edit, use the play button to open your default player, or drag the MP4 into another app.

If SnapClean quits unexpectedly, look for **Interrupted Recordings** in the welcome window or menu bar after relaunch. Select a recording and choose **Recover to Downloads**. Recovery uses completed movie fragments. The last incomplete fragment or a very short recording may be unavailable. Failed recoveries leave the original in place. Choose **Show in Finder** to inspect it.

## Export quality

**Export for X** writes an MP4 to Downloads without posting it. The X Premium preset targets 1920 × 1080 at 30 fps, H.264 High Profile, Rec. 709 SDR, 18 Mbps video and 192 kbps AAC when audio is present. It budgets for the 16 GB cap, switches to 720p above two hours, and rejects clips of four hours or longer. X can change streaming quality after upload. See [X web limits](https://help.x.com/en/using-x/x-videos) and [Premium duration limits](https://help.x.com/en/using-x/premium-longer-videos).

Open **Export MP4…** to preview the current frame, inspect at 100%, check estimated size, and optionally sharpen text. The preview shows scaling and effects before compression. Bitrates and sizes are estimates, especially on static screens.

- **YouTube 4K** targets 3840 × 2160 at 60 fps. **TikTok** and **Instagram Reels** target 1080 × 1920 at 30 fps. The full screen fits inside the canvas with black bars where needed. Enlarging a small source cannot restore detail.
- **Original Quality** copies untouched Quick Record files directly when sharpening is off. Edited footage renders at source size using the source codec and a 30 or 60 fps target.
- **Custom** lets you choose even pixel dimensions, frame rate, video codec, and target bitrate.

## Studio Mode

Select **Studio** before recording. SnapClean saves a `.snaprec` project to Downloads. Click **Edit Last Recording** or open **History → Studio** to edit it.

- The original screen video has no system cursor. SnapClean samples pointer position and mouse button state during recording, keeping in-frame coordinates and click times locally. It does not collect typed keys. Very short clicks can fall between samples.
- The camera automatically zooms toward clicks. Yellow dots on the filmstrip mark active zooms. Use **Click zooms** in the inspector to jump to a click or disable its zoom.
- Adjust zoom strength and hold time, smooth or hide the pointer, and toggle click ripples. Choose a preset, solid color, custom gradient, or image. Set padding, corner radius, and shadow, then click **Apply Style**. A zoom of 1× disables camera motion.
- Applied changes, cuts, and redactions save inside the project. **Restore Original Timeline** resets edits, including masks, and can be undone. Keep projects in Downloads for write access. Imported backgrounds are copied into the project.
- **Share an exported MP4 or GIF.** A project contains the original unredacted footage, pointer data, and imported images. Crash recovery can salvage complete video fragments but does not recover Studio pointer data.

## Editing recordings

Open **Edit Last Recording** or click a recording in History. Each recording opens in its own editor window. The original MP4 stays untouched. For Quick Record, export before closing the window to keep your changes. Studio projects save applied edits automatically.

- Press Space to play or pause. Click or drag across the filmstrip to scrub. The arrow buttons step by 1/30 second.
- Drag the yellow handles or use **Set In** and **Set Out** at the playhead. **Keep Selection** trims the ends. **Cut Selection** removes the selected interval and joins the remaining clips. Repeat as needed or undo and redo with the toolbar arrows.
- Choose **Blur**, **Pixelate**, or **Cover** and drag a rectangle on the video. Each mask stays in place for the selected time range. Blue lines show masked intervals. Use **Masks** to select or remove a mask. For sensitive text, use opaque Cover and review the exported result. Masks do not follow moving content.
- **Edit Frame** sends the current edited frame to the screenshot editor. Finish any open screenshot first.
- **Export MP4** saves the entire edited timeline with audio to Downloads and adds it to History. **GIF…** saves a silent loop to Downloads at the chosen size and frame rate. Trim long clips first to reduce file size. Closing the editor during export cancels the export.

## ⌨️ Shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>F1</kbd> | Capture region |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>F2</kbd> | Capture window |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>F3</kbd> | Capture screen |
| <kbd>⌘</kbd><kbd>Z</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>Z</kbd> | Undo / redo |
| <kbd>⌘</kbd><kbd>C</kbd> | Copy |
| <kbd>⌘</kbd><kbd>S</kbd> | Save |
| <kbd>Esc</kbd> | Cancel a capture |

You can change the capture shortcuts in **Preferences → Shortcuts**.

## 📥 Install

1. Download the `.dmg` from the [latest release](https://github.com/joeynyc/SnapClean/releases/latest).
2. Open it and drag **SnapClean** to **Applications**.
3. Launch SnapClean and allow **Screen Recording** when macOS asks.

SnapClean needs macOS 14 Sonoma or later and runs natively on Apple silicon and Intel Macs.

## 🛠️ Build from source

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
git clone https://github.com/joeynyc/SnapClean.git && cd SnapClean
xcodegen generate
./build.sh run
```

| Command | What it does |
| --- | --- |
| `./build.sh build` | Debug build |
| `./build.sh test` | Run the unit tests (CI runs the same thing) |
| `./build.sh run` | Build and launch the newest Debug build |
| `./build.sh dmg` | Signed, notarized release DMG in `build/` |
| `./build.sh archive` | Release archive in `build/` |
| `./build.sh clean` | Clean build products |

Run `xcodegen generate` again whenever `project.yml` changes. The Xcode project is generated from it.

<details>
<summary><b>🔐 Permissions</b></summary>

SnapClean needs **Screen Recording** permission to capture your screen. It may also ask for **Accessibility** permission so global shortcuts work.

1. Open **System Settings → Privacy & Security → Screen & System Audio Recording**.
2. Turn on **SnapClean**.
3. Quit SnapClean and open it again.

If SnapClean still says Screen Recording is blocked, remove its entry from that list. Then add the app you just built and relaunch it.

</details>

<details>
<summary><b>✍️ Code signing</b></summary>

`project.yml` signs the app with Apple Development and a fixed team. If you build under a different Apple Developer account, change `DEVELOPMENT_TEAM`, then run `xcodegen generate` again.

Keep the signing identity the same between builds. macOS links privacy permissions to the app's signature, so ad-hoc builds can ask for Screen Recording again after every rebuild.

</details>

<details>
<summary><b>🗂️ Project layout</b></summary>

```text
SnapClean/
  Models/       AppState, screenshot and annotation models, hotkey shortcuts
  Services/     ScreenCaptureKit capture, image effects, global hotkeys
  Views/        SwiftUI windows, capture overlay, annotation editor
  Windows/      AppKit controllers for the capture overlay and the floating pin
  Protocols/    Service protocols, used to swap in test doubles
SnapCleanTests/ Unit tests
project.yml     XcodeGen project definition
build.sh        Build, test, run, archive, clean
```

</details>

<details>
<summary><b>🧪 Manual test checklist</b></summary>

- Region, window, and full-screen captures open in the editor with the right orientation and scale.
- Window capture selects app windows, not the desktop.
- Blur and pixelate show up in the saved and copied image.
- Save writes to `~/Downloads` and adds the shot to History.
- Pin floats above other apps and closes cleanly.
- History can open, copy, copy the path, show in Finder, and delete. Deleting moves the file to the Trash.
- A custom shortcut works globally, and the old shortcut stops working.
- The permissions screen recovers after you grant access in System Settings.

</details>

## 📦 Releasing

Push a version tag (`git tag v1.0.0 && git push origin v1.0.0`) and GitHub Actions builds, notarizes, and publishes the DMG. [docs/RELEASE.md](docs/RELEASE.md) covers the one-time signing setup.

## 📄 License

SnapClean is released under the [MIT License](LICENSE).
