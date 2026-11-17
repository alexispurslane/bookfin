---
id: boo-c5v9
status: in_progress
deps: [boo-3kdg]
links: []
created: 2026-11-17T22:18:10Z
type: task
priority: 1
assignee: Alexis Purslane
parent: boo-l45e
---
# Make the background playback upload cheaper and less frequent

Every 10 s of audio (LiveReports.progressIntervalMs) Playback asks for a full record sync: validate, a discovery page, the upload, and another discovery page, plus compute hops for decode and encode. LiveReports also sends a Jellyfin progress report at the same cadence. Decide the cadence for a hidden app and for mobile data, and whether an upload-only exchange can skip validation and discovery while audio plays. The place is already safe on the phone, so the upload cadence only affects how fresh other devices are.


## Notes

**2026-11-17T22:36:50Z**

Implementation: LiveReports.progressInterval is 4 minutes of listening time, and LiveReports.progressDue scales it by the speed (audio ms >= interval x speed). Playback requests record uploads with the same rule, so the record sync and the progress report share one radio wakeup. Pause, stop, file change, book change and app hide still upload at once. The exchange itself was left unchanged: at one exchange per 4 minutes its four requests cost little.

**2026-11-17T22:58:50Z**

Revised after review (2026-11-17): the first version measured the 4 minutes as book distance from the last report, so a seek back or a speed change could delay a check-in past Jellyfin's 5-minute limit. Now Playback owns one listening clock (_listen in playback.dart). It adds the step between two playing samples of one file, divided by the speed, when the step is at most 5 s of listening. At Playback.checkInIntervalMs (240000) it asks for a check-in: LiveReports.observe(checkIn: true) sends progress, and Playback requests a record upload. A pause, a resume or a file change restarts the clock, because LiveReports reports those at once. LiveReports no longer keeps its own cadence state. Tests: event_upload_test 'a seek back does not delay the next upload', 'at double speed four minutes of listening play eight of the book'.
