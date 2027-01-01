# Eddeh

Eddeh is a free, open source Mac app that lives in your MacBook's notch and
menu bar: many small everyday tools behind one icon. Screenshots, clipboard
history, text from the screen, QR codes, a color picker, window snapping, voice
typing, keep awake and more. On a Mac without a notch it opens from the menu bar.

<p align="center"><img src="site/img/readme-hero.png" width="100%" alt="Eddeh's panel opening out of a MacBook's notch"></p>

The name is Levantine Arabic **عدّة** (eddeh): a kit, the set of tools a
craftsperson carries.

## What's inside

Every tool has a hotkey with ⌃⌥ (Control and Option).

### Screenshots

| Tool | Hotkey |
| --- | --- |
| Capture an area, a window or a screen, with a history of 30 days | ⌃⌥A, ⌃⌥W, ⌃⌥F, ⌃⌥H |
| Capture a whole web page, from an address or a page open in your browser | ⌃⌥U |
| Copy text from the screen, as Markdown with headings, lists and tables | ⌃⌥T |
| Record an area of the screen as a video (.mp4, with the pointer, no sound); resize or move the area while it records | ⌃⌥⇧A |
| Mark up a capture: arrows, boxes, circles, pen, text, highlight, blur, crop, keep it on screen | |
| Put a capture on a background, with padding, a shadow, round corners and a shape (16:9, 4:3, 1:1) | G in markup |
| Draw on the screen as a presenter, across every screen; marks can fade after a few seconds, and scrolling still works underneath | ⌃⌥Q |

### Text and typing

| Tool | Hotkey |
| --- | --- |
| Clipboard history | ⌃⌥V |
| Clean a copied link: take out utm_ tags, fbclid, gclid and each site's own tracking, and open redirects | ⌃⌥L |
| Copy and Translate on text selected in any app | ⌃⌥X |
| Type with your voice: hold fn, speak, let go | fn, ⌃⌥O |
| Eddeh at text boxes: a small icon beside the box you type in, with the clipboard items that fit it (emails in an email box, links in a website box), voice typing, and a strong password in password boxes | |
| Password and passphrase generator | ⌃⌥G |

### Handy tools

| Tool | Hotkey |
| --- | --- |
| Color picker with formats and names | ⌃⌥C |
| Screen ruler | ⌃⌥R |
| Read QR codes on the screen, or make one from a link, text or a Wi-Fi network | ⌃⌥J |
| Download a video, its audio or its transcript (yt-dlp) | ⌃⌥Y |
| Send files to phones and computers nearby (a QR link, or the LocalSend protocol) | ⌃⌥S |
| Convert pictures and videos: make them smaller, change their format, or turn a recording into a GIF | |

### Windows and the menu bar

| Tool | Hotkey |
| --- | --- |
| Snap windows to halves, thirds and quarters, by key or by dragging to a screen edge | ⌃⌥ arrows, ⌃⌥↩ |
| Stack an app's windows one over the other; again puts them back | ⌃⌥⌘↓ |
| Save window layouts, and put windows back when a screen reconnects | ⌃⌥1–9 |
| Hide menu bar icons, with live copies of the hidden ones | ⌃⌥D |

### Your Mac

| Tool | Hotkey |
| --- | --- |
| External monitor brightness (DDC), volume and microphone | ⌃⌥B |
| Keep the Mac awake, with timers and schedules | ⌃⌥E |
| CPU, memory, processes, battery health, SSD health | ⌃⌥M |
| Storage: what takes the space, app by app, and what is safe to clear | |
| Uninstall an app with the caches, settings and support files it left, all shown first and moved to the Trash | |
| Clean keys: lock the keyboard for a minute while you wipe it | |
| Internet speed test, with a small daily check that tells you when your speed changes | ⌃⌥K |

Everything runs on the Mac. Text and QR code recognition, speech, translation
and file conversion use Apple's on-device frameworks; nothing is uploaded.

### A look

