---
id: boo-3kdg
status: in_progress
deps: []
links: []
created: 2026-11-17T22:18:10Z
type: bug
priority: 0
assignee: Alexis Purslane
parent: boo-l45e
---
# Stop the sync from starting again at once after each exchange during playback

RecordSync._sync requests another upload when hasPendingUploads is true after an exchange. Playback saves a new resume action every second of audio, so an exchange that takes longer than about 1 s always finds a new pending action, and the next exchange starts 250 ms later. A probe showed 30 exchanges per minute at 1.5 s per exchange, instead of 6. Each exchange is about four HTTP requests (validate, changes, upload, changes) and three compute isolates, so on mobile data this keeps the radio and the CPU awake. Events during an exchange already set _uploadAgain, so the durable re-check must not schedule a new pass for playback's routine saves. Add a behavior test: one minute of playback with a slow exchange makes no more exchanges than the 10 s cadence.


## Notes

**2026-11-17T22:36:50Z**

Implementation: RecordSync._sync no longer requests another upload when actions are pending after an exchange. Events during an exchange still queue one more pass through _uploadAgain. A save without an upload event stays pending on the phone until the next event or sync. Tests: event_upload_test 'a place saved during a slow exchange waits for the next upload event'; 'ordinary persistence finishes while an upload is blocked' now uploads the later save at the next event (hide).
