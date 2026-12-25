# Trial of 1.1 on a real iPad

Tried on 25 December 2026 on an iPad Air (M3), against a MacBook Pro running Clacks Helper built from the same branch.
The steps are UI tests (`AppUITests/`), so they can be run again:

```bash
./Scripts/ui-test.sh <device id>                      # against a pretend Mac
TEST_RUNNER_TRIAL_MAC="<name of a paired Mac>" xcodebuild -project Farside.xcodeproj -scheme Farside \
  -destination 'id=<device id>' -only-testing:FarsideUITests/TrialTests test
```

The second opens Calculator on that Mac, quits it again, and leaves a short recording in Files.

## Passed

| Feature | What was done | Seen |
|---|---|---|
| Menus button | Opened the front app's menus and chose Quit Calculator | Calculator quit on the Mac |
| Window pictures | Opened Windows | A picture for each open app |
| Search and open any app | Searched "calculator" and chose it | Calculator started on the Mac |
| Recording | Recorded for five seconds and stopped | "Recording saved" shown, and a 996 KB file on the iPad |
| Connection figures | Showed the card | Reply time 16 ms, delay from capture 114 ms, 22 frames shown a second |
| Blur a Mac's picture | Pressed the eye on the Computers screen, then again | Blurred, then shown |
| Touch or trackpad | Started once set to each | The bar showed the choice |
| Apps menu keeps its place | Scrolled it and waited eight seconds | It did not move |
| Control bar while idle (pretend Mac) | Waited six seconds | Not rebuilt |

## Not tried

- Playing back a recording, and its sound.
- Choosing an app by its window picture.
- Mac menus in the iPad's menu bar.
- Smooth motion.
- Direct wireless: it needs the two devices to share no network.
- Touch or trackpad chosen automatically by attaching and removing a keyboard.
- Screen size remembered for each app: it changes the Mac's resolution.
- Blur every Mac's picture by default.
- The explanation of why the Mac's notifications may be missing.
- Clacks Helper updating itself: there is no newer release to find.
- Vision Pro.

## Faults found

The trial found no fault in the app. Two faults were in the tests themselves and are fixed: they assumed the
simulator's screen height, and tapped a list while the on-screen keyboard was still moving it.
