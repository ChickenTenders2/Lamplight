# Lamplight

A lamplit turntable for your Mac desktop. It plays along with Spotify: the record spins, the tonearm follows the song, and the wall glows in the colours of the album.

![Lamplight showing a turntable, an album sleeve, a lamp and leaf shadows on the wall](docs/lamplight.jpg)

## What it does

- **Live wallpaper**, or full screen with playback controls
- **Album art** on the sleeve and record label, with your last few albums piled on the desk
- **Timed lyrics** on the wall, when the song has them
- **Leaf shadows** that sway while music plays, or a plain wall if you prefer
- **Easy on the battery**: it stops drawing when windows cover it (even if the menu bar strip still shows) or the music is paused, and has a Battery Saver mode

![Lyrics on the wall with a blue album glow](docs/lyrics.jpg)

## Install

You need macOS 14 or later, the Spotify desktop app, and Apple's command line tools (`xcode-select --install`).

```bash
./build.sh
open Lamplight.app
```

macOS will ask whether Lamplight can control Spotify. Click Allow, so it can read the current song and send play, pause and skip.

Everything is in the **lamp icon in your menu bar**: lyrics, background, display, Battery Saver and Quit.

## Privacy

There is no account, login or tracking. To find lyrics, Lamplight sends the song's title, artist, album and length to [LRCLIB](https://lrclib.net). Turn off **Show Lyrics** to stop that. Album covers are downloaded from the address Spotify provides. Your recent covers are saved only on your Mac.

## Shoutout

Lamplight was inspired by [**Vinyl for Mac**](https://www.vinylformac.com/) by Shiv Shanmugam, which had the original idea of a turntable living on your desktop. If you like this, go and check it out.

Lamplight is a separate, unofficial project. It isn't affiliated with Vinyl for Mac or Spotify.

Lyrics come from [LRCLIB](https://lrclib.net).

## Licence

[MIT](LICENSE). You can use, change and share Lamplight, as long as you keep the copyright notice.
