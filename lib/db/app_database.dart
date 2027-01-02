import 'dart:convert';
import 'package:drift/drift.dart';

import '../models/category.dart';
import '../models/currency.dart';
import '../models/default_split.dart';
import '../models/expense.dart';
import '../models/group.dart';
import '../models/group_organization.dart';
import '../services/date_only.dart';

part 'app_database.g.dart';

/// Last-synced snapshot of a group's expenses, plus any created locally
/// while offline. [pending] is the whole sync model: true means "not yet
/// confirmed by the server," and the outbox (lib/sync/outbox.dart) is
/// responsible for POSTing pending rows and flipping the flag once the
/// server confirms. There's no other state and no merge logic -- reads
/// simply overwrite non-pending rows on each successful fetch.
///
/// [paidForJson] stores the List<ExpenseShare> as JSON text -- drift has
/// no native list-of-objects column type, and this data is only ever
/// read back to replay a create or render one expense's split, never
/// queried on, so a plain JSON blob is simpler than a join table.
///
/// Named explicitly via @DataClassName because drift's default row-class
/// name for a table called "Expenses" is "Expense" -- which would collide
/// with our own Expense DTO (models/expense.dart) imported in this file.
@DataClassName('ExpenseRow')
class Expenses extends Table {
  TextColumn get id => text()();
  TextColumn get groupId => text()();
  TextColumn get title => text()();
  IntColumn get amountCents => integer()();
  TextColumn get paidBy => text()();
  TextColumn get paidForJson => text()();
  TextColumn get splitMode => text().withDefault(const Constant('EVENLY'))();
  TextColumn get categoryId =>
      text().withDefault(const Constant('general'))();

  /// How the payers' [Expenses.paidByListJson] shares are expressed, for
  /// cloud expenses with more than one payer.
  TextColumn get paidBySplitMode =>
      text().withDefault(const Constant('BY_AMOUNT'))();

  /// Every payer and their share, as JSON -- the cloud's multi-payer list.
  /// Null on locally-created pending rows and rows cached before the port;
  /// [paidBy] is then the single payer.
  TextColumn get paidByListJson => text().nullable()();

  BoolColumn get isMultiPayer => boolean().withDefault(const Constant(false))();

  /// Cloud's optimistic-concurrency version (required by updates).
  IntColumn get version => integer().withDefault(const Constant(1))();

  /// What the signed-in account may do, as the cloud reports it.
  BoolColumn get canEdit => boolean().withDefault(const Constant(true))();
  BoolColumn get canDelete => boolean().withDefault(const Constant(true))();
  BoolColumn get canManageRecurrence =>
      boolean().withDefault(const Constant(true))();

  /// Set when this expense belongs to a durable recurring series.
  TextColumn get recurringSeriesId => text().nullable()();

  /// That series' state, and its schedule as JSON ([RecurrenceConfig]); the
  /// schedule only from a full read.
  TextColumn get recurringSeriesStatus => text().nullable()();
  TextColumn get recurrenceJson => text().nullable()();

  /// The moment paid, as an ISO 8601 UTC string (drift's own dates lose
  /// that they're UTC), and its zone. [date] stays the calendar day.
  TextColumn get paidAt => text().nullable()();
  TextColumn get timeZone => text().nullable()();

  /// Cloud's `conversionSource`: EXCHANGE, CUSTOM or EXACT.
  TextColumn get conversionSource => text().nullable()();

  /// [Expense.formerParticipants], as JSON.
  TextColumn get formerParticipantsJson => text().nullable()();

  /// Cloud line items, as JSON (empty/null for a flat expense).
  TextColumn get itemsJson => text().nullable()();

  /// How an itemized expense's leftover is shared, as JSON: Cloud's
  /// `itemizedRemainder` object (see [ExpenseItemizedRemainder]). Null for
  /// a flat expense, and for an itemized one whose items add up to it.
  TextColumn get itemizedRemainderJson => text().nullable()();

  IntColumn get category => integer().withDefault(const Constant(0))();
  TextColumn get notes => text().withDefault(const Constant(''))();
  DateTimeColumn get date => dateTime()();
  BoolColumn get isSettlement =>
      boolean().withDefault(const Constant(false))();
  TextColumn get recurrenceRule => text().withDefault(const Constant('NONE'))();

  /// Set together only when the expense was entered in a currency other
  /// than the group's ("Paid in") -- see the field docs on models/expense
  /// Expense for the exact semantics. All null for a plain expense
  /// entered directly in the group's currency.
  IntColumn get originalAmountCents => integer().nullable()();
  TextColumn get originalCurrency => text().nullable()();
  RealColumn get conversionRate => real().nullable()();

  BoolColumn get pending => boolean().withDefault(const Constant(false))();

  /// How many times [Outbox.flush] has tried and failed to sync this
  /// row (issue #44). Reset to 0 whenever the row is (re)inserted as
  /// pending -- including an explicit user retry, which re-queues it
  /// the same way a fresh offline add does.
  IntColumn get retryCount => integer().withDefault(const Constant(0))();

  /// The most recent sync failure's message (typically a
  /// [SpliitApiException]'s `toString()`), or null if this row has
  /// never failed to sync. Kept even after [syncFailed] is cleared by a
  /// retry, so "what went wrong last time" survives until the next
  /// attempt actually overwrites it -- only cleared back to null once a
  /// sync attempt succeeds.
  TextColumn get lastError => text().nullable()();

  /// True once [Outbox.flush] has given up retrying this row on its
  /// own (issue #44) -- either a 4xx response (the server is rejecting
  /// the request itself, not just unreachable) or [retryCount] passing
  /// a small fixed limit. A failed row is left [pending] (it still
  /// hasn't synced) but is no longer picked up by ordinary flushes,
  /// exactly to stop what would otherwise be an infinite retry loop
  /// hammering the server with a request it's already rejected; the UI
  /// shows it as needing the user's attention (retry or delete) instead.
  BoolColumn get syncFailed => boolean().withDefault(const Constant(false))();

  /// See [Expense.createdAt]: the tiebreak between same-day expenses.
  DateTimeColumn get createdAt => dateTime().nullable()();

  /// Who to credit in Spliit's activity log when [Outbox.flush] replays
  /// this pending row (issue #92): the group's active participant at the
  /// moment the expense was added, captured then rather than looked up at
  /// replay time, since the active user can change while a row waits
  /// offline. Null for no active user, and for rows queued before this
  /// column existed; both are sent as Spliit's unattributed `'None'`.
  /// Only meaningful on pending rows -- a sync concern, so it isn't on
  /// the [Expense] model.
  TextColumn get addedByParticipantId => text().nullable()();

  /// See [Expense.documentCount] (#123).
  IntColumn get documentCount => integer().withDefault(const Constant(0))();

  /// A pending expense's documents (#123): already uploaded, sent with the
  /// create the outbox replays. JSON, like [paidForJson]. Null on synced
  /// rows, whose documents are in [ExpenseDocuments] under the server's
  /// ids (create gives documents new ones).
  TextColumn get documentsJson => text().nullable()();

  /// See [Expense.detailsFetchedAt] (#237). A refresh clears it, with
  /// [notes] and [conversionRate], since the list doesn't send them;
  /// except in a favorite group, whose activity log tells which changed
  /// (see [AppDatabase.keepsExpenseDetails]).
  DateTimeColumn get detailsFetchedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// The documents (receipt photos) attached to a cached expense on the
/// server (#123). The expense list only says how many there are
/// ([Expenses.documentCount]), so these are stored when an expense is
/// read in full (opening its details online, or editing it), and kept
/// only while that count still matches: a refresh that finds a different
/// count drops them, and they're read again next time.
///
/// [id] is the server's document id: update keeps the ids it's sent and
/// deletes the rest, so an edit sends these back unchanged (#128).
@DataClassName('ExpenseDocumentRow')
class ExpenseDocuments extends Table {
  TextColumn get expenseId => text()();
  TextColumn get groupId => text()();
  TextColumn get id => text()();
  TextColumn get url => text()();
  IntColumn get width => integer()();
  IntColumn get height => integer()();
  TextColumn get fileName => text().nullable()();
  TextColumn get contentType => text().nullable()();

  /// The document's place in the expense's list, as the server returned it.
  IntColumn get position => integer()();

  @override
  Set<Column> get primaryKey => {expenseId, id};
}

/// Why a receipt file is on this device, which decides when it may go
/// (the storage policy in #123). Only the viewing cache exists so far;
/// photos taken on this device and favorite groups' downloads come with
/// #124 and #127.
enum ReceiptFileKind {
  /// A receipt that was opened: evicted, least recently used first, once
  /// the viewing cache is over its cap.
  viewing,

  /// A photo taken or picked on this device that's now on its expense
  /// (#124): never evicted, removed by Clear.
  capture,

  /// Downloaded ahead for a favorite group (#127): never evicted while
  /// the group is a favorite, removed by Clear. Unfavoriting makes it
  /// [viewing].
  favorite,
}

/// Where a new expense's receipt photo is on its way to the bucket
/// (#124). Once the expense is created with it, the row goes and the
/// file becomes a [ReceiptFileKind.capture].
enum AttachmentState {
  /// Not uploaded. The outbox uploads it before creating the expense.
  local,

  /// Signed, and [ReceiptAttachments.url] recorded, before the transfer:
  /// the app may have stopped mid-upload. The outbox checks whether the
  /// object is in the bucket, and uploads it again if not.
  uploading,

  /// In the bucket at [ReceiptAttachments.url]; the expense isn't
  /// created yet.
  uploaded,
}

/// A receipt photo of a pending expense (#124): a *pending original* in
/// #123's storage policy. Never evicted, never removed by Clear; removed
/// when its expense is created with it, or with its discarded expense,
/// "Sync without receipts", or its group.
///
/// A new expense syncs together with its receipts: the outbox creates it
/// only once they're all uploaded. [id] is the local attachment id; a
/// create gives documents new ids, which the next read of the expense
/// brings.
@DataClassName('ReceiptAttachmentRow')
class ReceiptAttachments extends Table {
  TextColumn get id => text()();
  TextColumn get groupId => text()();

  /// The pending expense it's for, by local id.
  TextColumn get expenseId => text()();

  /// The photo, in the receipts directory (see ReceiptCache).
  TextColumn get fileName => text()();
  IntColumn get bytes => integer()();
  IntColumn get width => integer()();
  IntColumn get height => integer()();
  TextColumn get state => textEnum<AttachmentState>()();

