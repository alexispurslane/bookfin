---
id: boo-cosf
status: open
deps: []
links: []
created: 2026-11-17T22:43:14Z
type: bug
priority: 3
assignee: Alexis Purslane
---
# Show a seek's Undo offer as saved only after its save ends

Found during boo-d3h5 (2026-11-17). Playback._seekPosition publishes the undo offer in _accept before _save adds the seek's history action to _pendingWrites. So _undoOffer reports saved: true while the action is not yet written, and a failed save later turns it to unsaved. signals_test 'the undo offer comes with a seek once the place before it is saved' encodes the one notification. Decide whether the pill must say Saving until the write ends, or keep the optimistic first state. Today a second save in _accept after the publish keeps the old order (comment in Playback._accept).

