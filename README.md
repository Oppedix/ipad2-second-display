# iPad 2 as a second display for your Mac

Turn an old iPad 2 into a real extra monitor for your Mac, over its USB cable or your Wi-Fi. No jailbreak, nothing to buy, and no app to install on the iPad.

![The Mac window in three states: connect the iPad, tap “Mac” on the iPad, connected over Wi-Fi](docs/window.png)

- **A real display.** macOS sees an extra monitor: drag windows onto it, arrange it in System Settings, give it its own wallpaper.
- **Touch works.** Tap, drag, scroll and swipe between desktops from the iPad.
- **Cable or Wi-Fi.** Start on the cable, switch to Wi-Fi, unplug, and use your Mac from the sofa.
- **A home screen for your favourite apps.** Over Wi-Fi the iPad shows a few big icons. Tap one and it fills the screen. Type with the iPad's own keyboard.
- **Sound in sync.** Over Wi-Fi, sound can play on the iPad, matched to the picture.
- **Works offline.** On the cable, nothing touches your network.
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

### Without the cable

1. Put the iPad on the same Wi-Fi network as the Mac.
2. With the cable still in, choose **Wi-Fi** in the Mac window.
3. When it says **Connected over Wi-Fi**, unplug.

The iPad shows its home screen. The small tab on its right edge has two buttons: **Home** and **Keyboard**. **Back** joins them whenever the app you're using has somewhere to go back to. Drag the tab up or down if it's in the way.

With the keyboard open, a row above it adds the keys the iPad doesn't have: Esc, Tab, arrows, Copy, Paste and Undo.

At the top of the home screen:

- **Add app** puts another app on the home screen. Touch and hold an app to remove it.
- **Open windows** lists what's already open on the Mac. Tap one to bring it to the iPad.
- **Second monitor** gives you the plain desktop, just like on the cable. Windows you brought over go back to their place.

More options:

- **Sound on Wi-Fi** chooses where sound plays. For the iPad, tap its screen once to start it. If you hear nothing, check the iPad's side switch.
- **Switch to Wi-Fi when unplugged** does step 2 for you every time.
- Turn the iPad to use it upright. The display takes about 4 seconds to follow, and the last picture stays up meanwhile.

Good to know:

- Each wireless session starts from the cable, because that's how the iPad gets its secret key. If you close “Mac” on the iPad, plug it back in.
- The Mac must already be unlocked, and it stays awake and unlocked while you use it. Anyone next to it can use it too.
- When you finish over Wi-Fi, press the iPad's top button to turn off its screen.

### Touch

| On the iPad | On the Mac |
| --- | --- |
| Tap, double-tap | Click, double-click |
| Touch and hold | Right-click |
| Drag one finger | Drag |
| Slide two fingers | Scroll |
| Swipe three fingers left or right | Switch desktop |
| Swipe three fingers up or down | Open or close Mission Control |

Over Wi-Fi, one finger works like on any iPad, and a circle shows where you touched:

| On the iPad, over Wi-Fi | On the Mac |
| --- | --- |
| Slide one finger | Scroll |
| Hold until the circle grows, then slide | Drag |
| Hold until the circle grows, then let go | Right-click |

## If something goes wrong

- **The iPad isn't found.** Press its Home button to wake it and check the cable.
- **Nothing happens after tapping “Mac”.** Check that Web Inspector is on.
- **The display doesn't connect by itself.** Open Control Center › Screen Mirroring and choose “iPad 2”.
- **“The iPad isn't answering over Wi-Fi.”** Check that both are on the same network, and that it isn't a guest network. If the Mac's firewall is on, allow incoming connections for “iPad 2”.
- **Wi-Fi is jerky.** It's almost always the signal. Move closer to the router, or connect the Mac to it with a network cable.
- **The iPad shows a completely black desktop.** macOS sometimes leaves a new desktop unpainted. Close the app and open it again.
- **Touch stops working after you rebuild the app.** macOS ties the permission to the app's signature. Remove “iPad 2” from Accessibility and add it again.

To remove everything, delete the app from the Mac, then on the iPad delete the profile “Mac display” in Settings › General › Profiles.

## How it works

The app runs an AirPlay receiver that only this Mac can reach, so macOS treats it as an extended display. It decodes the video, works out what changed or scrolled, and sends just those parts to the iPad. They travel through Safari's Web Inspector, which iOS already offers over USB. Touches come back the same way.

iOS 9 blocks Web Inspector over Wi-Fi. So the Mac uses the cable to hand the page two random keys, new each time and never saved, and the page opens its own connection back to the Mac. Every message is encrypted (AES-256) and signed (HMAC-SHA-256), so other devices on the network can't read it, change it, repeat it or connect. The Mac only accepts these connections while Wi-Fi is in use or automatic switching is on.

macOS stamps every picture and every piece of sound with the same clock. Over Wi-Fi the app plays both at the same short delay after their stamp (0.4 seconds, up to 0.8 if your network needs it), which hides normal pauses and keeps them together. Pictures stop waiting as soon as you touch the iPad, so touch stays quick.

On the cable, expect about 35–40 updates per second when scrolling and about 30 with full-screen video. Over Wi-Fi, video ran at 20–26 with a weak signal, with short dips. On the cable, sound always stays on the Mac.

It relies on private, undocumented parts of macOS and iOS, so a system update can break it.

`make check` runs the tests. The touch and Wi-Fi tests need Node.js 22 or later; they are skipped if you don't have it. The code is one file, [`ipad2.m`](ipad2.m), with comments in Italian. The app itself speaks English and Italian.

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
