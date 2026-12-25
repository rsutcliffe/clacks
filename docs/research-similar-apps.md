# What else to learn from similar apps

Looked at on 25 December 2026, after [Sill](https://github.com/Saffsanity/sill). This is a reading of each
project's README, not of its code, and none of them was run.

## Ideas taken up

| Idea | Seen in | What happened |
|---|---|---|
| The helper updates itself | [Sill](https://github.com/Saffsanity/sill), [Snug](https://github.com/zephyr4123/snug), [Side Screen](https://github.com/tranvuongquocdat/SideScreen) | Built |
| Launch any Mac app, with search | Snug, [VeynDesk](https://github.com/AAgg08/VeynDesk), Sill | Built |
| Touch or trackpad chosen by whether a keyboard is attached | Snug | Built |
| Say that macOS may hold back notifications while the screen is captured | [OpenDisplay](https://github.com/peetzweg/opendisplay) | Built |
| Homebrew cask for the helper | Sill, Snug | Built: [homebrew-clacks](https://github.com/rsutcliffe/homebrew-clacks) |
| Screen size remembered for each Mac app | Snug | Built, off by default |
| Tight and continuous updates on the Standard route | [RoyalVNC](https://github.com/royalapplications/royalvnc) | Not built. Tested on 25 December 2026 against a Mac mini M4: offered both, Screen Sharing sent plain pictures (encoding 0), with no continuous updates or fences. Probe: `swift run -c release --package-path Packages/FarsideKit rfbprobe <address> <account>` |
| Control of the Mac before anyone logs in | [MirageKit](https://github.com/EthanLipnik/MirageKit) | Dropped on 25 December 2026, untested. Screen Sharing already reaches the login window, so the only gain was speed there, and testing it needed an administrator password and a log-out |

Moonlight, Apollo, Weylus and Mirador had nothing further worth taking.

OpenDisplay, Side Screen, Moonlight and Apollo are GPL, and MirageKit's licence forbids competing use, so
only ideas may be taken from them, never code.

## Tried and dropped: capping bursts of video data

The idea was to set the encoder's `DataRateLimits` to 1.5 times the average over one second. Tested on this
Mac's hardware encoder with 2560 by 1440 text-like pages that scroll and change every 45 frames:

| Target | Cap | Largest frame | Largest quarter second | Picture error (RMS, lower is better) |
|---|---|---|---|---|
| 15 Mbps | off | 1151 kB | 1591 kB | 4 to 8 |
| 15 Mbps | on | 1351 kB | 1619 kB | 6 to 10 |
| 40 Mbps | off | 2209 kB | 3210 kB | 1 |
| 40 Mbps | on | 2284 kB | 3084 kB | 2 |

The bursts did not get smaller and the picture got worse, so it was not added.