  /// The public URL, known from signing, before the transfer.
  TextColumn get url => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A receipt image stored on this device (#123), by its document URL.
/// URLs are unique and never change (`document-<timestamp>-<random>`), so
/// a stored file never goes stale. The file itself lives in the receipts
/// directory under [fileName]; see ReceiptCache.
@DataClassName('ReceiptFileRow')
class ReceiptFiles extends Table {
  TextColumn get url => text()();
  TextColumn get groupId => text()();
  TextColumn get fileName => text()();
  IntColumn get bytes => integer()();
  TextColumn get kind => textEnum<ReceiptFileKind>()();
  DateTimeColumn get lastUsedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {url};
}

/// Last-synced group info, including participants -- needed offline for
/// more than just display: the add-expense form needs the participant
/// list to build an even split without a network round-trip. This table
/// existed unused since the first scaffold; the bug that exposed the gap
/// (add button staying disabled on a cold, offline start, because
/// GroupScreen only ever got `_group` from a live fetchGroup() call that
/// throws when offline) is what prompted actually wiring it up.
///
/// [participantsJson] is a JSON blob for the same reason paidForJson is
/// on Expenses: drift has no native list-of-objects column, and this is
/// only ever read back whole, never queried into.
@DataClassName('GroupRow')
class Groups extends Table {
  DateTimeColumn get createdAt => dateTime().nullable()();
  TextColumn get organization =>
      textEnum<GroupOrganization>().withDefault(const Constant('active'))();
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get currency => text()();
  TextColumn get participantsJson => text().withDefault(const Constant('[]'))();

  /// Group information/notes (issue #23) -- null/empty for a group with
  /// none set.
  TextColumn get information => text().nullable()();

  /// ISO currency code backing [currency], or null for a custom
  /// currency with no real code -- see Group.currencyCode's doc comment.
  TextColumn get currencyCode => text().nullable()();

  /// Which server this group lives on -- multi-group support (backlog
  /// #4, see decisions/multi-group-design.md) means server URL is
  /// per-group, not the single app-wide value it used to be. Empty for
  /// a row that predates multi-group support and hasn't been through
  /// the one-time startup migration in main.dart yet (that migration
  /// needs the old single global SettingsService value, not just a
  /// column default, so it can't be a plain drift migration).
  TextColumn get serverUrl => text().withDefault(const Constant(''))();

  /// Cloud group-level archive: read-only for every member.
  BoolColumn get serverArchived =>
      boolean().withDefault(const Constant(false))();

  /// `GROUP` or `FRIEND` (a two-person friend ledger).
  TextColumn get groupType => text().withDefault(const Constant('GROUP'))();

  /// The signed-in account's role (`ADMIN`/`MEMBER`), when known.
  TextColumn get role => text().nullable()();

  /// Cloud group appearance: null = undecided, '' = none, else emoji/hex.
  TextColumn get emoji => text().nullable()();
  TextColumn get color => text().nullable()();

  TextColumn get ledgerId => text().nullable()();

  /// When Cloud will delete the group for good, if it's been asked to.
  DateTimeColumn get scheduledDeletionAt => dateTime().nullable()();

  TextColumn get defaultEntryCurrencyCode => text().nullable()();

  /// [Group.balanceAdjustments], as a JSON object.
  TextColumn get balanceAdjustmentsJson =>
      text().withDefault(const Constant('{}'))();

  /// Active member count from the cloud group list (participants can
  /// include pending and unlinked names, so they can't supply this).
  IntColumn get memberCount => integer().withDefault(const Constant(0))();

  /// Account-backed members, as JSON: membership id, account, role.
  TextColumn get membersJson => text().withDefault(const Constant('[]'))();

  /// This device's chosen "who am I" for this specific group -- see
  /// resolveActiveParticipant in lib/services/active_user.dart. Null
  /// until it's been auto-matched against the device's default name or
  /// explicitly picked.
  TextColumn get activeParticipantId => text().nullable()();

  /// When this group was last opened on this device. Drives both
  /// "launch straight into the last group" and the group list's
  /// ordering (decisions/multi-group-design.md, decision 3). Null only
  /// for a legacy pre-multi-group row before the startup migration.
  DateTimeColumn get lastOpenedAt => dateTime().nullable()();

  /// Why downloading this favorite group's receipts ahead last stopped
  /// short (#127), as a ReceiptDownloadProblem name; null when nothing
  /// went wrong. Kept so the 📎 stays red after a restart.
  TextColumn get receiptDownloadProblem => text().nullable()();

  /// The newest activity-log entry the last complete check of this
  /// favorite group's receipt lists had seen (#127), and its time. Spliit
  /// has no `updatedAt` on expenses, so its activity log is how a receipt
  /// swapped on the web with the count unchanged is found: the next run
  /// reads the entries since this one. Null before the first check.
  TextColumn get receiptsCheckedActivityId => text().nullable()();
  DateTimeColumn get receiptsCheckedAt => dateTime().nullable()();

  /// The newest activity-log entry seen for notifications, and its time:
  /// what the background poll has already told the user about, and -- by
  /// time alone, with no id -- when a group was last opened here, so what
  /// was just read on screen doesn't come back as a notification. Null
  /// before the first poll.
  TextColumn get notificationsCheckedActivityId => text().nullable()();
  DateTimeColumn get notificationsCheckedAt => dateTime().nullable()();

  /// When the group last refreshed from the server, for the open group's
  /// auto refresh (#301). Null until it has.
  DateTimeColumn get refreshedAt => dateTime().nullable()();

  /// This device's remembered "Paid for" split for this group (issue
  /// #29, decisions/paid-for-split-ux-spec.md) -- [DefaultSplit.splitMode]
  /// as its wire value. Null means nothing's been remembered yet.
  /// Deliberately a separate column from [defaultSplitSharesJson] rather
  /// than one combined blob: the mode alone is meaningful (and often the
  /// *only* thing worth keeping -- see [DefaultSplit.shares]'s doc
  /// comment) even when there's no share map to go with it, and this
  /// matches the flat-typed-column style the rest of this table already
  /// uses rather than introducing a JSON-blob-of-everything convention.
  TextColumn get defaultSplitMode => text().nullable()();

  /// The remembered split's [DefaultSplit.shares] -- a JSON-encoded
  /// `{participantId: shares}` map on the same wire scale
  /// [ExpenseShare.shares] uses, or null (see that field's doc comment
  /// for when and why). Same JSON-blob-for-a-map-we-never-query-into
  /// pattern as [participantsJson]/[paidForJson].
  TextColumn get defaultSplitSharesJson => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A server's category list, as `categories.list` last returned it
/// (#132), so the expense form's picker, the list's icons and the stats'
/// names work offline. Keyed by server: categories belong to an instance,
/// not a group. Replaced whole on each successful read; see
/// CategoryStore.
@DataClassName('CachedCategoryRow')
class CachedCategories extends Table {
  TextColumn get serverUrl => text()();
  IntColumn get id => integer()();
  TextColumn get name => text()();
  TextColumn get grouping => text()();

  /// The category's place in the server's list.
  IntColumn get position => integer()();

  @override
  Set<Column> get primaryKey => {serverUrl, id};
}

/// One day of exchange rates from one source, as Frankfurter answered
/// for that day (#252). Global: a rate depends on neither the group nor
/// the Spliit server. See docs/decisions/currency-conversion.md.
@DataClassName('RateDayRow')
class RateDays extends Table {
  /// The day asked for, yyyy-MM-dd, after clamping to today (UTC).
  TextColumn get day => text()();

  /// 'ecb' or 'averaged'.
  TextColumn get source => text()();

  /// Units of each currency per 1 EUR: {"USD":1.1279,"VND":29263,...}.
  /// {} when Frankfurter had nothing for the day, which is kept too.
  TextColumn get perEuroJson => text()();

  /// The date most of the day's rates are from (Friday, for a Sunday).
  TextColumn get publishedOn => text()();

  /// Only the currencies whose rate is from another date:
  /// {"SDG":"2026-10-03"}. Usually {}.
  TextColumn get publishedOnExceptionsJson => text()();

  /// When this answer was fetched. The day is final only once this is
  /// 3 or more days after [day] (UTC); see "When a saved day is final".
  DateTimeColumn get fetchedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {day, source};
}

@DriftDatabase(tables: [
  Expenses,
  Groups,
  ExpenseDocuments,
  ReceiptFiles,
  CachedCategories,
  ReceiptAttachments,
  RateDays,
])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => 26;

  /// Indexes for the queries the app makes on every screen (a group's
  /// expenses, an expense's documents and attachments). Drift doesn't
  /// declare them, so they're created here, for fresh databases and
  /// upgrades alike.
  static Future<void> _createIndexes(AppDatabase db) async {
    for (final statement in const [
      'CREATE INDEX IF NOT EXISTS expenses_group_date ON expenses(group_id, date)',
      'CREATE INDEX IF NOT EXISTS expense_documents_group ON expense_documents(group_id)',
      'CREATE INDEX IF NOT EXISTS expense_documents_expense ON expense_documents(expense_id)',
      'CREATE INDEX IF NOT EXISTS receipt_files_group ON receipt_files(group_id)',
      'CREATE INDEX IF NOT EXISTS receipt_attachments_expense ON receipt_attachments(expense_id)',
    ]) {
      await db.customStatement(statement);
    }
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await _createIndexes(this);
        },
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            // Groups table gained participantsJson (see class doc) --
            // needed to cache the group offline, not just expenses.
            await m.addColumn(groups, groups.participantsJson);
          }
          if (from < 3) {
            // Multi-group support -- see class doc on each column.
            await m.addColumn(groups, groups.serverUrl);
            await m.addColumn(groups, groups.activeParticipantId);
            await m.addColumn(groups, groups.lastOpenedAt);
          }
          if (from < 4) {
            // Complete-add-expense-screen fields (issue #16) -- see class
            // doc on each column.
            await m.addColumn(expenses, expenses.recurrenceRule);
            await m.addColumn(expenses, expenses.originalAmountCents);
            await m.addColumn(expenses, expenses.originalCurrency);
            await m.addColumn(expenses, expenses.conversionRate);
          }
          if (from < 5) {
            // Complete-group-settings-screen fields (issue #23) -- see
            // class doc on each column.
            await m.addColumn(groups, groups.information);
            await m.addColumn(groups, groups.currencyCode);
          }
          if (from < 6) {
            // Remembered "Paid for" split (issue #29) -- see class doc
            // on each column.
            await m.addColumn(groups, groups.defaultSplitMode);
            await m.addColumn(groups, groups.defaultSplitSharesJson);
          }
          if (from < 7) {
            // Outbox retry limit / failure state (issue #44) -- see
            // class doc on each column.
            await m.addColumn(expenses, expenses.retryCount);
            await m.addColumn(expenses, expenses.lastError);
            await m.addColumn(expenses, expenses.syncFailed);
          }
          if (from < 8) {
            await m.addColumn(groups, groups.createdAt);
          }
          if (from < 9) {
            await m.addColumn(groups, groups.organization);
            if (from == 8) {
              // The first PR #69 build persisted independent flags. Preserve
              // its visible section, with Archived taking precedence.
              await customStatement("""
                UPDATE groups SET organization = CASE
                  WHEN is_archived = 1 THEN 'archived'
                  WHEN is_favorite = 1 THEN 'favorite'
                  ELSE 'active' END
              """);
              // Rebuild from the current schema to remove the obsolete flags.
              // Columns added to groups since version 9 don't exist yet:
              // the rebuild creates them, and their own step skips them.
              await m.alterTable(TableMigration(groups, newColumns: [
                groups.receiptDownloadProblem,
                groups.receiptsCheckedActivityId,
                groups.receiptsCheckedAt,
              ]));
            }
          }
          if (from < 10) {
            // Filled by the next refresh; see Expenses.createdAt.
            await m.addColumn(expenses, expenses.createdAt);
          }
          if (from < 11) {
            // See Expenses.addedByParticipantId (issue #92). Rows already
            // queued keep null and replay unattributed, as they would have.
            await m.addColumn(expenses, expenses.addedByParticipantId);
          }
          if (from < 12) {
            // Receipts (#123): the list's document count, then the
            // documents and stored files themselves. Counts are filled by
            // the next refresh.
            await m.addColumn(expenses, expenses.documentCount);
            await m.createTable(expenseDocuments);
            await m.createTable(receiptFiles);
          }
          if (from < 13) {
            // A pending expense's receipts (#123).
            await m.addColumn(expenses, expenses.documentsJson);
          }
          if (from < 14) {
            // Categories kept offline (#132); filled by the next read.
            await m.createTable(cachedCategories);
          }
          if (from < 15) {
            // Receipt photos not on their expense yet (#124).
            await m.createTable(receiptAttachments);
          }
          // From 8, the rebuild above already created it.
          if (from < 16 && from != 8) {
            // Downloading favorite groups' receipts ahead (#127).
            await m.addColumn(groups, groups.receiptDownloadProblem);
            await m.addColumn(groups, groups.receiptsCheckedActivityId);
            await m.addColumn(groups, groups.receiptsCheckedAt);
          }
          if (from == 16) {
            // #203: PR #144's first build was already schema 16 with only
            // receiptDownloadProblem; its activity-log columns joined the
            // same step later, so a device that ran that build never got
            // them. Add whichever is missing. A step, once built, is never
            // changed again: a new column takes a new version.
            final present = {
              for (final c in await customSelect('PRAGMA table_info(groups)').get())
                c.read<String>('name'),
            };
            for (final column in [groups.receiptsCheckedActivityId, groups.receiptsCheckedAt]) {
              if (!present.contains(column.name)) await m.addColumn(groups, column);
            }
          }
          if (from < 18) {
            // A settlement by its name, not the web's "reimbursement"
            // (#242); RENAME COLUMN keeps the data. Only when the old name
            // is there: a database built from today's tables already has
            // the new one (the older steps' tests start from those).
            final columns = {
              for (final c in await customSelect('PRAGMA table_info(expenses)').get())
                c.read<String>('name'),
            };
            if (columns.contains('is_reimbursement')) {
              await m.renameColumn(expenses, 'is_reimbursement', expenses.isSettlement);
            }
          }
          if (from < 19) {
            // Exchange rates kept for offline use (#252).
            await m.createTable(rateDays);
          }
          if (from < 20) {
            // Notes and the rate known only once read in full (#237). Only
            // when missing: the older steps' tests start from today's
            // tables, which already have it.
            final columns = {
              for (final c in await customSelect('PRAGMA table_info(expenses)').get())
                c.read<String>('name'),
            };
            if (!columns.contains(expenses.detailsFetchedAt.name)) {
              await m.addColumn(expenses, expenses.detailsFetchedAt);
            }
          }
          if (from < 21) {
            // When a group last refreshed, for auto refresh (#301). Only
            // when missing, as above.
            final columns = {
              for (final c in await customSelect('PRAGMA table_info(groups)').get())
                c.read<String>('name'),
            };
            if (!columns.contains(groups.refreshedAt.name)) {
              await m.addColumn(groups, groups.refreshedAt);
            }
          }
          if (from < 22) {
            // Spliit Cloud replaces the old URL-identified groups entirely.
            // A cache of spliit.app groups and their integer category ids
            // cannot be used against an account, so drop it once rather
            // than showing groups the signed-in account cannot open.
            await customStatement('DELETE FROM receipt_files');
            await customStatement('DELETE FROM receipt_attachments');
            await customStatement('DELETE FROM expense_documents');
            await customStatement('DELETE FROM expenses');
            await customStatement('DELETE FROM groups');
            await customStatement('DELETE FROM cached_categories');

            final groupColumns = {
              for (final c in await customSelect('PRAGMA table_info(groups)').get())
                c.read<String>('name'),
            };
            for (final column in [
              groups.serverArchived,
              groups.groupType,
              groups.role,
              groups.emoji,
              groups.color,
              groups.ledgerId,
              groups.memberCount,
              groups.membersJson,
            ]) {
              if (!groupColumns.contains(column.name)) {
                await m.addColumn(groups, column);
              }
            }

            final expenseColumns = {
              for (final c in await customSelect('PRAGMA table_info(expenses)').get())
                c.read<String>('name'),
            };
            for (final column in [
              expenses.categoryId,
              expenses.paidBySplitMode,
              expenses.paidByListJson,
              expenses.isMultiPayer,
              expenses.version,
              expenses.canEdit,
              expenses.canDelete,
              expenses.canManageRecurrence,
              expenses.recurringSeriesId,
              expenses.itemsJson,
            ]) {
              if (!expenseColumns.contains(column.name)) {
                await m.addColumn(expenses, column);
              }
            }
          }
          if (from < 23) {
            // An itemized expense's leftover, read and written with its
            // items (only when missing, as above).
            final columns = {
              for (final c in await customSelect('PRAGMA table_info(expenses)').get())
                c.read<String>('name'),
            };
            if (!columns.contains(expenses.itemizedRemainderJson.name)) {
              await m.addColumn(expenses, expenses.itemizedRemainderJson);
            }
          }
          if (from < 24) {
            // Expense dates are calendar dates, not instants: keep them at
            // midnight UTC so they read as the same day in another timezone.
            // Existing rows hold a local-midnight instant; relabel that
            // instant's day, which preserves what the device showed. A row
            // queued or cached in another zone can't be recovered exactly,
            // but it keeps the day it currently reads as.
            final rows = await customSelect('SELECT id, date FROM expenses').get();
            for (final row in rows) {
              final day = dateOnlyForStorage(row.read<DateTime>('date'));
              await customUpdate(
                'UPDATE expenses SET date = ? WHERE id = ?',
                variables: [Variable<DateTime>(day), Variable<String>(row.read<String>('id'))],
                updates: {expenses},
              );
            }
            await _createIndexes(this);
          }
          if (from < 25) {
            // Where the notification poll last got to in each group's
            // activity log (only when missing, as above).
            final columns = {
              for (final c in await customSelect('PRAGMA table_info(groups)').get())
                c.read<String>('name'),
            };
            if (!columns.contains(groups.notificationsCheckedActivityId.name)) {
              await m.addColumn(groups, groups.notificationsCheckedActivityId);
            }
            if (!columns.contains(groups.notificationsCheckedAt.name)) {
              await m.addColumn(groups, groups.notificationsCheckedAt);
            }
          }
          if (from < 26) {
            // What an edit must send back unchanged, who has left, and a
            // group's pending deletion (only when missing, as above).
            Future<void> addMissing(TableInfo<Table, Object?> table,
                List<GeneratedColumn> added) async {
              final columns = {
                for (final c in await customSelect(
                        'PRAGMA table_info(${table.actualTableName})')
                    .get())
                  c.read<String>('name'),
              };
              for (final column in added) {
                if (!columns.contains(column.name)) {
                  await m.addColumn(table, column);
                }
              }
            }

            await addMissing(expenses, [
              expenses.recurringSeriesStatus,
              expenses.recurrenceJson,
              expenses.paidAt,
              expenses.timeZone,
              expenses.conversionSource,
              expenses.formerParticipantsJson,
            ]);
            await addMissing(expenseDocuments, [
              expenseDocuments.fileName,
              expenseDocuments.contentType,
            ]);
            await addMissing(groups, [
              groups.scheduledDeletionAt,
              groups.defaultEntryCurrencyCode,
              groups.balanceAdjustmentsJson,
            ]);
          }
        },
      );

