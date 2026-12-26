# Dashcam Offloader 0.1.49

- Interrupted downloads are safe: a clip gets its real name only after it has been fully copied and verified, so quitting, a crash, or power loss can't leave a cut-off video that looks finished.
- The app asks before quitting during a download, and app updates wait until the download finishes.
- If part of a card can't be read, the app now warns you before you erase it and skips auto-eject.
- The source and download folder can't be changed while a download is running.
- Merged GoPro clips now work on exFAT drives and can be removed from the queue. Separate GoPro recordings are no longer merged by mistake.
- Fixed WOLFBOX driving clips being labeled as parking.
- Failed camera-settings files can be retried.
- Opening the feedback form with a large card no longer freezes the app.
- Crash reports now remove whole filenames, including names with spaces.
