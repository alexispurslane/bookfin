---
id: boo-d3h5
status: in_progress
deps: []
links: []
created: 2026-11-17T22:18:10Z
type: task
priority: 1
assignee: Alexis Purslane
parent: boo-l45e
---
# Save the listening place without a new sync action and isolate hops every second

Playback._accept calls _save each time the second of the position changes. Each save is one SQLite transaction with WAL and synchronous=FULL (one fsync per second), adds one journal action that is retained and later uploaded (3600 per hour of listening), and runs about two compute hops because the listening settings include the playChoice map, so _smallSettings is false and _derive hops in save() and _changedSettings even when the settings did not change. Engine rule 3 requires frequent saves; find a model that keeps the place durable often without a new synced action every second (for example: replace the unsynced pending resume action in place, or skip unchanged settings), and decide whether WAL with synchronous=NORMAL meets the kill-mid-write rule (it survives a process kill; only power loss can drop the last commits).


## Notes

**2026-11-17T22:36:50Z**

Correction: in the common case a save starts no worker isolate. The play choice is null, so the settings pass _smallSettings and copy inline. Implementation: Playback saves a playing place when it is Playback.saveIntervalMs (30 s of book time) from the last saved place, or in another chapter, file or edition (_saveDue). Pause, seek, book change, flush and app hide save at once as before. The last saved place is kept with its anchor in one field, _recorded. SQLite stays at synchronous=FULL: at one save per 30 s the fsync cost is small, and FULL also survives a power loss. A seek now saves before it accepts its confirmed sample, so the seek writes one save.

**2026-11-17T22:58:50Z**

Revised after review: a seek writes one save. _accept saves a seek that moved 30 s or more or changed chapter; _seekPosition saves only when the place or History is still unsaved after that. Test: save_cadence_test 'a seek writes its place in one save'. The note above that says a seek saves before its sample is superseded.