  /// [day]'s saved rates from [source], if any (#252).
  Future<RateDayRow?> rateDay(String day, String source) => (select(rateDays)
        ..where((r) => r.day.equals(day) & r.source.equals(source)))
      .getSingleOrNull();

  /// Every saved day of rates, newest day first.
  Future<List<RateDayRow>> allRateDays() =>
      (select(rateDays)..orderBy([(r) => OrderingTerm.desc(r.day)])).get();

  /// Saves a day of rates, replacing what was saved for it in one write.
  Future<void> saveRateDay(RateDayRow row) => into(rateDays).insertOnConflictUpdate(row);

  /// Deletes days fetched before [cutoff], except each source's newest
  /// day, kept as the offline fallback. Returns how many were deleted.
  Future<int> deleteRateDaysFetchedBefore(DateTime cutoff) => transaction(() async {
        final rows = await allRateDays();
        final newest = <String, String>{};
        for (final r in rows) {
          newest.putIfAbsent(r.source, () => r.day);
        }
        var deleted = 0;
        for (final r in rows) {
          if (!r.fetchedAt.isBefore(cutoff) || newest[r.source] == r.day) continue;
          deleted += await (delete(rateDays)
                ..where((x) => x.day.equals(r.day) & x.source.equals(r.source)))
              .go();
        }
        return deleted;
      });

  SimpleSelectStatement<$CachedCategoriesTable, CachedCategoryRow> _categoriesOf(
          String serverUrl) =>
      select(cachedCategories)
        ..where((c) => c.serverUrl.equals(serverUrl))
        ..orderBy([(c) => OrderingTerm.asc(c.position)]);

