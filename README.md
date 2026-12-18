<p align="center">
  <strong>English</strong> &nbsp;·&nbsp; <a href="README.zh-CN.md">简体中文</a>
</p>

<h1 align="center">
  <img src="Docs/Readme/cover-en.webp" width="100%" alt="Shot42 — Capture your screen. Share only what you choose. The screenshot toolbar sits below a sample boarding pass with the passenger’s name covered.">
</h1>

<p align="center">
  <strong>Native Mac screenshots and screen recordings, with redaction built in.</strong><br>
  Capture a long page, pin a reference or trim a demo. Shot42 processes your images and video on your Mac.
</p>

<p align="center">
  <a href="https://github.com/Answer42Answer/Shot42/releases/download/v0.4.2/Shot42-0.4.2-macOS-arm64.dmg"><img src="Docs/Readme/download-en.svg" width="216" height="44" alt="Download Shot42 0.4.2 for Mac (DMG)"></a>
</p>

<p align="center">
  <a href="https://github.com/Answer42Answer/Shot42/releases/tag/v0.4.2">v0.4.2 preview &amp; release notes</a> &nbsp;·&nbsp; Apple silicon &nbsp;·&nbsp; macOS 14+ &nbsp;·&nbsp; Chinese interface
</p>

<details>
<summary><strong>Installation and permissions</strong></summary>

Sign in to GitHub with access to this private repository. If you’re upgrading from Safe Shot, quit it first. Open the DMG, drag **Shot42** to **Applications** and launch it from there. Your preferences and shortcuts carry over.

Allow screen recording when prompted. Microphone access is only needed for narration. You can open and annotate an existing image without screen recording access.

</details>

This preview is signed with Apple Development and hasn’t been notarized. macOS may block it on first launch. [Apple’s guide to opening apps safely](https://support.apple.com/en-us/102445)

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

---

<p align="center">
  <a href="Docs/Guide.zh-CN.md">User guide (中文)</a> &nbsp;·&nbsp; <a href="Docs/Development.md">Development (中文)</a> &nbsp;·&nbsp; <a href="https://github.com/Answer42Answer/Shot42/releases">Releases</a><br>
  <sub>Made by Answer42</sub>
</p>
