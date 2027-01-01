# New activity is checked for in the background

Written 2026-11-12, asked for directly ("I want to implement a poll based notification, otherwise what is the benefit of having an app").

## The problem

Spliit Cloud offers this client no push: there is no device token to register, no webhook to subscribe to. Without one, the app could only ever tell the user about a change while it was open, in front of them — which is the case an app on a phone is least needed for.

The one feed the server does offer is each group's activity log (`groups.activities.list`, read by `SpliitClient.fetchActivities`): what changed, when, who did it, and the expense's title. Every screen already uses it for the Activities tab.

## Decisions

1. **The activity log is the feed.** Every poll reads one page (20 entries, newest first) of each group's log and compares it with where it last got to. Nothing else is asked of the server: no expense lists, no group list, no writes.
   **Entries are classified by the server's own name for them** (`Activity.wireType`), not by the folded kind: a monthly expense's next instance arrives as `RECURRING_EXPENSE_CREATED`, not `EXPENSE_CREATED`, and the first allow-list here dropped every one of them silently. Anything with `EXPENSE` or `RECURRING` in its name is an expense notification; `COMMENT`, `INVITATION` and `PAID` are matched before that.
2. **A high-water mark per group**, stored on the group's row (schema 25): the newest entry read, and its time. Two things move it:
   - a poll, after posting, to the newest entry it read (notified or not — a kind that's switched off is still read past, so it can't come back later);
   - opening the group (`markGroupSeen`), up to the newest entry read just before its expenses were, so what the user is looking at isn't notified about afterwards. By the server's times only: the phone's clock may be minutes off, which skipped entries.

   An entry the phone refused to post doesn't move it: the mark stops at the last one shown, and the rest are told next time.

   A group never polled starts from its newest entry, silently: turning notifications on would otherwise ring for every group's last day at once. With an empty log it starts from before the first entry, which is therefore news.
3. **Android's WorkManager runs the poll**, as one periodic task (`godutch-notifications`), registered whenever notifications are on and cancelled when they're off or the account signs out. Every 15 (default), 30 or 60 minutes — 15 is WorkManager's floor — with a network-connected constraint so it doesn't wake to find none. iOS has no background check: the app checks when it's opened, and its setting says so.
   **The app also catches up on opening** when the last check is older than the interval: Android defers periodic work through Doze and app standby, and a deferred run would land *after* the group list has auto-opened the last group and marked its news seen — so nothing would ever ring. The catch-up runs on launch and on every return to the app, and a group screen waits for it before marking its news seen.
4. **It can be asked on demand**: App settings, Notifications, "Check now" runs the same poll with the app's own client and database, and says what it found. Under it, the last check is dated and marked as the background task's or the app's — a background task that never runs would otherwise look exactly like one that finds nothing. A check that failed is shown under it with why (no connection, signed out, turned off in the phone's settings, refused by the phone, a server error), and never counts as one that found nothing.
5. **Four channels**, each its own switch and its own line in Android's notification settings: `expenses` (added, changed, deleted), `comments`, `settlements` (a payment), `members` (someone accepted an invitation). Ids are permanent once a phone has seen a channel; the names are created at launch in the app's language, at Default importance — an app may raise importance later, never lower it.
6. **One notification per event**: the group's name as the title, one sentence as the body ("Ana added “Lunch”."), posted oldest first. **What you did yourself isn't news** (the entry's actor is your account), except a recurring expense's next instance. Several at once ring once, and Android folds them under one summary per group. At most 5 per group per poll, and nothing older than 24 hours rings — older entries only move the mark, so coming back from a holiday doesn't empty the shade.
7. **Off until turned on** (App settings, Notifications). Android 13's permission is asked at that moment, not at launch. Only cached, non-archived groups are polled, 10 per run: a phone in thirty groups shouldn't make thirty requests every 15 minutes. Five are the most recently opened and the others take turns, so every group is asked within a few runs; "Check now" asks them all. **One group can be muted** from its own settings (Notifications → Notify me), as a device-local choice that isn't part of that screen's Save: a muted group isn't polled at all, and unmuting starts from that moment rather than ringing for what was missed.
8. **Tapping opens the group**: the payload carries the group's id (and the expense's, for later), and both a warm tap and one that launched the app go through the same pending-request handoff the invite links use. A tap while signed out waits for the sign-in.
9. **What stops notifications is said where they're set up**: turned off in the phone's settings, background use restricted, or battery optimization, each with the phone's own page a tap away. `MainActivity.kt` reads the last two over the `com.dwprod.godutch/background` channel; nothing is changed for the user.
10. **The icon is kept by name** (`res/raw/keep.xml`). Only Dart names `ic_stat_godutch`, so a release build's resource shrinking emptied it, and then the plugin failed to start and no notification showed at all. The release workflow checks the built APK for it.
11. **Nothing here is fatal.** A missing plugin (desktop, tests), a failed schedule, a notification that can't be posted: none of it can fail a launch. Notifications are best-effort by nature.

## Costs and limits

- One small request per group per poll — the whole battery and data story.
- Delivery is at best every 15 minutes, and Android decides: Doze and app standby stretch it, and a force-stopped app doesn't run at all. Battery-optimisation exemption isn't asked for (Play discourages it); the settings screen explains it and opens the phone's page.
- The log has no amounts, so the copy says what happened, not how much.
- Comments don't ring on this instance: checked against `api.spliit.cloud` on 2026-11-12, posting a comment logs no activity at all, so the Comments switch has nothing to notify about until the server logs them. The parser and channel are there for instances that do.
- Anonymous accounts have no display name — the server names them `guest-…@anonymous.placeholder.local` — so their actions read "Someone".
- A poll doesn't send the outbox. Queued edits still go out the next time the app is open.