  static List<Category> _toCategories(List<CachedCategoryRow> rows) =>
      [for (final r in rows) Category(id: r.id, name: r.name, grouping: r.grouping)];

  /// [serverUrl]'s cached categories in the server's order, or an empty
  /// list if none has been read yet (#132).
  Future<List<Category>> categoriesFor(String serverUrl) =>
      _categoriesOf(serverUrl).get().then(_toCategories);

  /// [categoriesFor], following every change.
  Stream<List<Category>> watchCategories(String serverUrl) =>
      _categoriesOf(serverUrl).watch().map(_toCategories);

  /// Replaces [serverUrl]'s cached categories with [categories].
  Future<void> replaceCategories(String serverUrl, List<Category> categories) =>
      transaction(() async {
        await (delete(cachedCategories)..where((c) => c.serverUrl.equals(serverUrl))).go();
        await batch((b) => b.insertAll(cachedCategories, [
              for (final (i, c) in categories.indexed)
                CachedCategoriesCompanion.insert(
                    serverUrl: serverUrl, id: c.id, name: c.name, grouping: c.grouping, position: i),
            ]));
      });

  /// Spliit's own list order (issue #88): calendar day, then creation
  /// time, both newest first, with an unknown creation time last. By
  /// calendar day rather than the stored value, because an expense added
  /// offline keeps the time of day it was entered while fetched ones sit
  /// at midnight. Sorted here, not in SQL, to use the same local calendar
  /// as the date sections.
  static List<ExpenseRow> _newestFirst(List<ExpenseRow> rows) {
    int day(DateTime d) => d.year * 10000 + d.month * 100 + d.day;
    return rows
      ..sort((a, b) {
        final byDay = day(b.date).compareTo(day(a.date));
        if (byDay != 0) return byDay;
        // The web's order: by the moment paid. Ties (everything this app
        // added before it kept the time is at noon) go by creation.
        final (pa, pb) = (a.paidAt, b.paidAt);
        if (pa != null && pb != null) {
          final byMoment = DateTime.parse(pb).compareTo(DateTime.parse(pa));
          if (byMoment != 0) return byMoment;
        }
        final (ca, cb) = (a.createdAt, b.createdAt);
        if (ca != null && cb != null) {
          final byCreation = cb.compareTo(ca);
          if (byCreation != 0) return byCreation;
        } else if (ca != cb) {
          return ca == null ? 1 : -1;
        }
        // Deterministic from here on; Dart's sort isn't stable.
        final byTime = b.date.compareTo(a.date);
        return byTime != 0 ? byTime : a.id.compareTo(b.id);
      });
  }

  Future<List<ExpenseRow>> expensesForGroup(String groupId) {
    return (select(expenses)
          ..where((e) => e.groupId.equals(groupId)))
        .get()
        .then(_newestFirst);
  }

  /// Same query as [expensesForGroup], as a live [Stream] instead of a
  /// one-shot [Future] (issue #47) -- emits the current rows immediately
  /// on subscribe, then again every time this group's Expenses rows
  /// change (a live refresh's [replaceServerExpenses], a locally-added
  /// [insertPending] row, [markSynced], [recordSyncFailure],
  /// [retrySyncFailure], [deleteFailedExpense]...). Lets callers
  /// (GroupScreen, BalancesScreen, StatsScreen) just subscribe once and
  /// stay current, instead of imperatively re-querying after every
  /// mutation.
  Stream<List<ExpenseRow>> watchExpensesForGroup(String groupId) {
    return (select(expenses)
          ..where((e) => e.groupId.equals(groupId)))
        .watch()
        .map(_newestFirst);
  }

  Future<List<ExpenseRow>> pendingExpenses() {
    return (select(expenses)..where((e) => e.pending.equals(true))).get();
  }

  /// How many expenses exist only on this phone, waiting to be sent or
  /// refused by the server: what signing out, or leaving [groupId], would
  /// lose.
  Future<int> unsentExpenseCount({String? groupId}) async {
    final count = expenses.id.count();
    final query = selectOnly(expenses)
      ..addColumns([count])
      ..where(groupId == null
          ? expenses.pending.equals(true)
          : expenses.pending.equals(true) & expenses.groupId.equals(groupId));
    return await query.map((row) => row.read(count)).getSingle() ?? 0;
  }

  /// Same as [pendingExpenses], scoped to one group (issue #42) and
  /// excluding rows [Outbox] has already given up retrying (issue #44,
  /// see [Expenses.syncFailed]'s own doc comment). Every group has its
  /// own server (see decisions/multi-group-design.md), and [Outbox] is
  /// constructed per-group with a single [SpliitClient] fixed to that
  /// group's server -- so [Outbox.flush] must only ever replay a
  /// group's own pending rows against its own client. Flushing with the
  /// unscoped [pendingExpenses] would also pick up another group's
  /// still-pending rows (added offline, not yet synced) and replay them
  /// against the wrong server entirely. And a syncFailed row is
  /// deliberately excluded here too -- it's still pending (hasn't
  /// synced), but automatically retrying something the server has
  /// already rejected (or that's failed repeatedly for some other
  /// reason) on every flush would just hammer it forever; a
  /// syncFailed row only gets retried again via an explicit user action
  /// ([retrySyncFailure]).
  Future<List<ExpenseRow>> pendingExpensesForGroup(String groupId) {
    return (select(expenses)
          ..where((e) =>
              e.pending.equals(true) &
              e.groupId.equals(groupId) &
              e.syncFailed.equals(false)))
        .get();
  }

  /// Marks a pending row as synced in place (issue #43), instead of the
  /// outbox deleting it outright the moment [SpliitClient.createExpense]
  /// succeeds. Deleting-then-relying-on-the-caller's-next-fetchExpenses()
  /// meant a network drop between those two calls left a genuinely-
  /// synced expense absent from the local cache -- and so missing from
  /// both the expense list and balance math -- until whatever *next*
  /// refresh happened to succeed.
  ///
  /// Switches the row's primary key from [localId] (the client-generated
  /// id it was created under) to [serverId] and clears [Expenses.pending]
  /// -- an ordinary UPDATE, not a delete+reinsert, so the row is never
  /// briefly absent. [serverId] can be the same as [localId] when
  /// [SpliitClient.createExpense] couldn't parse an id out of the
  /// server's response (see that method's own doc comment on why it can
  /// return `''`); in that case this just clears [Expenses.pending] and
  /// leaves the row under its local id until the next full
  /// [replaceServerExpenses] reconciles it -- exactly the outcome a
  /// normal successful refresh already produces today, just without the
  /// in-between gap.
  ///
  /// A pending row's documents (#123) move to [ExpenseDocuments] under
  /// [serverId], so the photos stay referenced (and their stored files
  /// kept) through the handoff (#131 review). Their ids are this device's:
  /// create gives documents new ones, which the expense details sheet reads
  /// the next time it's opened online. Without a [serverId] they stay on
  /// the row, which keeps its local id until a refresh replaces it.
  ///
  /// Its receipt photos (#124) went up before the create, so they're on
  /// the expense now: they join its documents, their files become
  /// captures, and their rows go.
  Future<void> markSynced({required String localId, required String serverId}) {
    return transaction(() async {
      final row = await (select(expenses)..where((e) => e.id.equals(localId))).getSingleOrNull();
      final sent = await attachmentsFor(localId);
      final docs = [
        if (row?.documentsJson case final json?)
          for (final d in jsonDecode(json) as List) ExpenseDocument.fromJson(d as Map<String, dynamic>),
        for (final a in sent) _documentOf(a),
      ];
      final moveDocs = row != null && docs.isNotEmpty && serverId.isNotEmpty;
      await (update(expenses)..where((e) => e.id.equals(localId))).write(
        ExpensesCompanion(
          id: Value(serverId.isNotEmpty ? serverId : localId),
          pending: const Value(false),
          documentsJson: row == null || docs.isEmpty
              ? const Value.absent()
              : Value(moveDocs ? null : jsonEncode([for (final d in docs) d.toJson()])),
          documentCount: row == null || docs.isEmpty ? const Value.absent() : Value(docs.length),
          // Its notes and rate are what was just sent (#237).
          detailsFetchedAt: Value(DateTime.now()),
          // A synced row can't also be a failed one -- clear whatever a
          // prior failed attempt (before a successful retry) left behind
          // (issue #44).
          retryCount: const Value(0),
          lastError: const Value(null),
          syncFailed: const Value(false),
        ),
      );
      if (row == null) return;
      // A list fetched before this create committed must not write its
      // now-stale copy after it (the same guard edits and deletes use).
      markExpensesChanged(row.groupId);
      await _captured(row.groupId, sent);
      if (moveDocs) await cacheExpenseDocuments(row.groupId, serverId, docs);
    });
  }

  ExpenseDocument _documentOf(ReceiptAttachmentRow a) =>
      ExpenseDocument(id: a.id, url: a.url!, width: a.width, height: a.height);

  /// [rows] are on their expense (#124): their photos become captures,
  /// kept under their URLs, and their rows go.
  Future<void> _captured(String groupId, List<ReceiptAttachmentRow> rows) async {
    if (rows.isEmpty) return;
    final now = DateTime.now();
    await batch((b) => b.insertAllOnConflictUpdate(receiptFiles, [
          for (final a in rows)
            ReceiptFilesCompanion.insert(
                url: a.url!,
                groupId: groupId,
                fileName: a.fileName,
                bytes: a.bytes,
                kind: ReceiptFileKind.capture,
                lastUsedAt: now),
        ]));
    await (delete(receiptAttachments)..where((a) => a.id.isIn([for (final a in rows) a.id]))).go();
  }

  /// Records a failed sync attempt on a still-pending row (issue #44):
  /// bumps [Expenses.retryCount], remembers the error, and sets
  /// [Expenses.syncFailed] once [Outbox.flush] has decided to stop
  /// retrying it automatically -- see that method's own doc comment for
  /// exactly when ([failed] is computed there, not here). The row stays
  /// [Expenses.pending] regardless: syncFailed only stops *automatic*
  /// retries picked up by [pendingExpensesForGroup], it doesn't mean the
  /// expense is gone or somehow no longer needs to sync.
  Future<void> recordSyncFailure({
    required String id,
    required String error,
    required int retryCount,
    required bool failed,
  }) {
    return (update(expenses)..where((e) => e.id.equals(id))).write(
      ExpensesCompanion(
        retryCount: Value(retryCount),
        lastError: Value(error),
        syncFailed: Value(failed),
      ),
    );
  }

