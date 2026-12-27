# iPad 2 as a second display for your Mac

Turn an old iPad 2 into a real extra monitor for your Mac, over its USB cable. No jailbreak, nothing to buy, and no app to install on the iPad.

![The Mac window in three states: connect the iPad, tap “Mac” on the iPad, connected](docs/window.png)

- **A real display.** macOS sees an extra monitor: drag windows onto it, arrange it in System Settings, give it its own wallpaper.
- **Touch works.** Tap, drag, scroll and swipe between desktops from the iPad.
- **Works offline.** Everything goes through the cable.
- **No “your screen is being shared” warning.** Nothing records your screen, so the app doesn't need that permission.

## What you need

- An **iPad 2** on iOS 9 with its 30-pin USB cable.
- A **Mac** with [Homebrew](https://brew.sh) and Apple's command line tools (`xcode-select --install`).

Tested on an iPad 2 (3G) with iOS 9.3.5 and an Apple silicon Mac with macOS 27. The first iPad mini should also be recognised, but neither it nor other macOS versions have been tested.

## Setup (once)

**1. Build the app**

```bash
brew install openssl@3 libplist
git clone https://github.com/Oppedix/ipad2-second-display.git
cd ipad2-second-display
make install
```

This puts **iPad 2** in your Applications folder.

**2. Prepare the iPad**

- Settings › Safari › Advanced › turn on **Web Inspector**
- Settings › General › Auto-Lock › **Never**

**3. Connect them**

1. Plug in the cable and open **iPad 2** on the Mac. If the iPad asks, tap **Trust**.
2. In the Mac window click **Add the Icon…**, then tap **Install** on the iPad. This adds one icon, “Mac”, to the Home screen.
3. macOS asks for **Accessibility** permission. Turn on “iPad 2”: it's what lets touch control the Mac and connects the display for you.

## Use

1. Open **iPad 2** on the Mac.
2. Tap **Mac** on the iPad.

Close the Mac window to stop. The display goes away and the iPad goes to sleep.

| On the iPad | On the Mac |
| --- | --- |
| Tap, double-tap | Click, double-click |
| Touch and hold | Right-click |
| Drag one finger | Drag |
| Slide two fingers | Scroll |
| Swipe three fingers left or right | Switch desktop |
| Swipe three fingers up or down | Open or close Mission Control |

## If something goes wrong

- **The iPad isn't found.** Press its Home button to wake it and check the cable.
- **Nothing happens after tapping “Mac”.** Check that Web Inspector is on.
- **The display doesn't connect by itself.** Open Control Center › Screen Mirroring and choose “iPad 2”.
- **The iPad shows a completely black desktop.** macOS sometimes leaves a new desktop unpainted. Close the app and open it again.
- **Touch stops working after you rebuild the app.** macOS ties the permission to the app's signature. Remove “iPad 2” from Accessibility and add it again.

To remove everything, delete the app from the Mac, then on the iPad delete the profile “Mac display” in Settings › General › Profiles.

## How it works

```
macOS ──AirPlay──▶ iPad 2.app ──JPEG tiles over USB──▶ Safari page on the iPad
  ▲                    │
  └── mouse, keys ─────┘◀──────────── touches ─────────────┘
```

The app runs an AirPlay receiver that only this Mac can reach, so macOS treats it as an extended display. It decodes the video, works out what changed or scrolled, and sends just those parts to the iPad. They travel through Safari's Web Inspector, which iOS already offers over USB. Touches come back the same way.

Expect about 35–40 updates per second when scrolling and about 30 with full-screen video. No sound is sent to the iPad.

It relies on private, undocumented parts of macOS and iOS, so a system update can break it.

`make check` runs the tests. The touch test needs Node.js; it is skipped if you don't have it. The code is one file, [`ipad2.m`](ipad2.m), with comments in Italian. The app itself speaks English and Italian.

## Credits

The AirPlay receiver in [`uxplay/`](uxplay) comes from **[UxPlay](https://github.com/FDH2/UxPlay)** 1.74, with [small changes](uxplay/CHANGES.md). This project would not exist without it, or without the work it builds on:

- [RPiPlay](https://github.com/FD-/RPiPlay) by Florian Draschbacher, and the original UxPlay by [antimof](https://github.com/antimof/UxPlay) (GPL-3.0)
- [ShairPlay](https://github.com/juhovh/shairplay) by Juho Vähä-Herttua, and AirplayServer by dsafa22 (LGPL-2.1+)
- [PlayFair](https://github.com/EstebanKubata/playfair) by EstebanKubata (GPL-3.0)
- mDNS responder by kgbook (LGPL-2.1+)
- [llhttp](https://github.com/nodejs/llhttp) by Fedor Indutny and contributors, and [csrp](https://github.com/cocagne/csrp) by Tom Cocagne (MIT)

The app also links [OpenSSL](https://www.openssl.org) (Apache-2.0) and [libplist](https://github.com/libimobiledevice/libplist) (LGPL-2.1+).

## License

[GPL-3.0](LICENSE), as UxPlay requires. There is no warranty.

As UxPlay's authors note, the legal status of the third-party FairPlay library is unclear; check your local laws. This project isn't affiliated with Apple. Mac, iPad, AirPlay and Safari are trademarks of Apple Inc.
