<p align="center">
  <strong>English</strong> &nbsp;·&nbsp; <a href="README.zh-CN.md">简体中文</a>
</p>

<h1 align="center">
  <img src="Docs/Readme/cover-en.webp" width="100%" alt="Shot42 — Capture your screen. Share only what you choose. The screenshot toolbar sits below a sample boarding pass with the passenger’s name covered.">
</h1>

<p align="center">
  <strong>Capture and redact on Mac. Stitch and annotate on iPhone.</strong><br>
  Shot42 processes images and video on your device. <a href="iOS/README.md">Explore the iPhone app →</a>
</p>

<p align="center">
  <a href="https://github.com/Answer42Answer/homebrew-shot42/releases/download/v0.4.16/Shot42-0.4.16-macOS-arm64.dmg"><img src="Docs/Readme/download-en.svg" width="216" height="44" alt="Download Shot42 0.4.16 for Mac (DMG)"></a>
</p>

<p align="center">
  <a href="https://github.com/Answer42Answer/homebrew-shot42/releases/tag/v0.4.16">v0.4.16 preview &amp; release notes</a> &nbsp;·&nbsp; Apple silicon &nbsp;·&nbsp; macOS 14+ &nbsp;·&nbsp; English &amp; 简体中文
</p>

## Install on Mac

With [Homebrew](https://brew.sh/) installed, run this command in Terminal. It installs the Mac app from the [public distribution repository](https://github.com/Answer42Answer/homebrew-shot42) without a GitHub login.

```sh
brew install --cask answer42answer/shot42/shot42
# Update to the latest version via Homebrew:
brew update && brew upgrade --cask --greedy answer42answer/shot42/shot42
# If GitHub release downloads are slow or unstable, use the Aliyun OSS mirror fallback (same SHA-256 check):
HOMEBREW_SHOT42_MIRROR=oss brew update && HOMEBREW_SHOT42_MIRROR=oss brew upgrade --cask --greedy answer42answer/shot42/shot42
```

Prefer the DMG? Use the download button above, drag **Shot42** to **Applications**, then open it from there.

### Update from Shot42

1. Choose **Shot42 → Check for Updates…** from the app menu, or click the Shot42 menu bar icon and choose **Check for Updates…**.
2. When a new version is available, confirm the download. Save your work and choose to install and restart.

In **Settings → About**, turn on **Automatically check for updates daily** if you want reminders. Daily checks are off by default. You decide when to install.

**If a check stalls on 0.4.3**, install the [latest DMG](https://github.com/Answer42Answer/homebrew-shot42/releases/download/v0.4.16/Shot42-0.4.16-macOS-arm64.dmg) once. From 0.4.4, manual checks try a second address after five seconds without a response. If the check fails, the dialog shows the host and error details. On managed networks, share these with IT.

**On 0.4.2 or earlier?** Quit the old app and install 0.4.3 or later once using the DMG. Future updates are available in the app.

<details>
<summary><strong>Preferences and permissions</strong></summary>

If you’re upgrading from Safe Shot, your preferences and shortcuts carry over.

Allow screen recording when prompted. Microphone access is only needed for narration. You can open and annotate an existing image without screen recording access.

</details>

This public preview is ad hoc signed and hasn’t been notarized by Apple. macOS may block first launch or ask for permissions again after an update. [Apple’s guide to opening apps safely](https://support.apple.com/en-us/102445)

## Share a flight number without the passenger’s name

1. Press <kbd>Control</kbd> + <kbd>Shift</kbd> + <kbd>4</kbd>. Click a highlighted window or drag to select an area.
2. Adjust the edges, then press <kbd>M</kbd> and draw over the entire name. Leave a little extra space on each side.
3. Press <kbd>Return</kbd> to copy the finished image or <kbd>⌘S</kbd> to save a PNG.

<p align="center">
  <img src="Docs/Readme/textures.png" width="740" alt="Five opaque patterns rendered by Shot42 using the light violet palette"><br>
  <sub>Pixel &nbsp; · &nbsp; Frost &nbsp; · &nbsp; Solid &nbsp; · &nbsp; Grain &nbsp; · &nbsp; Stripes</sub>
</p>

All five styles replace the covered pixels in the exported image. Check the rest of the screenshot for repeated details, barcodes and other clues before sharing.

## Keep a reference in view

- Click the **pin** to keep a screenshot above other windows. Move it, zoom in or click the pencil to add arrows and numbered steps. Pin it again to update it in place.
- Press <kbd>⌃⇧6</kbd> for a **scrolling screenshot**. Select the text column and scroll down slowly. Press <kbd>Return</kbd> to finish or <kbd>Esc</kbd> to cancel.

For sensitive documents, turn off auto-copy under **Settings → Screenshots** (设置 → 截图) before scrolling. Otherwise, the stitched image can reach your clipboard before you redact it.

## Record and edit a walkthrough

Choose an area <kbd>⌃⇧7</kbd>, a window <kbd>⌃⇧8</kbd> or a display <kbd>⌃⇧9</kbd>. Set a countdown and choose microphone and system audio independently. Stop from the floating toolbar to open the editor.

<p align="center">
  <img src="Docs/Readme/studio.webp" width="760" alt="Shot42 editor with a masked passenger name and a clip selected from 1.2 to 7.6 seconds on the timeline">
</p>

Drag the timeline handles to keep a section or cut it out. Mute a track, cover a fixed detail or track a name as it scrolls. Orange bars mark sections that need review. Export an MP4 and play it back with sound before sharing.

Customize shortcuts in **Settings → Shortcuts** (设置 → 快捷键).

## Shot42 for iPhone

Swipe across photos to select them. Choose **Auto stitch** to remove overlap, or arrange photos vertically or horizontally and drag either side of a seam to fine-tune it. Draw over private details, type on the image or add a watermark before sharing.

The iPhone app and Photos share extension are available as an [Xcode project](iOS/Shot42.xcodeproj) for iOS 17 and later. See the [iPhone guide and build instructions](iOS/README.md).

---

<p align="center">
  <a href="Docs/Guide.zh-CN.md">User guide (中文)</a> &nbsp;·&nbsp; <a href="Docs/Development.md">Development (中文)</a> &nbsp;·&nbsp; <a href="https://github.com/Answer42Answer/homebrew-shot42/releases">Releases</a><br>
  <sub>Made by Answer42</sub>
</p>
