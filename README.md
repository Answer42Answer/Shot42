<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<h1 align="center">
  <img src="Resources/Shot42.iconset/icon_256x256.png" width="96" alt=""><br>
  Shot42
</h1>

<p align="center">
  <strong>Capture your screen. Share only what you choose.</strong><br>
  A native Mac app by Answer42 for screenshots, screen recordings and on-device redaction.
</p>

<p align="center">
  <strong><a href="https://github.com/Answer42Answer/SafeShot/releases/download/v0.4.1/Safe-Shot-0.4.1-macOS-arm64.dmg">Download Safe Shot v0.4.1 for Mac (DMG)</a></strong> ·
  <a href="https://github.com/Answer42Answer/SafeShot/releases/tag/v0.4.1">Release notes</a><br>
  Apple silicon · macOS 14 or later · Chinese interface
</p>

<p align="center">
  <img src="Docs/Screenshots/Appearance/selection-mask.png" width="760" alt="A sample boarding pass in Shot42. The passenger’s name is covered, flight NW 042 is visible and the barcode is outside the selection."><br>
  <em>Share the flight number, hide the name and leave the barcode out of the shot.</em>
</p>

## Get started

The v0.4.1 preview still uses Shot42’s previous name, **Safe Shot**. To download it, sign in with a GitHub account that has access to this private repository.

Open the DMG, drag **Safe Shot** to **Applications** and launch it from there. Allow screen recording when prompted.

This build hasn’t been notarized by Apple. If macOS blocks it, see [Apple’s guide to opening apps safely](https://support.apple.com/en-us/102445).

## Take your first screenshot

1. Press <kbd>Control</kbd> + <kbd>Shift</kbd> + <kbd>4</kbd>. Click a highlighted window or drag to select an area.
2. Move or resize the selection. Press <kbd>M</kbd> and drag over the whole name, leaving a little space around it.
3. Press <kbd>Return</kbd> to copy the finished image or <kbd>⌘</kbd> + <kbd>S</kbd> to save a PNG.

Shot42 replaces the covered pixels with an opaque pattern on your Mac. Check for repeated details elsewhere in the image before sharing.

## More ways to capture

| What you want to do | How to do it |
| --- | --- |
| Capture a long article | Press <kbd>⌃⇧6</kbd>, select the article text and scroll down slowly. Press <kbd>Return</kbd> to finish. |
| Keep a reference on screen | Click the pin, then move or zoom the image. Click the pencil to add arrows, labels or numbered steps. |
| Record a walkthrough | Choose an area <kbd>⌃⇧7</kbd>, a window <kbd>⌃⇧8</kbd> or a display <kbd>⌃⇧9</kbd>. Set a countdown and choose whether to include microphone and system audio. |

Customize these shortcuts in **Settings → Shortcuts** (设置 → 快捷键).

**Capturing a sensitive document?** Turn off auto-copy in **Settings → Screenshots** (设置 → 截图) first. Otherwise the stitched image can reach your clipboard before you redact it.

## Edit a recording

Stop recording from the floating toolbar to open the editor. Cut out a pause, mute a track or use a tracking mask to cover a name as it scrolls across the screen. Choose a fixed mask for details that stay in place.

Orange bars on the timeline mark sections where tracking needs a second look. Review those sections, export an MP4 and play it back with sound before sharing.

<details>
<summary>See the recording editor</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/Screenshots/Appearance/studio-dark.png">
    <img src="Docs/Screenshots/Appearance/studio-small.png" width="760" alt="Shot42 recording editor showing a masked boarding pass, playback controls and the trimming timeline.">
  </picture>
</p>

</details>

---

[User guide (中文)](Docs/Guide.zh-CN.md) · [Development (中文)](Docs/Development.md) · [All releases](https://github.com/Answer42Answer/SafeShot/releases)