  /// Re-queues a failed row for automatic retry (issue #44) -- backs
  /// the "Retry" action on a sync-failed expense. Clears
  /// [Expenses.syncFailed] and resets [Expenses.retryCount] to 0, so
  /// the next [Outbox.flush] picks it back up (via
  /// [pendingExpensesForGroup]) with a full fresh set of attempts, the
  /// same as a brand new offline add. [Expenses.lastError] is
  /// deliberately left alone -- still useful context ("what went wrong
  /// last time") until the next attempt overwrites it (on another
  /// failure) or clears it (on success, via [markSynced]).
  ///
  /// Only touches a row that's still pending and failed (issue #90): the
  /// expense details sheet can outlive the state it was opened in, so a
  /// stale Retry must be a no-op, not a write to a row that has since
  /// synced. Returns whether a row was requeued.
  ///
  /// [withoutReceipts] is "Sync without receipts" (#124): the photos
  /// that didn't upload are dropped first, so the expense syncs without
  /// them. The user asked, after a confirmation.
  Future<bool> retrySyncFailure(String id, {bool withoutReceipts = false}) => transaction(() async {
        final updated = await (update(expenses)..where((e) => _stillFailed(e, id))).write(
          const ExpensesCompanion(
            retryCount: Value(0),
            syncFailed: Value(false),
          ),
        );
        if (updated > 0 && withoutReceipts) {
          await (delete(receiptAttachments)..where((a) => a.expenseId.equals(id))).go();
        }
        return updated > 0;
      });

  Expression<bool> _stillFailed(Expenses e, String id) =>
      e.id.equals(id) & e.pending.equals(true) & e.syncFailed.equals(true);

  /// Discards a sync-failed row outright (issue #44) -- backs the
  /// "Discard" action on a sync-failed expense. Only safe for a row that
  /// never reached the server: deleting a synced row locally would just
  /// make it reappear on the next [replaceServerExpenses]-backed refresh,
  /// since the server still has it. So the query itself insists the row
  /// is still pending and failed (issue #90) rather than trusting the
  /// caller -- the details sheet can be stale by the time Discard is
  /// tapped. Returns whether a row was discarded.
  ///
  /// Its receipt attachments go with it (#124); their files are deleted
  /// by ReceiptCache.sweep.
  Future<bool> deleteFailedExpense(String id) => transaction(() async {
        final deleted = await (delete(expenses)..where((e) => _stillFailed(e, id))).go();
        if (deleted > 0) {
          await (delete(receiptAttachments)..where((a) => a.expenseId.equals(id))).go();
        }
        return deleted > 0;
      });

  /// One expense row, live (issue #90): emits it now and again whenever
  /// it changes, and null once it's gone -- deleted, discarded, or
  /// replaced by the server's id when a pending expense syncs (see
  /// [markSynced]). Backs the expense details sheet.
  Stream<ExpenseRow?> watchExpense(String id) =>
      (select(expenses)..where((e) => e.id.equals(id))).watchSingleOrNull();

  /// Bumped for a group each time this device changes its expenses on
  /// the server directly -- an edit or a delete (issue #90) -- so a
  /// refresh that fetched before the change can't write its now-stale
  /// list over it; see [replaceServerExpenses]. In memory only: it guards
  /// refreshes in flight, which never outlive the process.
  final Map<String, int> _expenseGenerations = {};

  /// Read this before fetching a group's expenses, and pass it to
  /// [replaceServerExpenses] as `fetchedAtGeneration`.
  int expensesGeneration(String groupId) => _expenseGenerations[groupId] ?? 0;

  /// Records that this device just changed [groupId]'s expenses on the
  /// server, outside a refresh -- see [expensesGeneration].
  void markExpensesChanged(String groupId) =>
      _expenseGenerations[groupId] = expensesGeneration(groupId) + 1;

  /// Overwrites the cached (non-pending) rows for a group with a fresh
  /// fetch from the server. Pending rows are left untouched -- they're
  /// only cleared by the outbox once the server confirms them.
  ///
  /// [fetchedAtGeneration] is the group's [expensesGeneration] from before
  /// [fresh] was fetched. If this device has edited or deleted one of the
  /// group's expenses since, [fresh] may predate that change -- a deleted
  /// expense would come back -- so nothing is written and this returns
  /// false (issue #90); the refresh that change triggers brings the
  /// current list. Checked inside the transaction, so it can't interleave
  /// with [removeDeletedExpense]'s. Omit it (joining a group, seeding
  /// tests) to always write.
  Future<bool> replaceServerExpenses(String groupId, List<Expense> fresh,
      {int? fetchedAtGeneration}) {
    return transaction(() async {
      if (fetchedAtGeneration != null &&
          fetchedAtGeneration != expensesGeneration(groupId)) {
        return false;
      }
      // What only a full read gives, kept where the activity log tells
      // which expenses changed (#237).
      final kept = {
        if (await keepsExpenseDetails(groupId))
          for (final r in await (select(expenses)
                ..where((e) =>
                    e.groupId.equals(groupId) & e.pending.equals(false) & e.detailsFetchedAt.isNotNull()))
              .get())
            r.id: r,
      };
      await (delete(expenses)
            ..where((e) => e.groupId.equals(groupId) & e.pending.equals(false)))
          .go();
      await batch((b) => b.insertAll(expenses, [
            for (final e in fresh)
              if (kept[e.id] case final old?)
                toCompanion(e).copyWith(
                    notes: Value(old.notes),
                    conversionRate: Value(old.conversionRate),
                    recurrenceJson: Value(old.recurrenceJson),
                    recurrenceRule: Value(old.recurrenceRule),
                    detailsFetchedAt: Value(old.detailsFetchedAt))
              else
                toCompanion(e),
          ]));
      await _pruneDocuments(groupId, {for (final e in fresh) e.id: e.documentCount});
      return true;
    });
  }

  /// Drops the stored documents of expenses that are gone or have none
  /// left (#123), then
  /// the stored files no document refers to any more (their files are
  /// deleted by ReceiptCache.sweep).
  ///
  /// An expense whose document count changed keeps its stored list until
  /// it's read again (#127): the list no longer counts as known (see
  /// [receiptAvailability] and the details sheet), but the files of the
  /// receipts that didn't change stay, instead of downloading again.
  Future<void> _pruneDocuments(String groupId, Map<String, int> counts) async {
    final stored = await (select(expenseDocuments)..where((d) => d.groupId.equals(groupId))).get();
    // Gone, or with no receipts left: nothing of the list is kept.
    final gone = {
      for (final d in stored)
        if ((counts[d.expenseId] ?? 0) == 0) d.expenseId,
    };
    if (gone.isNotEmpty) {
      await (delete(expenseDocuments)
            ..where((d) => d.groupId.equals(groupId) & d.expenseId.isIn(gone)))
          .go();
    }
    await _pruneReceiptFiles(groupId);
  }

  /// Drops stored files nothing refers to. Two sources refer to them: an
  /// expense's documents, and a pending expense's own (its
  /// [Expenses.documentsJson]), whose photos were uploaded and must stay
  /// viewable until it syncs (#131 review).
  Future<void> _pruneReceiptFiles(String groupId) async {
    final pending = await (select(expenses)
          ..where((e) => e.groupId.equals(groupId) & e.documentsJson.isNotNull()))
        .get();
    final pendingUrls = {
      for (final r in pending)
        for (final d in jsonDecode(r.documentsJson!) as List) (d as Map)['url'] as String,
    };
    await (delete(receiptFiles)
          ..where((f) {
            final unreferenced = f.groupId.equals(groupId) &
                f.url.isNotInQuery(selectOnly(expenseDocuments)..addColumns([expenseDocuments.url]));
            return pendingUrls.isEmpty ? unreferenced : unreferenced & f.url.isNotIn(pendingUrls);
          }))
        .go();
  }

  /// Whether a refresh keeps [groupId]'s expense details (#237): only a
  /// favorite's, which the receipt downloader keeps current from the
  /// activity log, and not on a server without one ([noActivityLog]).
  Future<bool> keepsExpenseDetails(String groupId) async {
    final row = await groupRow(groupId);
    return row?.organization == GroupOrganization.favorite && row?.receiptDownloadProblem != noActivityLog;
  }

  /// The ReceiptDownloadProblem name for a server without an activity log.
  static const noActivityLog = 'noActivityLog';

  /// Marks [groupId]'s synced expenses' details unknown, or only those
  /// in [ids], so they're read again (#237): changed since they were read.
  Future<void> forgetExpenseDetails(String groupId, {Iterable<String>? ids}) =>
      (update(expenses)
            ..where((e) {
              final synced = e.groupId.equals(groupId) & e.pending.equals(false);
              return ids == null ? synced : synced & e.id.isIn(ids);
            }))
          .write(const ExpensesCompanion(detailsFetchedAt: Value(null)));

  /// First and last expense date per group, in one query: what the group
  /// list shows under each name (#55). Reading every group's whole expense
  /// list to find two values made the list scale with total history.
  Future<Map<String, ({DateTime first, DateTime last})>> groupExpenseSpans() async {
    final first = expenses.date.min();
    final last = expenses.date.max();
    final query = selectOnly(expenses)
      ..addColumns([expenses.groupId, first, last])
      ..groupBy([expenses.groupId]);
    final rows = await query.get();
    return {
      for (final row in rows)
        if ((row.read(first), row.read(last)) case (final a?, final b?))
          row.read(expenses.groupId)!: (
            first: dateOnlyFromStorage(a),
            last: dateOnlyFromStorage(b),
          ),
    };
  }

  /// [groupId]'s synced expenses whose details aren't known (#237),
  /// newest first.
  Future<List<String>> expensesWithUnknownDetails(String groupId) async {
    final rows = await (select(expenses)
          ..where((e) =>
              e.groupId.equals(groupId) & e.pending.equals(false) & e.detailsFetchedAt.isNull()))
        .get();
    return [for (final r in _newestFirst(rows)) r.id];
  }

