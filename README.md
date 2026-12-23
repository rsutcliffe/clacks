# Farside

See and control your Mac from an iPad or iPhone. Designed for the iPad first.

![A Mac desktop filling an iPad screen, with the control bar on the right](docs/viewer.png)

## Two ways to connect

| | Standard | Fast |
|---|---|---|
| The Mac needs | Screen Sharing, and Remote Login for the secure tunnel | Farside Helper |
| Picture | Lossless, updated where it changes | Hardware HEVC video, up to 60 frames a second |
| Encryption | SSH tunnel. It can be turned off, with a clear warning. | Always, with a key made when you pair |
| Clipboard | Text, over the tunnel | Text, both ways |
| At the Mac's login window | Yes | No, so Farside uses Standard |

Farside uses Fast when the helper is paired and reachable, and Standard otherwise. If Standard would not be encrypted on a paired Mac, it asks you first. The control bar shows which one is in use.

## What it does

- **Magic Keyboard, mouse and trackpad.** The Mac's own pointer replaces the iPad's. Right-click, scrolling and Command shortcuts go to the Mac. iPadOS keeps a few for itself, such as Command-Tab, so those have buttons.
- **Touch.** Tap to click, tap with two fingers to right-click, hold to drag, slide to scroll, pinch to zoom. Apple Pencil is a precise pointer.
- **Screen size.** Make everything on the Mac larger, with the size that best suits your device suggested first. Farside remembers it, and the Mac goes back to its own size when you leave. Needs the secure tunnel or the helper.
- **Several Macs.** The control bar shows which Mac you are looking at. Tap its name to switch.
- **Scrolling** glides after a flick and keeps up with your finger. Its speed is in Settings.
- **Trackpad mode.** Slide anywhere to move the pointer. This is how iPhone starts.
- **Key row.** Command, Option, Control and Shift apply to the next key. Tap again to keep one held.
- **Reconnects by itself** after a network drop or a trip to another app.
- **Private.** Passwords and keys stay in the Keychain on the device. There is no account, no analytics and no server. A Mac whose SSH identity has changed is blocked until you decide.

## Set up the Mac

1. Open System Settings, General, Sharing.
2. Turn on **Screen Sharing**, and **Remote Login** for the secure tunnel.
3. In Farside, add the Mac with your account's short name and password.

For Fast, run Farside Helper on the Mac and allow Screen Recording and Accessibility when it asks. Choose Pair a Device in its menu, then Pair with Helper in Farside, and check that both show the same six digits.

Fast is the one to use for games, video and pages full of pictures. Over Standard, pictures that fill a large screen cannot scroll smoothly. A smaller screen size and **Less data** both help.

To make a copy of the helper for another Mac:

```bash
xcodebuild -project Farside.xcodeproj -scheme "Farside Helper" -configuration Release -derivedDataPath build -destination 'generic/platform=macOS'
ditto -c -k --keepParent "build/Build/Products/Release/Farside Helper.app" "build/Farside Helper.zip"
```

It is not notarised, so macOS may block it the first time. Open System Settings, Privacy & Security, and choose **Open Anyway**.

## Build it

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The app runs on iOS and iPadOS 26, and the helper on macOS 15.

```bash
echo "DEVELOPMENT_TEAM = YOURTEAMID" > Local.xcconfig
xcodegen generate
open Farside.xcodeproj
```

The **Farside** scheme is the app. The **Farside Helper** scheme is the menu bar app.

## Try it without a Mac to control

FakeMac is a pretend Mac that draws its own desktop and logs everything it receives. It listens on this computer only, unless you add `--lan`.

```bash
cd Packages/FarsideKit
swift run fakemac --fast
```

Connect to `127.0.0.1` port 5999 from the simulator, with the secure tunnel off. The user name and password are both `test`.

## Test it

```bash
cd Packages/FarsideKit
swift test
swift test -c release -Xswiftc -enable-testing --filter SpeedTests
```

The SSH tests start a private copy of `sshd` on the loopback address and stop it again. The app's own tests run from the Farside scheme. Stop FakeMac first, because they use the same ports.

Measured on an Apple silicon Mac with a 3456 x 2234 desktop, over the loopback address:

| | |
|---|---|
| Standard: connect to first full picture | 0.2 s |
| Standard: key press to changed picture | 26 ms |
| Standard: a full page of artwork scrolling, 2560 x 1600, on a simulated 60 MB/s link | 3 frames a second, or 7 with Less data |
| The same at 1280 x 800 | 15 frames a second, or 28 with Less data |
| Fast: frame rate | 55 to 60 a second |
| Fast: capture to arrival confirmed | about 20 ms |

Wi-Fi adds its own delay to these.

## How it is laid out

| Path | Holds |
|---|---|
| `App/` | The iPad and iPhone app |
| `Helper/` | The Mac menu bar app |
| `Packages/FarsideKit/Sources/RFB` | The VNC protocol |
| `Packages/FarsideKit/Sources/Tunnel` | The SSH tunnel |
| `Packages/FarsideKit/Sources/FastLink` | Pairing, encryption and video |
| `Packages/FarsideKit/Sources/FakeMac` | The pretend Mac |

## Not included

Sound, file transfer, waking a sleeping Mac, using the iPad as an extra display, and external monitors. Farside is tested against Macs' protocol only, not Windows or Linux servers.

## Licence

MIT. See [LICENSE](LICENSE). Farside uses Apple's SwiftNIO, SwiftNIO SSH and SwiftNIO Transport Services under the Apache License 2.0.
