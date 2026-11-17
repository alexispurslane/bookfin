---
id: boo-l45e
status: in_progress
deps: []
links: []
created: 2026-11-17T22:18:10Z
type: epic
priority: 0
assignee: Alexis Purslane
---
# Cut Bookfin's battery use while an audiobook plays in the background

Reported by the user on 2026-11-17: Bookfin drains the battery while it plays an audiobook in the background, also for an audiobook without an ebook. Measured on the Pixel 8 on 2026-11-17 (dumpsys batterystats, since the last charge): Bookfin ran a foreground service for 2 h 1 m and used 41 m 21 s of CPU time (23 m 29 s user, 17 m 52 s kernel). It was the third-largest user at 179 mAh: audio 70.9, mobile radio 80.8, wake locks 20.1. Speech hearing does not run for a book without an ebook (HearingPolicy._hasEbook). A probe test with position samples every 200 ms showed 65 local saves and 6 sync exchanges per minute of playback when an exchange takes 100 or 400 ms, and 89 saves and 30 back-to-back exchanges per minute when an exchange takes 1.5 s.


## Notes

**2026-11-17T22:36:50Z**

Decision (user, 2026-11-17): save the listening place once per 30 s and talk to Jellyfin about every 5 minutes. Jellyfin stops a playing session after more than 5 minutes without a check-in (SessionManager.CheckForIdlePlayback, checked every 5 minutes), so both Jellyfin requests share one cadence of 4 minutes of listening time. One aligned cadence also wakes the radio once instead of twice.