  /// Stores what only reading [fresh] in full gives (#237): its notes,
  /// rate and documents, marking its details as known. The document count
  /// follows the documents read: the list's may be older, and the stored
  /// list counts only while the two match. Only on a synced row; a
  /// pending one keeps its own. The next refresh clears them again, as
  /// the list doesn't send them, unless [keepsExpenseDetails].
  ///
  /// [fetchedAtGeneration] is [groupId]'s [expensesGeneration] from before
  /// the full read started. If this device edited or deleted an expense
  /// meanwhile, the read may predate that change and is dropped, like a
  /// stale list snapshot.
  Future<void> cacheExpenseDetails(String groupId, Expense fresh,
      {DateTime? at, int? fetchedAtGeneration}) {
    return transaction(() async {
      if (fetchedAtGeneration != null &&
          fetchedAtGeneration != expensesGeneration(groupId)) {
        return;
      }
      final updated = await (update(expenses)
            ..where((e) => e.id.equals(fresh.id) & e.pending.equals(false)))
          .write(ExpensesCompanion(
        notes: Value(fresh.notes),
        conversionRate: Value(fresh.conversionRate),
        conversionSource: Value(fresh.conversionSource?.wireValue),
        paidAt: Value(fresh.instant?.toUtc().toIso8601String()),
        timeZone: Value(fresh.timeZone),
        recurringSeriesId: Value(fresh.recurringSeriesId),
        recurringSeriesStatus: Value(fresh.recurringSeriesStatus),
        recurrenceRule: Value(fresh.recurrenceRule.wireValue),
        recurrenceJson: Value(fresh.recurrence == null
            ? null
            : jsonEncode(fresh.recurrence!.toJson())),
        documentCount: Value(fresh.documents.length),
        detailsFetchedAt: Value(at ?? DateTime.now()),
      ));
      if (updated > 0) await cacheExpenseDocuments(groupId, fresh.id, fresh.documents);
    });
  }

  /// Writes a successful edit's own values back to the cached row, in one
  /// step. The expense list doesn't carry notes or the rate, so waiting for
  /// the next refresh would leave the old copy on screen -- and if that
  /// refresh failed, the edit would look lost even though the server kept
  /// it. Callers mark the group changed themselves (before this, so a
  /// concurrent refresh is refused even if this write fails).
  Future<void> cacheEditedExpense(Expense edited) {
    return (update(expenses)
          ..where((e) => e.id.equals(edited.id) & e.pending.equals(false)))
      .write(toCompanion(edited));
  }

  /// Stores the documents an expense was just read with (#123), replacing
  /// whatever was stored for it, and drops the files of any it no longer
  /// has (a receipt swapped on the web, #130 review).
  Future<void> cacheExpenseDocuments(String groupId, String expenseId, List<ExpenseDocument> docs) {
    return transaction(() async {
      await (delete(expenseDocuments)..where((d) => d.expenseId.equals(expenseId))).go();
      await batch((b) => b.insertAll(expenseDocuments, [
            for (final (i, d) in docs.indexed)
              ExpenseDocumentsCompanion.insert(
                expenseId: expenseId,
                groupId: groupId,
                id: d.id,
                url: d.url,
                width: d.width,
                height: d.height,
                fileName: Value(d.fileName),
                contentType: Value(d.contentType),
                position: i,
              ),
          ]));
      await _pruneReceiptFiles(groupId);
    });
  }

  /// An expense's stored documents, in order, live.
  Stream<List<ExpenseDocument>> watchExpenseDocuments(String expenseId) => (select(expenseDocuments)
        ..where((d) => d.expenseId.equals(expenseId))
        ..orderBy([(d) => OrderingTerm.asc(d.position)]))
      .watch()
      .map((rows) => [
            for (final r in rows)
              ExpenseDocument(
                  id: r.id,
                  url: r.url,
                  width: r.width,
                  height: r.height,
                  fileName: r.fileName,
                  contentType: r.contentType),
          ]);

  /// The stored file for a receipt URL, if any.
  Future<ReceiptFileRow?> receiptFile(String url) =>
      (select(receiptFiles)..where((f) => f.url.equals(url))).getSingleOrNull();

  Future<void> saveReceiptFile(ReceiptFilesCompanion row) =>
      into(receiptFiles).insertOnConflictUpdate(row);

  Future<void> touchReceiptFile(String url, DateTime at) =>
      (update(receiptFiles)..where((f) => f.url.equals(url)))
          .write(ReceiptFilesCompanion(lastUsedAt: Value(at)));

  /// Every stored receipt file, least recently used first.
  Future<List<ReceiptFileRow>> allReceiptFiles() =>
      (select(receiptFiles)..orderBy([(f) => OrderingTerm.asc(f.lastUsedAt)])).get();

  Future<void> deleteReceiptFiles(Iterable<String> urls) =>
      (delete(receiptFiles)..where((f) => f.url.isIn(urls))).go();

  /// A pending expense's receipt photos (#124), oldest first.
  Future<List<ReceiptAttachmentRow>> attachmentsFor(String expenseId) =>
      (select(receiptAttachments)
            ..where((a) => a.expenseId.equals(expenseId))
            ..orderBy([(a) => OrderingTerm.asc(a.createdAt)]))
          .get();

  /// [attachmentsFor], live.
  Stream<List<ReceiptAttachmentRow>> watchAttachments(String expenseId) =>
      (select(receiptAttachments)
            ..where((a) => a.expenseId.equals(expenseId))
            ..orderBy([(a) => OrderingTerm.asc(a.createdAt)]))
          .watch();

  Future<void> updateAttachment(String id, ReceiptAttachmentsCompanion changes) =>
      (update(receiptAttachments)..where((a) => a.id.equals(id))).write(changes);

  /// An expense's stored document list counts as known only while it
  /// matches the list's count (for `e`, an expense row).
  static const _listKnown = 'e.document_count = '
      '(SELECT COUNT(*) FROM expense_documents k WHERE k.expense_id = e.id)';

  /// [groupId]'s synced expenses with receipts (#127).
  Future<List<String>> expensesWithReceipts(String groupId) async {
    final rows = await (select(expenses)
          ..where((e) =>
              e.groupId.equals(groupId) & e.pending.equals(false) & e.documentCount.isBiggerThanValue(0)))
        .get();
    return [for (final r in rows) r.id];
  }

  /// Remembers that [groupId] refreshed from the server (#301).
  Future<void> setGroupRefreshed(String groupId, {DateTime? at}) =>
      (update(groups)..where((g) => g.id.equals(groupId)))
          .write(GroupsCompanion(refreshedAt: Value(at ?? DateTime.now())));

  /// Remembers the newest activity-log entry a complete check of
  /// [groupId]'s receipt lists saw (#127).
  Future<void> setReceiptsChecked(String groupId, {required String activityId, required DateTime at}) =>
      (update(groups)..where((g) => g.id.equals(groupId))).write(GroupsCompanion(
          receiptsCheckedActivityId: Value(activityId), receiptsCheckedAt: Value(at)));

  /// Remembers where the notification poll got to in [groupId]'s activity
  /// log: [activityId] is the newest entry it has told the user about, or
  /// null for "seen up to [at]" (opening the group says that).
  Future<void> setNotificationsChecked(
          String groupId, {String? activityId, required DateTime at}) =>
      (update(groups)..where((g) => g.id.equals(groupId))).write(GroupsCompanion(
          notificationsCheckedActivityId: Value(activityId),
          notificationsCheckedAt: Value(at)));

  /// Marks [groupId]'s activity log as seen up to [at], the time of the
  /// newest entry on screen ([activityId]), so a change the user is looking
  /// at isn't notified about later. By the server's clock, not the phone's:
  /// one running fast would skip what comes next. Never moves the mark
  /// back.
  Future<void> markGroupSeen(String groupId,
          {String? activityId, required DateTime at}) =>
      (update(groups)
            ..where((g) =>
                g.id.equals(groupId) &
                (g.notificationsCheckedAt.isNull() |
                    g.notificationsCheckedAt.isSmallerThanValue(at))))
          .write(GroupsCompanion(
              notificationsCheckedActivityId: Value(activityId),
              notificationsCheckedAt: Value(at)));

  /// Forgets where the notification poll got to in [groupId]: the next one
  /// starts from the newest entry it finds, without notifying.
  Future<void> forgetGroupSeen(String groupId) =>
      (update(groups)..where((g) => g.id.equals(groupId))).write(
          const GroupsCompanion(
              notificationsCheckedActivityId: Value(null),
              notificationsCheckedAt: Value(null)));

  /// How many of [groupId]'s receipts are known, and how many of those
  /// are stored on this device (#127). Known: each synced expense's count
  /// from the list; stored: documents read in full whose file is here.
  Future<({int total, int available})> receiptAvailability(String groupId) async {
    final total = await customSelect(
      'SELECT COALESCE(SUM(document_count), 0) AS n FROM expenses '
      'WHERE group_id = ? AND pending = 0',
      variables: [Variable(groupId)],
      readsFrom: {expenses},
    ).getSingle();
    final available = await customSelect(
      'SELECT COUNT(*) AS n FROM expense_documents d '
      'JOIN expenses e ON e.id = d.expense_id AND e.pending = 0 '
      'WHERE d.group_id = ? AND d.url IN (SELECT url FROM receipt_files) AND $_listKnown',
      variables: [Variable(groupId)],
      readsFrom: {expenseDocuments, expenses, receiptFiles},
    ).getSingle();
    return (total: total.read<int>('n'), available: available.read<int>('n'));
  }

  /// [groupId]'s synced expenses whose documents aren't known yet (#127):
  /// counted by the list, not read in full, or changed since.
  Future<List<String>> expensesWithUnreadDocuments(String groupId) async {
    final rows = await customSelect(
      'SELECT e.id AS id FROM expenses e WHERE e.group_id = ? AND e.pending = 0 '
      'AND e.document_count > 0 AND e.document_count != '
      '(SELECT COUNT(*) FROM expense_documents d WHERE d.expense_id = e.id)',
      variables: [Variable(groupId)],
      readsFrom: {expenses, expenseDocuments},
    ).get();
    return [for (final r in rows) r.read<String>('id')];
  }

  /// The URLs of [groupId]'s known documents that aren't stored here, in
  /// the list's order.
  Future<List<String>> receiptUrlsNotStored(String groupId) async {
    final rows = await customSelect(
      'SELECT DISTINCT d.url AS url FROM expense_documents d '
      'JOIN expenses e ON e.id = d.expense_id AND e.pending = 0 '
      'WHERE d.group_id = ? AND d.url NOT IN (SELECT url FROM receipt_files) AND $_listKnown '
      'ORDER BY e.date DESC, d.position',
      variables: [Variable(groupId)],
      readsFrom: {expenseDocuments, expenses, receiptFiles},
    ).get();
    return [for (final r in rows) r.read<String>('url')];
  }

  /// Makes the stored files of [groupId]'s known documents favorite
  /// downloads (#127): a receipt opened earlier needn't download again.
  Future<void> keepGroupReceipts(String groupId) => (update(receiptFiles)
        ..where((f) =>
            f.groupId.equals(groupId) &
            f.kind.equalsValue(ReceiptFileKind.viewing) &
            f.url.isInQuery(selectOnly(expenseDocuments)
              ..addColumns([expenseDocuments.url])
              ..where(expenseDocuments.groupId.equals(groupId)))))
      .write(const ReceiptFilesCompanion(kind: Value(ReceiptFileKind.favorite)));

