# What else to learn from similar apps

Looked at on 25 December 2026, after [Sill](https://github.com/Saffsanity/sill). This is a reading of each
project's README, not of its code, and none of them was run.

## Ideas not built

| Idea | Seen in | Note |
|---|---|---|
| The helper updates itself | [Sill](https://github.com/Saffsanity/sill), [Snug](https://github.com/zephyr4123/snug), [Side Screen](https://github.com/tranvuongquocdat/SideScreen) | Strongest candidate: Clacks Helper has no updater |
| Launch any Mac app, with search | Snug, [VeynDesk](https://github.com/AAgg08/VeynDesk), Sill | Clacks lists only open apps |
| Touch or trackpad chosen by whether a keyboard is attached | Snug | Small |
| Say that macOS hides notifications while the screen is captured, and where to change it | [OpenDisplay](https://github.com/peetzweg/opendisplay) | A help line |
| Homebrew cask for the helper | Sill, Snug | Small, after a 1.1 release |
| Tight/JPEG and continuous updates on the Standard route | [RoyalVNC](https://github.com/royalapplications/royalvnc) | Only if Apple's server offers them; needs a test first |
| Text size remembered for each Mac app | Snug | Niche |
| Control of the Mac before anyone logs in | [MirageKit](https://github.com/EthanLipnik/MirageKit) | Large; Screen Sharing already covers the login window |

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