<table>
<tr>
<td width="50%"><img src="site/img/kit/screenshot-app.webp" alt="The Screenshot tile with Area, Window, Screen, Web page and Text, over Capture History"><br><b>Screenshots</b>: an area, a window, a screen, a whole web page or its text, kept for 30 days.</td>
<td width="50%"><img src="docs/readme/markup.png" alt="A sample page marked up with an arrow, a circle, a pen line, a highlight, a box and a blur, with the markup bar under it"><br><b>Mark up</b>: arrows, boxes, circles, a pen, text, highlight and blur, then Copy.</td>
</tr>
<tr>
<td><img src="site/img/kit/clipboard-manager.webp" alt="Clipboard history with a pinned line, a link, a color, code and a file"><br><b>Clipboard history</b>: search, pin, and paste with or without formatting.</td>
<td><img src="docs/readme/windows.png" alt="The Windows panel with buttons for halves, thirds and quarters, and switches for keys, dragging and putting windows back"><br><b>Windows</b>: halves, thirds and quarters, layouts, and windows put back per set of screens.</td>
</tr>
<tr>
<td><img src="site/img/kit/send-files.webp" alt="Send files with a QR code, and the page a phone opens"><br><b>Send files</b>: a QR code any phone opens in its browser, or the LocalSend protocol.</td>
<td><img src="site/img/kit/voice-typing.webp" alt="Holding the fn key to type with your voice"><br><b>Type with your voice</b>: hold fn, speak, let go, in any app.</td>
</tr>
</table>

## Download

[Download Eddeh](https://github.com/xgaps/eddeh-app/releases/latest/download/Eddeh.dmg)
(the newest release, signed and notarized), open the DMG and drag Eddeh into
Applications. It needs macOS 13 or later on an Apple silicon Mac. Every
version is on the [Releases](https://github.com/xgaps/eddeh-app/releases) page.

## Build and run

You need macOS 13 or later and Xcode 16 or its command line tools
(`xcode-select --install`). Eddeh is a Swift package with no Xcode project
and no third-party dependencies.

```sh
git clone https://github.com/xgaps/eddeh-app.git
cd eddeh-app
./scripts/build-app.sh          # builds build/Eddeh.app
./scripts/build-app.sh --open   # also installs it to /Applications and opens it
```

`swift build` alone compiles the code, but the tools that need macOS
permissions only work from the signed app bundle the script makes.

### Signing and permissions

macOS ties permissions (Screen Recording, Accessibility, the microphone)
to the app's signature. The build script signs with the first of these it
finds, so the permissions survive rebuilds:

1. `SIGN_IDENTITY="Developer ID Application: …" ./scripts/build-app.sh`
2. An "Apple Development" certificate in your keychain.
3. A self-signed "Eddeh Local Signing" certificate, which
   `scripts/make-signing-cert.sh` makes in your login keychain the first time.
4. Ad hoc, if none of the above works (macOS will ask again after every build).

On first launch Eddeh walks you through the permissions it uses and why:
Screen Recording (captures, text from the screen, copies of hidden icons),
Accessibility (clicking and pasting for you, moving windows, the
brightness keys), the microphone and speech recognition (voice typing) and
your Desktop, Documents and Downloads folders (Storage). Each one is only
needed for the tools that use it.

## How the code is laid out

```
Package.swift            one executable target, Eddeh
Sources/Eddeh/
  App/                   entry point, menu bar icon, the panel, the notch, hotkeys, debug hooks
  Tools/                 one folder per tool; ToolCatalog.swift lists them all
  UI/                    colors, shared components, the home's tiles
Resources/               Info.plist, entitlements, app icon
scripts/                 build-app.sh, signing, the icon, the website generator, Storage's catalog
site/                    eddeh.app (static files written by scripts/make-site.py)
server/share/            a Cloudflare Worker for share links (not deployed, the tool is off)
```

To add a tool: add a `ToolID` case and a `ToolDescriptor` in
`Sources/Eddeh/Tools/ToolCatalog.swift`, handle it in `AppModel.perform`,
and put its code and views in `Sources/Eddeh/Tools/<Name>/`. Hotkeys
register from the catalog.

### Testing without clicking

`Sources/Eddeh/App/DebugHooks.swift` takes test commands as distributed
notifications. It is off unless you turn it on:

```sh
defaults write app.eddeh.mac EddehDebugHooks -bool true
```

Then post a command, for example from Swift:

```swift
DistributedNotificationCenter.default().postNotificationName(
    .init("app.eddeh.debug"), object: "popover home", userInfo: nil, deliverImmediately: true)
```

Results go to `~/Library/Logs/Eddeh-debug.log`. The file lists every command.

### The website

`site/` is written by `python3 scripts/make-site.py` from the articles in
`scripts/site_articles_*.py`. Edit those, not the HTML. Preview with
`python3 -m http.server` in `site/`.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

See [LICENSE](LICENSE). Third-party material is listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