  /// Unfavoriting (#127): [groupId]'s favorite downloads become viewing
  /// cache, evicted like any other.
  Future<void> releaseGroupReceipts(String groupId) => (update(receiptFiles)
        ..where((f) => f.groupId.equals(groupId) & f.kind.equalsValue(ReceiptFileKind.favorite)))
      .write(const ReceiptFilesCompanion(kind: Value(ReceiptFileKind.viewing)));

  Future<void> setReceiptDownloadProblem(String groupId, String? problem) =>
      (update(groups)..where((g) => g.id.equals(groupId)))
          .write(GroupsCompanion(receiptDownloadProblem: Value(problem)));

  /// Bytes held by photos not uploaded yet (#124), which count toward
  /// the receipt storage limit but are never evicted.
  Future<int> attachmentBytes() async =>
      (await select(receiptAttachments).get()).fold<int>(0, (sum, a) => sum + a.bytes);

  /// Every attachment's file name, which ReceiptCache.sweep must keep.
  Future<Set<String>> attachmentFileNames() async =>
      {for (final a in await select(receiptAttachments).get()) a.fileName};

  /// Every file ReceiptCache.sweep must keep: stored receipts' and pending
  /// photos'. One statement, so one snapshot: a sync that makes a photo a
  /// capture (insert its receipt row, delete its attachment row) between
  /// two separate reads would hide it from both (#138 review).
  Future<Set<String>> keptReceiptFileNames() async => {
        for (final row in await customSelect(
          'SELECT file_name FROM receipt_files UNION SELECT file_name FROM receipt_attachments',
          readsFrom: {receiptFiles, receiptAttachments},
        ).get())
          row.read<String>('file_name'),
      };

  /// Removes an expense the server has confirmed deleted (issue #90), and
  /// marks the group's expenses changed first, in the same transaction,
  /// so a refresh already in flight can't bring it back (see
  /// [replaceServerExpenses]). Only a synced row: a pending one never
  /// reached the server.
  Future<void> removeDeletedExpense(String groupId, String id) {
    return transaction(() async {
      markExpensesChanged(groupId);
      await (delete(expenses)..where((e) => e.id.equals(id) & e.pending.equals(false)))
          .go();
      await (delete(expenseDocuments)..where((d) => d.expenseId.equals(id))).go();
      await _pruneReceiptFiles(groupId);
    });
  }

  /// Inserts a locally-created expense as pending, to be replayed by the
  /// outbox. [localId] should be a locally-generated unique id (a uuid) --
  /// it's replaced with the server's real id once synced.
  /// [addedByParticipantId] is who to credit when it's replayed; see
  /// [Expenses.addedByParticipantId].
  ///
  /// [attachments] are its photos that aren't uploaded yet (#124), stored
  /// with it.
  Future<void> insertPending(Expense e,
      {String? addedByParticipantId, List<ReceiptAttachmentsCompanion> attachments = const []}) {
    return transaction(() async {
      await into(expenses).insert(toCompanion(e)
          .copyWith(addedByParticipantId: Value(addedByParticipantId)));
      await batch((b) => b.insertAll(receiptAttachments, attachments));
    });
  }

  ExpensesCompanion toCompanion(Expense e) => ExpensesCompanion.insert(
        id: e.id,
        groupId: e.groupId,
        title: e.title,
        amountCents: e.amountCents,
        paidBy: e.paidBy,
        paidForJson: jsonEncode(e.paidFor.map((s) => s.toJson()).toList()),
        splitMode: Value(e.splitModeWireValue),
        categoryId: Value(e.categoryId),
        paidBySplitMode: Value(e.paidBySplitModeWireValue),
        paidByListJson: e.paidByList.isEmpty
            ? const Value.absent()
            : Value(jsonEncode(e.paidByList.map((s) => s.toJson()).toList())),
        isMultiPayer: Value(e.isMultiPayer),
        version: Value(e.version),
        canEdit: Value(e.canEdit),
        canDelete: Value(e.canDelete),
        canManageRecurrence: Value(e.canManageRecurrence),
        recurringSeriesId: Value(e.recurringSeriesId),
        recurringSeriesStatus: Value(e.recurringSeriesStatus),
        recurrenceJson: Value(
            e.recurrence == null ? null : jsonEncode(e.recurrence!.toJson())),
        paidAt: Value(e.instant?.toUtc().toIso8601String()),
        timeZone: Value(e.timeZone),
        conversionSource: Value(e.conversionSource?.wireValue),
        formerParticipantsJson: Value(e.formerParticipants.isEmpty
            ? null
            : jsonEncode([for (final p in e.formerParticipants) p.toJson()])),
        itemsJson: e.items.isEmpty
            ? const Value.absent()
            : Value(jsonEncode(e.items.map((i) => i.toJson()).toList())),
        itemizedRemainderJson: e.itemizedRemainder == null
            ? const Value.absent()
            : Value(jsonEncode(e.itemizedRemainder!.toJson())),
        category: Value(e.category),
        notes: Value(e.notes),
        date: dateOnlyForStorage(e.date),
        isSettlement: Value(e.isSettlement),
        recurrenceRule: Value(e.recurrenceRule.wireValue),
        originalAmountCents: Value(e.originalAmountCents),
        originalCurrency: Value(e.originalCurrency),
        conversionRate: Value(e.conversionRate),
        pending: Value(e.pending),
        createdAt: Value(e.createdAt),
        documentCount: Value(e.documentCount),
        documentsJson: Value(e.pending && e.documents.isNotEmpty
            ? jsonEncode([for (final d in e.documents) d.toJson()])
            : null),
        detailsFetchedAt: Value(e.detailsFetchedAt),
      );

  /// Device-local organization, never sent to the server or changed by refresh.
  Future<void> setGroupOrganization(
          String id, GroupOrganization organization) =>
      (update(groups)..where((g) => g.id.equals(id))).write(
        GroupsCompanion(organization: Value(organization)),
      );

  /// Refreshes server data while leaving device-local preferences untouched.
  Future<void> cacheGroup(Group g) {
    return into(groups).insertOnConflictUpdate(GroupsCompanion.insert(
      id: g.id,
      // Omit an unknown timestamp on refresh, preserving a previously known one.
      createdAt:
          g.createdAt == null ? const Value.absent() : Value(g.createdAt),
      name: g.name,
      currency: displayCurrencySymbol(g.currencyCode, g.currency),
      information: Value(g.information),
      currencyCode: Value(g.currencyCode),
      participantsJson:
          Value(jsonEncode(g.participants.map((p) => p.toJson()).toList())),
      serverArchived: Value(g.archived),
      groupType: Value(g.groupType),
      role: g.role == null ? const Value.absent() : Value(g.role),
      emoji: Value(g.emoji),
      color: Value(g.color),
      ledgerId: g.ledgerId == null ? const Value.absent() : Value(g.ledgerId),
      scheduledDeletionAt: Value(g.scheduledDeletionAt),
      defaultEntryCurrencyCode: Value(g.defaultEntryCurrencyCode),
      memberCount: Value(g.memberCount),
      membersJson: Value(jsonEncode(g.members.map((m) => m.toJson()).toList())),
      // Cloud tells us which ledger participant belongs to this account,
      // so the old "Who are you?" guess is replaced by the real identity.
      activeParticipantId: g.currentParticipantId == null
          ? const Value.absent()
          : Value(g.currentParticipantId),
    ));
  }

  /// Upserts the smaller row the cloud group list returns, without
  /// clobbering the full participant/member roster a group's own fetch
  /// already cached. New rows are joined (given [openedAt], or now) so
  /// they appear in the list straight away.
  Future<void> cacheGroupSummary(Group g,
      {required String serverUrl, DateTime? openedAt}) async {
    final existing = await groupRow(g.id);
    if (existing == null) {
      await cacheGroup(g);
      await recordGroupOpened(g.id,
          serverUrl: serverUrl, at: openedAt ?? DateTime.now());
      return;
    }
    await (update(groups)..where((row) => row.id.equals(g.id))).write(
      GroupsCompanion(
        name: Value(g.name),
        currency: Value(g.currency),
        information: Value(g.information),
        currencyCode: Value(g.currencyCode),
        createdAt:
            g.createdAt == null ? const Value.absent() : Value(g.createdAt),
        serverArchived: Value(g.archived),
        groupType: Value(g.groupType),
        role: g.role == null ? const Value.absent() : Value(g.role),
        emoji: Value(g.emoji),
        color: Value(g.color),
        ledgerId:
            g.ledgerId == null ? const Value.absent() : Value(g.ledgerId),
        scheduledDeletionAt: Value(g.scheduledDeletionAt),
        memberCount: Value(g.memberCount),
        // The summary's account sample is deliberately not written over a
        // group's full participant/member roster from its own fetch.
        activeParticipantId: g.currentParticipantId == null
            ? const Value.absent()
            : Value(g.currentParticipantId),
      ),
    );
  }

  Group _groupFromRow(GroupRow row) => Group(
        id: row.id,
        createdAt: row.createdAt,
        name: row.name,
        information: row.information,
        currency: displayCurrencySymbol(row.currencyCode, row.currency),
        currencyCode: row.currencyCode,
        // Sorted again: a group cached before #218 kept the server's order.
        participants: participantsByName(
            (jsonDecode(row.participantsJson) as List)
                .map((p) => Participant.fromJson(p as Map<String, dynamic>))),
        archived: row.serverArchived,
        emoji: row.emoji,
        color: row.color,
        ledgerId: row.ledgerId,
        groupType: row.groupType,
        role: row.role,
        currentParticipantId: row.activeParticipantId,
        members: [
          for (final m in (jsonDecode(row.membersJson) as List))
            GroupMember.fromJson(m as Map<String, dynamic>),
        ],
        memberCount: row.memberCount,
        scheduledDeletionAt: row.scheduledDeletionAt,
        defaultEntryCurrencyCode: row.defaultEntryCurrencyCode,
        balanceAdjustments: {
          for (final MapEntry(:key, :value)
              in (jsonDecode(row.balanceAdjustmentsJson) as Map<String, dynamic>)
                  .entries)
            key: (value as num).round(),
        },
      );

