# Clacks

See and control your Mac from an iPad or iPhone. Designed for the iPad first.

![A Mac desktop filling an iPad screen, with the control bar on the right](docs/viewer.png)

## Two ways to connect

| | Standard | Fast |
|---|---|---|
| The Mac needs | Screen Sharing, and Remote Login for the secure tunnel | Clacks Helper |
| Picture | Lossless, updated where it changes | Hardware HEVC video, up to 120 frames a second |
| Encryption | SSH tunnel. It can be turned off, with a clear warning. | Always, with a key made when you pair |
| Clipboard | Text, over the tunnel | Text, pictures and links, both ways |
| At the Mac's login window | Yes | No, so Clacks uses Standard |

Clacks uses Fast when the helper is paired and reachable, and Standard otherwise. If Standard would not be encrypted on a paired Mac, it asks you first. The control bar shows which one is in use.

## What it does

- **Magic Keyboard, mouse and trackpad.** The Mac's own pointer replaces the iPad's. Right-click, scrolling and Command shortcuts go to the Mac. iPadOS keeps a few for itself, such as Command-Tab, so those have buttons.
- **Touch or trackpad.** Trackpad on a phone or with a keyboard attached, touch otherwise, until you choose.
- **Touch.** Tap to click, tap with two fingers to right-click, hold to drag, slide to scroll, pinch to zoom. Apple Pencil is a precise pointer.
- **Screen size.** Make everything on the Mac larger, with the size that best suits your device suggested first. Clacks remembers it, and the Mac goes back to its own size when you leave. Settings can keep a size for each Mac app (with the helper). Needs the secure tunnel or the helper. Clacks checks that the picture really changed, and tells you when another full-screen app is covering the Mac's screen.
- **Speed on show.** Turn on Show connection stats for a Mac (or tap its name on the control bar) for frames a second, data received, reply time, how long a frame takes from the Mac's capture to your screen, and how many frames are skipped or late. Smooth motion (in Settings) holds one frame back to even out movement. When Standard stays slow, Clacks turns on Less data and offers to install the helper.
- **Sound** from the Mac, with a mute button, through the helper.
- **Wakes a sleeping Mac.** The signal goes from your device and from your other Macs that are awake. It needs Wake for network access on, one earlier visit, and the same network. It cannot wake a Mac that is shut down or a laptop with its lid closed.
- **A screen shaped like your iPad** (helper option, off to start): no black bars, and it works on a Mac with no monitor. A second option blacks out the Mac's own screen while you view it. The first uses a part of macOS that Apple does not publish, so a macOS update could break it; on each macOS beta, run `"Clacks Helper.app/Contents/MacOS/Clacks Helper" --check-display` to find out.
- **Sharp text and smooth movement.** With the helper, every pixel keeps its own colour, the Mac's wider colours (and, as a helper option, high dynamic range) come through, and an iPad with a 120 Hz screen gets up to 120 frames a second.
- **Fast as soon as it can be.** At a Mac's login window the helper is not running yet, so Clacks connects through Screen Sharing and moves to the helper once you have logged in.
- **Steady on a poor network.** Where it can, the helper link uses QUIC, so a lost piece of picture does not hold up the pointer or the sound. Where QUIC is blocked it connects as before.
- **Home and away.** A Mac with the helper tells the iPad its other addresses, a Tailscale one included, and Clacks uses whichever answers. There is nothing to set up.
- **Typing.** Optionally comes closer to the text box you click in (with the helper).
- **Pencil, mouse and swipes.** With the helper, Apple Pencil presses, leans and hovers as a tablet's pen does, and a mouse can be locked to the Mac for games and 3D. A three-finger swipe changes desktop or shows Mission Control, and pinching on a trackpad zooms the app on the Mac.
- **Game controllers.** A controller paired with the iPad can play as the Mac's keyboard and mouse: left stick W A S D, right stick mouse, triggers click (Apps menu).
- **Terminal.** A shell on the Mac, from its card or the control bar, over SSH (turn on Remote Login). Where the Mac has `tmux`, you come back to the same shell after leaving Clacks; a switch in Settings turns that off. It is drawn by [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).
- **SSH keys and jump hosts.** This device's SSH key is made in its security chip and never leaves it, and a Mac can be reached through a jump host.
- **Shortcuts and a widget.** "Connect to Mac" and "Wake Mac" for Shortcuts and Siri, and a Home Screen widget with your Macs.
- **Files.** Switch on Show in Files for a Mac and its home folder appears in the Files app, over SSH. A file dropped on the screen can instead go to the front Finder window, or be opened.
- **Find a file.** The Files button on a Mac's card searches the names in its home folder with the Mac's Spotlight, over SSH, and opens what you pick to share or save.
- **USB-C cable.** With the helper, an iPad plugged into the Mac connects over the cable without Personal Hotspot, when it is plugged in before you connect.
- **Vision Pro.** The same app builds natively for visionOS (`-destination 'generic/platform=visionOS'`). Where the Mac has more than one screen, its name menu can open the next one in a window of its own (needs the helper; not tried on a headset).
- **On a Mac too.** The same app builds for the Mac (`-destination 'platform=macOS,variant=Mac Catalyst'`), to view one Mac from another.
- **Microphone.** Apps on the Mac can hear you. Click Install next to Clacks Microphone in the helper (it asks for an administrator's password), tap Mic on the iPad, and choose Clacks Microphone as the Mac's microphone. It is Clacks's own driver: nothing else to download.
- **Files.** With the helper, drag a file onto the Mac's screen, or share it to Clacks from another app, and it lands in Downloads on the Mac. A file dropped on the screen can instead go to the front Finder window, or be opened.
- **Clipboard.** With the helper, pictures, links and styled text cross as well as plain text, up to 8 MB. What password managers copy stays on the Mac.
- **A bigger screen.** With a monitor plugged into the iPad, the Mac fills it and the iPad becomes its trackpad, with shortcut buttons you choose.
- **The Mac's menus.** A Menus button holds the front app's menu bar, so a command is a tap, not a hunt for a small target (with the helper).
- **Windows at a glance.** A Windows button shows a picture of each open app's front window; tap one to bring it forward. Below them, search and open any app on the Mac (with the helper).
- **Blur.** The eye on a Mac's picture hides what was on its screen, and Settings can blur them all.
- **Record.** Save the Mac's screen, and its sound, to Files under On My iPad › Clacks › Recordings (with the helper).
- **Direct wireless** (off to start): reach a paired Mac with no shared network. Turn it on in Settings and in the helper.
- **One window.** Show only the front app's window, filling the screen (with the helper).
- **The Mac's apps.** An Apps button lists what is open (with the helper) and gives Spotlight, Mission Control and desktop switching. The side bar can be tucked into a small tab.
- **More than one screen.** With the helper, a button in the side bar (or ⌘⌥ and a number) shows each of the Mac's screens in turn. One of them is Extra screen: choose it and the Mac gains a screen beside its own, shaped like your iPad, for as long as you stay on it. It uses the same unpublished part of macOS as the iPad-shaped screen, and is not offered while that option is on.
- **At a glance.** Each Mac says whether it is here and ready, with a Wake button when it is not. In Stage Manager a Mac can have a window to itself (hold its picture).
- **Several Macs.** The control bar shows which Mac you are looking at. Tap its name to switch.
- **Scrolling** glides after a flick and keeps up with your finger. Its speed is in Settings.
- **Trackpad mode.** Slide anywhere to move the pointer. This is how iPhone starts.
- **Key row.** Command, Option, Control and Shift apply to the next key. Tap again to keep one held.
- **Unlock with Face ID.** Unlock Mac types your saved password on the lock screen, and only there.
- **Your own shortcuts.** Make keyboard shortcuts in Settings and send them from the Apps menu.
- **Choose your buttons.** Put away the control bar buttons you do not use.
- **A quick look elsewhere costs nothing.** Clacks stays connected for the short while iPadOS allows after you leave it.
- **Reconnects by itself** after a network drop or a longer trip to another app.
- **Not left open.** After 15 minutes without use (your choice in Settings, or never) Clacks warns you, then locks the Mac and disconnects. Behind the Face ID cover, nothing you type reaches the Mac. A Mac shown in Files can be browsed there without that cover.
- **Private.** Passwords and keys stay in the Keychain on the device. There is no account, no analytics and no server. A Mac whose SSH identity has changed is blocked until you decide.

## Set up the Mac

1. Open System Settings, General, Sharing.
2. Turn on **Screen Sharing**, and **Remote Login** for the secure tunnel.
3. In Clacks, add the Mac with your account's short name and password.

### Fast, with the App Store copy

Download Clacks Helper from [Releases](https://github.com/rsutcliffe/clacks/releases/latest), open it on the Mac, allow Screen Recording and Accessibility, then choose Pair a Device in its menu and Pair with Helper in Clacks. Or with Homebrew:

```bash
brew install --cask rsutcliffe/clacks/clacks-helper
```

The helper tells you in its menu when there is a newer version (from 1.1).

### Fast: install the helper from the iPad (when you build Clacks yourself)

1. Connect to the Mac once over the secure tunnel.
2. Open the Mac's details in Clacks and tap **Install Helper**. It is copied over the tunnel, checked, opened and paired.
3. On the Mac, choose **Allow**. Then click the Clacks icon in the menu bar and allow **Screen Recording** and **Accessibility**.
4. Connect again.

Someone must be logged in at the Mac. The helper goes in `~/Applications` and opens at login. **Remove Helper** moves it to the Mac's Trash. If another app is filling the Mac's screen, quit it first, or you will not see the questions.

You can also pair by hand: run the helper, choose Pair a Device in its menu, then Pair with Helper in Clacks, and check that both show the same six digits.

Fast is the one to use for games, video and pages full of pictures. Over Standard, pictures that fill a large screen cannot scroll smoothly.

## Build it

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The app runs on iOS and iPadOS 26, and the helper on macOS 15.

```bash
echo "DEVELOPMENT_TEAM = YOURTEAMID" > Local.xcconfig
./Scripts/package-helper.sh   # optional: puts the helper inside the app; later builds keep it up to date
xcodegen generate
open Farside.xcodeproj
```

Xcode asks once to trust the build plugin that SwiftTerm runs. From the command line, add `-skipPackagePluginValidation` to `xcodebuild`.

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

The SSH tests start a private copy of `sshd` on the loopback address and stop it again. The app's own tests run from the Clacks scheme. Stop FakeMac first, because they use the same ports.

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

Using the iPad as an extra display. Clacks is tested against Macs' protocol only, not Windows or Linux servers.

## Licence

MIT. See [LICENSE](LICENSE). Clacks uses Apple's SwiftNIO, SwiftNIO SSH and SwiftNIO Transport Services under the Apache License 2.0, and SwiftTerm under the MIT License.
