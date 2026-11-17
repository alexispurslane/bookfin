---
id: boo-zhxd
status: in_progress
deps: []
links: []
created: 2026-11-17T22:18:10Z
type: task
priority: 2
assignee: Alexis Purslane
parent: boo-l45e
---
# Read the player position at the cadence that Bookfin uses

LocalAudioEngine listens to just_audio's positionStream, which emits every 16 to 200 ms (200 ms for files longer than 160 s). Each sample runs Playback._accept and notifies positionNotifier. Saves and reports need only about one sample a second, and the hidden app draws nothing. Use a position stream of about one second while the app is hidden (for example _player.createPositionStream with a 1 s period), and keep the faster cadence only for a visible scrub bar if it needs it.


## Notes

**2026-11-17T22:36:50Z**

Implementation: LocalAudioEngine follows _player.createPositionStream with a period of 1 s instead of positionStream (16 to 200 ms). Player events (pause, seek, file change) still publish at once. Test: native_test 'a playing decoder reports its place once a second'.
