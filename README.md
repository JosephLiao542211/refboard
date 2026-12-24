<p align="center"><img src="windows/icon.png" width="112" alt=""></p>
<h1 align="center">RefBoard</h1>
<p align="center">A fast, minimal reference board for artists and designers.<br>Drop in images, arrange them, and keep them beside your work.</p>

<p align="center">
  <a href="https://github.com/JosephLiao542211/refboard/releases/latest/download/RefBoard-macOS.dmg"><b>Download for Mac</b></a> &nbsp;·&nbsp;
  <a href="https://github.com/JosephLiao542211/refboard/releases/latest/download/RefBoard-Windows-Setup.exe"><b>Download for Windows</b></a>
</p>

[![Demo: dropping in images, zooming, moving, flipping, arranging and saving a board](docs/demo.gif)](docs/demo.mp4)

<p align="center"><a href="docs/demo.mp4">Watch the demo in full quality</a></p>

## Install

RefBoard runs entirely on your own computer. There is no account, no server and nothing to host. It only goes online to fetch an image when you drop or paste a web link.

### Mac

Needs macOS 13 or later, on Apple silicon or Intel.

1. Download [RefBoard-macOS.dmg](https://github.com/JosephLiao542211/refboard/releases/latest/download/RefBoard-macOS.dmg) and open it.
2. Drag **RefBoard** onto **Applications**.
3. Open RefBoard. The first time, macOS will say it can't verify the app. Click **Done**, go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

### Windows

Needs 64-bit Windows 10 or 11.

1. Download [RefBoard-Windows-Setup.exe](https://github.com/JosephLiao542211/refboard/releases/latest/download/RefBoard-Windows-Setup.exe) and run it. It doesn't need administrator rights.
2. If Windows shows "Windows protected your PC", click **More info**, then **Run anyway**.

Don't want to install anything? [RefBoard-Windows-Portable.exe](https://github.com/JosephLiao542211/refboard/releases/latest/download/RefBoard-Windows-Portable.exe) runs on its own.

> **Why the warnings?** Apple and Microsoft show them for apps without a paid developer certificate, and RefBoard doesn't have one. Every download is built from this repository by [GitHub Actions](.github/workflows/build.yml), and each release lists checksums. You can also [build it yourself](#build-it-yourself).

## What it does

- **Takes images from anywhere.** Drop files, folders, or pictures straight from a web page, or paste them. For Pinterest and X it fetches the full-size original.
- **Stays out of the way.** Keep it on top of other windows, make it see-through, or snap it to half the screen.
- **Helps you study.** Flip an image to check a drawing, or turn it gray to check values. Your original files are never changed.
- **Saves as you go.** Once a board has a file, changes save themselves.
- **Works with AI assistants.** A saved board is a plain folder with a readable summary, so you can hand it to an assistant and talk about "image 4". You can also export a PDF.

| Mac | Windows |
|---|---|
| ![A board of paintings in RefBoard on a Mac](docs/mac-board.jpg) | ![RefBoard zoomed in on a board of paintings, on a Windows desktop](docs/windows-board.jpg) |

## Shortcuts

On Windows, press <kbd>Alt</kbd> to show the menu.

| | Mac | Windows |
|---|---|---|
| Pan | Two-finger scroll, right-drag, or Space-drag | Touchpad scroll, right-drag, or Space-drag |
| Zoom | Pinch, ⌘-scroll, or mouse wheel | Pinch, or mouse wheel |
| Zoom to an image, or to everything | Double-click it, or the background | Same |
| Select several | Shift-click, or drag a box | Same |
| Duplicate | ⌥-drag or ⌘D | Alt-drag or Ctrl+D |
| Flip / Grayscale / Arrange | H / G / A | Same |
| Fit / Actual size | F / 1 | Same |
| Always on top | T | Same |
| More / less see-through | ⌘[ / ⌘] | Ctrl+[ / Ctrl+] |
| Snap to left / right half | L / R | Same |
| Undo / Redo | ⌘Z / ⇧⌘Z | Ctrl+Z / Ctrl+Y |
| Save / Export PDF | ⌘S / ⌘E | Ctrl+S / Ctrl+E |

## Board files

A `.refb` board is a folder, and the Mac and Windows apps open the same ones:

```
My board.refb/
  overview.jpg   the whole board, with a number on every image
  README.md      a table of every image: position, size, edits, source
  board.json     the exact layout
  images/        your original images
```

<img src="docs/overview.jpg" width="560" alt="A board overview with a numbered label on each image">

On a Mac it looks like a single file you can double-click. On Windows it looks like a normal folder: open it with **File → Open**, or drop it onto RefBoard. To send a board to someone, zip it first.

The Windows app can't display HEIC or TIFF images. If a Mac board contains them, they show as red boxes and stay safely in the board.

## Build it yourself

**Mac**: needs the Xcode command line tools (`xcode-select --install`).

```sh
git clone https://github.com/JosephLiao542211/refboard.git
cd refboard
./build.sh --install   # builds it and copies it to ~/Applications
./build.sh --dmg       # makes build/RefBoard-macOS.dmg
```

**Windows**: needs [Node.js](https://nodejs.org) 22 or later.

```sh
git clone https://github.com/JosephLiao542211/refboard.git
cd refboard/windows
npm install
npm start          # run it
npm test           # test it
npm run dist       # make the installers in windows/dist
```

The Mac app is Swift and AppKit with no dependencies, in [`Sources`](Sources). The Windows app is Electron, in [`windows`](windows). To publish a release, push a tag such as `v0.2.0`; [the workflow](.github/workflows/build.yml) builds, tests and uploads everything.

## License

[MIT](LICENSE). The paintings in the demo and in [`docs/sample-art`](docs/sample-art) are public-domain works from [The Metropolitan Museum of Art's Open Access collection](https://www.metmuseum.org/about-the-met/policies-and-documents/open-access).