  /// Sets what [Group.balanceAdjustments] says, if it changed.
  Future<void> setBalanceAdjustments(String groupId, Map<String, int> byId) {
    final json = jsonEncode({
      for (final id in byId.keys.toList()..sort())
        if (byId[id] != 0) id: byId[id],
    });
    return (update(groups)
          ..where((g) =>
              g.id.equals(groupId) &
              g.balanceAdjustmentsJson.equals(json).not()))
        .write(GroupsCompanion(balanceAdjustmentsJson: Value(json)));
  }

  /// The last-cached group, or null if we've never successfully fetched
  /// it (e.g. first-ever launch happens to be offline).
  Future<Group?> cachedGroup(String groupId) async {
    final row = await (select(groups)..where((g) => g.id.equals(groupId)))
        .getSingleOrNull();
    if (row == null) return null;
    return _groupFromRow(row);
  }

  /// Same data as [cachedGroup], as a live [Stream] instead of a
  /// one-shot [Future] (issue #47) -- emits the current cached group
  /// (or null) immediately on subscribe, then again every time this
  /// group's Groups row changes, e.g. [cacheGroup] after a live
  /// [SpliitClient.fetchGroup] refresh, or a settings-screen save.
  /// Lets GroupScreen subscribe once instead of separately loading from
  /// cache on start *and* adopting GroupSettingsScreen's popped result.
  Stream<Group?> watchCachedGroup(String groupId) {
    return (select(groups)..where((g) => g.id.equals(groupId)))
        .watchSingleOrNull()
        .map((row) => row == null ? null : _groupFromRow(row));
  }

  /// The raw cached row for a group, including the multi-group columns
  /// ([GroupRow.serverUrl], [GroupRow.activeParticipantId],
  /// [GroupRow.lastOpenedAt]) that [cachedGroup] doesn't expose since it
  /// only ever returns the [Group] model. Null if this group has never
  /// been cached.
  Future<GroupRow?> groupRow(String groupId) {
    return (select(groups)..where((g) => g.id.equals(groupId)))
        .getSingleOrNull();
  }

  /// Every group this device has joined, most-recently-opened first --
  /// backs the group list screen and (via [mostRecentlyOpenedGroup]) the
  /// launch-straight-into-the-last-group fast path. Filtered to rows
  /// with a [GroupRow.lastOpenedAt] because that's set exactly when
  /// [recordGroupOpened] runs, i.e. exactly when a group is actually
  /// "joined" in the multi-group sense -- excludes a stray legacy row
  /// that predates multi-group support and hasn't been through the
  /// startup migration yet.
  Future<List<GroupRow>> allJoinedGroups() {
    return (select(groups)
          ..where((g) => g.lastOpenedAt.isNotNull())
          ..orderBy([(g) => OrderingTerm.desc(g.lastOpenedAt)]))
        .get();
  }

  /// The single most-recently-opened group, or null if none has ever
  /// been opened (fresh install, or every group has been left) -- what
  /// main.dart's launch-straight-in fast path reads. Archived groups are excluded.
  Future<GroupRow?> mostRecentlyOpenedGroup() {
    return (select(groups)
          ..where((g) =>
              g.lastOpenedAt.isNotNull() &
              g.organization.equals(GroupOrganization.archived.name).not())
          ..orderBy([(g) => OrderingTerm.desc(g.lastOpenedAt)])
          ..limit(1))
        .getSingleOrNull();
  }

  /// Marks [groupId] as opened on [serverUrl] just now -- call after
  /// every successful join and every time an already-joined group is
  /// opened from the list, online or offline. Deliberately a plain
  /// `update()` (touching only these two columns) rather than
  /// [cacheGroup]'s insertOnConflictUpdate: this has to be safe to call
  /// even when there's no live [Group] to cache yet (right before the
  /// join flow's first fetchGroup) or when offline (opening a cached
  /// group with no live data to refresh), and must never clobber a
  /// cached name/currency/participants that this call knows nothing
  /// about. The row must already exist -- callers create it with
  /// [cacheGroup] first if it might not (see the join flow).
  /// [at] defaults to now; overridable so callers (tests, mainly) can
  /// pass explicit, distinct timestamps -- drift's default DateTime
  /// storage is second-granularity, so two real `DateTime.now()` calls
  /// made back-to-back in the same test can tie, which is exactly the
  /// kind of flakiness this parameter exists to avoid without changing
  /// how it's actually called in the app itself.
  Future<void> recordGroupOpened(String groupId,
      {required String serverUrl, DateTime? at}) {
    return (update(groups)..where((g) => g.id.equals(groupId))).write(
      GroupsCompanion(
          serverUrl: Value(serverUrl),
          lastOpenedAt: Value(at ?? DateTime.now())),
    );
  }

  /// Sets (or, with null, clears) this device's chosen active
  /// participant for [groupId] -- see resolveActiveParticipant in
  /// lib/services/active_user.dart for how this gets populated and read
  /// back.
  Future<void> setActiveParticipant(String groupId, String? participantId) {
    return (update(groups)..where((g) => g.id.equals(groupId)))
        .write(GroupsCompanion(activeParticipantId: Value(participantId)));
  }

  /// Sets (or, with null, clears) this device's remembered "Paid for"
  /// split for [groupId] (issue #29) -- see [DefaultSplit] and the
  /// [Groups.defaultSplitMode]/[Groups.defaultSplitSharesJson] column
  /// docs. Callers should only pass non-null after a save has actually
  /// succeeded -- a split remembered from a save the server rejected
  /// would go on prefilling expenses that never happened.
  Future<void> setDefaultSplit(String groupId, DefaultSplit? split) {
    return (update(groups)..where((g) => g.id.equals(groupId)))
        .write(GroupsCompanion(
      defaultSplitMode: Value(split?.splitMode.wireValue),
      defaultSplitSharesJson:
          Value(split?.shares == null ? null : jsonEncode(split!.shares)),
    ));
  }

  /// This device's remembered "Paid for" split for [groupId], or null if
  /// nothing's been remembered (including: the group has never been
  /// cached at all). Doesn't check [DefaultSplit.appliesTo] against the
  /// group's current participants -- that's the caller's job, since only
  /// the caller has an up-to-date participant list to check against.
  Future<DefaultSplit?> defaultSplitFor(String groupId) async {
    final row = await groupRow(groupId);
    final mode = row?.defaultSplitMode;
    if (mode == null) return null;
    final sharesJson = row!.defaultSplitSharesJson;
    return DefaultSplit(
      splitMode: SplitModeWire.fromWire(mode),
      shares: sharesJson == null
          ? null
          : (jsonDecode(sharesJson) as Map<String, dynamic>)
              .map((k, v) => MapEntry(k, (v as num).round())),
    );
  }

  /// Removes a group and all its cached expenses from this device --
  /// local only, never touches the server (there's no "leave group" API
  /// call; this just forgets it locally). Transactional so a group's
  /// expenses can never outlive its Groups row, or vice versa, if this
  /// is interrupted partway.
  Future<void> leaveGroup(String groupId) {
    return transaction(() async {
      await (delete(expenses)..where((e) => e.groupId.equals(groupId))).go();
      await (delete(expenseDocuments)..where((d) => d.groupId.equals(groupId))).go();
      await (delete(receiptFiles)..where((f) => f.groupId.equals(groupId))).go();
      await (delete(receiptAttachments)..where((a) => a.groupId.equals(groupId))).go();
      await (delete(groups)..where((g) => g.id.equals(groupId))).go();
    });
  }

  /// Removes every cached group and expense -- used when the signed-in
  /// account changes, so one account's data never shows under another.
  Future<void> clearAllGroups() {
    return transaction(() async {
      await delete(expenses).go();
      await delete(expenseDocuments).go();
      await delete(receiptFiles).go();
      await delete(receiptAttachments).go();
      await delete(groups).go();
    });
  }

  Expense rowToExpense(ExpenseRow row) => Expense(
        id: row.id,
        groupId: row.groupId,
        title: row.title,
        amountCents: row.amountCents,
        paidBy: row.paidBy,
        paidFor: (jsonDecode(row.paidForJson) as List)
            .map((s) => ExpenseShare.fromJson(s as Map<String, dynamic>))
            .toList(),
        splitMode: SplitModeWire.fromWire(row.splitMode),
        splitModeTag: row.splitMode,
        paidBySplitModeTag: row.paidBySplitMode,
        categoryId: row.categoryId,
        paidByList: [
          if (row.paidByListJson != null)
            for (final p in (jsonDecode(row.paidByListJson!) as List))
              ExpenseShare.fromJson(p as Map<String, dynamic>),
        ],
        paidBySplitMode: SplitModeWire.fromWire(row.paidBySplitMode),
        isMultiPayer: row.isMultiPayer,
        version: row.version,
        canEdit: row.canEdit,
        canDelete: row.canDelete,
        canManageRecurrence: row.canManageRecurrence,
        recurringSeriesId: row.recurringSeriesId,
        recurringSeriesStatus: row.recurringSeriesStatus,
        recurrence: RecurrenceConfig.fromJson(
            row.recurrenceJson == null ? null : jsonDecode(row.recurrenceJson!)),
        instant: DateTime.tryParse(row.paidAt ?? ''),
        timeZone: row.timeZone,
        conversionSource: ConversionSource.fromWire(row.conversionSource),
        formerParticipants: [
          if (row.formerParticipantsJson case final json?)
            for (final p in jsonDecode(json) as List)
              Participant.fromJson(p as Map<String, dynamic>),
        ],
        items: [
          if (row.itemsJson != null)
            for (final i in (jsonDecode(row.itemsJson!) as List))
              ExpenseItem.fromJson(i as Map<String, dynamic>),
        ],
        itemizedRemainder: row.itemizedRemainderJson == null
            ? null
            : ExpenseItemizedRemainder.fromJson(
                jsonDecode(row.itemizedRemainderJson!) as Map<String, dynamic>),
        category: row.category,
        notes: row.notes,
        date: dateOnlyFromStorage(row.date),
        isSettlement: row.isSettlement,
        recurrenceRule: RecurrenceRuleWire.fromWire(row.recurrenceRule),
        originalAmountCents: row.originalAmountCents,
        originalCurrency: row.originalCurrency,
        conversionRate: row.conversionRate,
        pending: row.pending,
        syncFailed: row.syncFailed,
        lastError: row.lastError,
        createdAt: row.createdAt,
        documentCount: row.documentCount,
        detailsFetchedAt: row.detailsFetchedAt,
        documents: [
          for (final d in (row.documentsJson == null ? const [] : jsonDecode(row.documentsJson!) as List))
            ExpenseDocument.fromJson(d as Map<String, dynamic>),
        ],
      );
}
