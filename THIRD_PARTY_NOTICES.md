# Third-party notices

Eddeh has no third-party code or packages. It contains or uses the
following material from others.

## EFF large wordlist

`Sources/Eddeh/Tools/Password/PasswordWords.swift` holds the EFF large
wordlist for passphrases, by Joseph Bonneau for the Electronic Frontier
Foundation (https://www.eff.org/dice), licensed under the Creative Commons
Attribution 3.0 United States license
(https://creativecommons.org/licenses/by/3.0/us/).

Changed for Eddeh: 30 words are left out (brand names, words with a hyphen
and a few unkind words), leaving 7,746 words. Nothing is added.

## Fonts on the website

The pages in `site/` link IBM Plex Sans, IBM Plex Serif, IBM Plex Mono and
Caveat from Google Fonts. They are not included in this repository. All
four are licensed under the SIL Open Font License 1.1.

## Protocols and formats

- **LocalSend protocol.** Send files speaks version 2 of the LocalSend
  protocol (https://github.com/localsend/protocol) with its own code. No
  LocalSend code is included.
- **CSS named colors.** The color picker names colors after the CSS Color
  Module's named colors.

## Projects read for ideas, no code taken

These projects were studied for how they approach a problem. None of
their code is in Eddeh: Ice and Thaw (menu bar icons), m1ddc,
MonitorControl and Lunar (external display brightness), smartmontools (SSD
health), Mole (disk cleanup), yt-dlp's documentation (video download;
Eddeh runs the yt-dlp program, it doesn't include it).

## Programs Eddeh can download

The Download tool can fetch yt-dlp, FFmpeg and Deno into the user's
Library folder when the person asks. They are not part of this
repository or the app, and each comes with its own license.
