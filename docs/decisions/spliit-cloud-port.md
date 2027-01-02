# Spliit Cloud port

This app was originally an unauthenticated client for the upstream Spliit
server: groups were opened by URL, each group remembered its own server, and
"who are you" was a per-device guess. Spliit Cloud changes that model, so the
port replaces the data layer and the account-facing screens while keeping the
app's visual language (grouped cards, monogram rows, bottom tabs, inline
errors, offline-first cache).

## API and identity

| Concern | Upstream Spliit | Spliit Cloud (this app) |
|---|---|---|
| Base URL | per-group `serverUrl` | one instance, default `https://api.spliit.cloud` |
| Transport | `{server}/api/trpc` | `{api}/trpc` |
| Auth | none | Better Auth at `{api}/auth`, HttpOnly cookies kept by the app |
| Groups | public group id | account membership, private invite links |
| "You" | guessed participant by name | `currentLedgerParticipantId` from `groups.get` |
| Categories | `categories.list` | Cloud's static slug catalogue |
| Expense write | form values | `expenseApiSchema`, request ids, versions, items, conversion |

## Implemented

### Account
- Anonymous account creation (name only), followed by a mandatory recovery
  link because Cloud returns `ANONYMOUS_SETUP_REQUIRED` for every account API
  until it is acknowledged.
- Email sign-up (verification email) and email sign-in, password-reset request.
- Recovery-link sign-in, pasted or from an `/auth/recover` deep link.
- Session restore on launch, sign-out, server change, account-scoped cache
  clearing, and a recovery-link replacement flow for accounts that already
  saved one.
- Account screen: name editing, identity type, server, friends, pending
  invitations, recovery status, link to the web account page (passkeys,
  connected apps, email, privacy), sign out.

### Groups
- Account group list with server-backed starring, Starred/Groups/Friends/Archived sections, member
  counts, date spans, sorting, and offline cache.
- Invite-link join (preview + accept), deep links, pending invite handoff
  through sign-in.
- Create group, edit name/notes/currency, emoji and color, member roster with roles, promote/demote, remove member (including
  the settle-balances fallback), invite-link creation/reuse, revoke pending
  invitations, archive/unarchive, scheduled deletion and its
  cancelling, leave.
- Group tabs follow the account's `groupTabOrder` and `hiddenGroupTabs`: the
  first four go in the bar, the rest in More.
- Friend list derived from shared memberships.
- Read-only budgets screen from `groups.budgets.list`.

### Expenses
- Cloud expense list/get/create/update/delete, with the existing offline
  outbox. New expenses replay with their original request id.
- Cloud permissions (`canEdit`, `canDelete`) and versions; edits fetch the
  current version when needed.
- Multi-payer expenses: payer splits are cached, balances and lent/owed arrows use
  them, the details sheet lists each payer, and the form authors them (one payer
  pays the whole amount, or several each for a part that adds up to it).
- Itemized expenses are read and authored: a line each with its own unit price,
  quantity and split (all four modes), plus how the leftover is shared. The
  expense's own split is what those lines work out to, and the details sheet
  lists them. Comments are read/posted/deleted, and activity uses Cloud's
  event names and actor snapshots.
- Cloud categories, settlement category, multi-currency conversion payload,
  recurring series (interval, end, scope of an edit or deletion, stopping),
  presigned receipt uploads, and the existing local
  receipt scan/import flows.

- Balances port Cloud's calculation, rounding included. Ledger adjustments come
  from the server and are cached; people who have left keep their name from the
  expense's own snapshot.
- An expense's moment is stored with its time zone; the day shown is the one in
  that zone.
- Make a copy leaves out people who have left: even splits and shares keep the
  others as they were, percentages are spread pro rata, and exact amounts or
  items fall back to an even split, with a note in the form.

### Platform
- Android manifest handles `spliit.cloud` invite and recovery links.
- README/SETUP rewritten for the Cloud API, account onboarding, invite links
  and the one-time cache reset when upgrading from the old app.
- No `.git` directory or remote metadata from the previous repository remains.

## Known gaps

- **Passkeys, social/OIDC, connected apps, account deletion, webhooks and
  email notification preferences** are web-managed; the account screen links
  to `{web}/account/settings`.
- **CSV/bundle import/export, budget creation/editing, shared split presets and
  Cloud AI extraction** are not in the mobile UI yet. The existing on-device receipt
  parser/scan flow remains.
- iOS universal links require the instance to publish an associated-domain
  entry for this bundle; pasting links always works.

## Verification

`flutter analyze` is clean and the whole test suite passes (`flutter test`).
