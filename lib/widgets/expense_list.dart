import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../l10n/context_l10n.dart';
import '../l10n/category_names.dart';
import '../models/category.dart';
import '../models/expense.dart';
import '../models/group.dart';
import '../services/expense_shares.dart';
import '../services/participant_names.dart';
import '../services/expense_date_group.dart';
import '../utils/date_format.dart';
import '../theme.dart';
import '../utils/money.dart';
import '../utils/spoken.dart';
import 'caption_icon.dart';
import 'money.dart';
import 'category_icon.dart';
import 'grouped_section.dart';
import 'participant_colors.dart';
import 'bottom_inset.dart';
import 'text_scaled.dart';

/// Expenses in date sections (issue #88), each a grouped card under its
/// caption (#185), built lazily. Shared by the Expenses tab and search
/// (issue #39), so a search result looks and sits exactly as it does in
/// the full list.
class ExpenseDateList extends StatelessWidget {
  const ExpenseDateList({
    super.key,
    required this.expenses,
    required this.currency,
    required this.decimalDigits,
    required this.categoryFor,
    required this.onTap,
    this.participants = const [],
    this.activeUserId,
    this.keyboardDismissBehavior = ScrollViewKeyboardDismissBehavior.manual,
    this.bottomPadding = 0,
    this.header,
  });

  /// Newest first, as the db returns them.
  final List<Expense> expenses;
  final String currency;

  /// The group's [Group.decimalDigits]: amounts are in its smallest unit.
  final int decimalDigits;
  final Category Function(int id) categoryFor;
  final void Function(Expense) onTap;

  /// The group's people: who is on each expense is named from here, and
  /// whether an expense is split between everyone.
  final List<Participant> participants;

  /// This device's participant: "you" in place of the name, the dot's
  /// colour, and what you lent or owe.
  final String? activeUserId;
  final ScrollViewKeyboardDismissBehavior keyboardDismissBehavior;

  /// Room under the last card, so a floating button doesn't cover its
  /// amount.
  final double bottomPadding;

  /// Above the first section, scrolling with the list.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    // Each row is an ExpenseDateGroup caption or an expense, with where
    // it sits in its section's card.
    final rows = <Object>[
      if (header case final header?) header,
      for (final (group, expenses) in groupExpensesByDate(
        expenses,
        today: DateTime.now(),
        firstWeekday: firstWeekdayFor(View.of(context).platformDispatcher.locale),
      )) ...[
        group,
        for (var i = 0; i < expenses.length; i++)
          (expenses[i], i == 0, i == expenses.length - 1),
      ],
    ];
    // The names a row can show, including people who have since left the
    // group, who are still named on the expense itself.
    final names = participantNamesOf(participants, expenses);
    final present = {for (final p in participants) p.id};
    final colors = participantColors(
        [...participants, ..._leftPeople(expenses, present)], activeUserId);
    return GroupedScrollClip(
        child: ListView.builder(
      keyboardDismissBehavior: keyboardDismissBehavior,
      padding: withBottomInset(context, EdgeInsets.only(top: 16, bottom: bottomPadding)),
      itemCount: rows.length,
      itemBuilder: (context, i) {
        final row = rows[i];
        if (row is Widget) return row;
        if (row is ExpenseDateGroup) return _sectionHeader(context, row);
        final (e, first, last) = row as (Expense, bool, bool);
        return GroupedItem(
          first: first,
          last: last,
          // Past the category icon, under the title.
          dividerIndent: 72,
          child: ExpenseTile(
            expense: e,
            category: categoryFor(e.category),
            currency: currency,
            decimalDigits: decimalDigits,
            names: names,
            groupPersonIds: present,
            activeUserId: activeUserId,
            dotColor: e.isMultiPayer ? null : colors[e.paidBy],
            onTap: () => onTap(e),
          ),
        );
      },
    ));
  }

  static Iterable<Participant> _leftPeople(List<Expense> expenses, Set<String> present) {
    final seen = <String>{};
    return [
      for (final e in expenses)
        for (final p in e.formerParticipants)
          if (!present.contains(p.id) && seen.add(p.id)) p,
    ];
  }

  Widget _sectionHeader(BuildContext context, ExpenseDateGroup group) {
    final l10n = context.l10n;
    return GroupedCaption(switch (group) {
      ExpenseDateGroup.upcoming => l10n.dateSectionUpcoming,
      ExpenseDateGroup.thisWeek => l10n.dateSectionThisWeek,
      ExpenseDateGroup.earlierThisMonth => l10n.dateSectionEarlierThisMonth,
      ExpenseDateGroup.lastMonth => l10n.dateSectionLastMonth,
      ExpenseDateGroup.earlierThisYear => l10n.dateSectionEarlierThisYear,
      ExpenseDateGroup.lastYear => l10n.dateSectionLastYear,
      ExpenseDateGroup.older => l10n.dateSectionOlder,
    }, margin: GroupedCaption.listMargin);
  }
}

/// One expense row, as the web's card has it. Line one: the title with its
/// marks (a repeat symbol for a series that still runs, receipts and
/// notes) and the amount. Line two: who paid and who it is split between,
/// or who paid whom for a settlement. Line three: the day, and at the end
/// what you lent or owe (or the sync state while the expense isn't on the
/// server yet).
class ExpenseTile extends StatelessWidget {
  const ExpenseTile({
    super.key,
    required this.expense,
    required this.category,
    required this.currency,
    required this.decimalDigits,
    required this.onTap,
    this.names = const {},
    this.groupPersonIds = const {},
    this.activeUserId,
    this.dotColor,
  });

  final Expense expense;
  final Category category;
  final String currency;

  /// The group's [Group.decimalDigits]: amounts are in its smallest unit.
  final int decimalDigits;
  final VoidCallback onTap;

  /// Names by participant id, former members included (see
  /// `participantNames`). Without any, the row says who paid as "someone"
  /// and leaves out who it is split between.
  final Map<String, String> names;

  /// The group's current participants: an expense split between all of
  /// them says "everyone" when the group has four people or more, as the
  /// web does.
  final Set<String> groupPersonIds;

  /// This device's participant: "you", and what you lent or owe.
  final String? activeUserId;

  /// The payer's dot (see [participantColors]); none when null.
  final Color? dotColor;

  @override
  Widget build(BuildContext context) {
    final e = expense;
    final l10n = context.l10n;
    final locale = context.appLocale;
    final mark = SpliitColors.of(context).secondaryContent;
    final amount = formatMoney(e.amountCents, currency, decimalDigits: decimalDigits, locale: locale);
    // e.date is already a date-only value (year/month/day of the
    // calendar day the expense happened on, not a real instant -- see
    // lib/services/date_only.dart) -- no .toLocal() here, that would
    // perform a real timezone conversion on a value that was never one,
    // and roll the date back a day west of UTC. See
    // decisions/date-handling.md.
    final date = formatDate(e.date, locale: locale);
    final shortDate = formatShortDate(e.date, locale: locale);
    final yours = _yourPart();
    final yoursText = yours == null ? null : formatMoney(yours.cents, currency, decimalDigits: decimalDigits, locale: locale);
    // Several payers: no one "You" paid it.
    final paidByYou = activeUserId != null && e.paidBy == activeUserId && !e.isMultiPayer;
    // Only a series that still runs gets the repeat mark, as on the web.
    final recurring = e.isRecurringActive;
    final receipts = e.documentCount > 0 || e.documents.isNotEmpty;
    final notes = e.notes.trim().isNotEmpty;
    final payer = _payerName(context);
    final people = _splitText(context);
    final sentence = _sentence(context, payer, people);
    // The whole row read as one label: the title first, since a screen
    // reader user moving down the list tells rows apart by it, then who
    // paid and who it's split between, on which day and under which
    // category (the icon's meaning), what you lent or owe, the sync state,
    // and the marks. Each its own sentence, so the reader pauses between
    // them.
    final categoryName = localizedCategoryName(context, category);
    // Who paid, as the sentence would start with it: "You", or the person's
    // name.
    final payerName = e.isMultiPayer ? null : _payerForSpeech(context);
    final paid = switch ((paidByYou, payerName, e.isSettlement)) {
      (true, _, false) => l10n.expenseRowSpokenYouPaid(amount, date, categoryName),
      (true, _, true) => l10n.expenseRowSpokenYouPaidBack(amount, date, categoryName),
      (false, final String name, false) => l10n.expenseRowSpokenPaid(name, amount, date, categoryName),
      (false, final String name, true) =>
        l10n.expenseRowSpokenPaidBack(name, amount, date, categoryName),
      (false, null, _) => l10n.expenseRowSpokenNoPayer(amount, date, categoryName),
    };
    final label = spokenSentences([
      e.title,
      paid,
      if (people != null && !e.isSettlement) l10n.expenseRowSpokenSplit(people),
      if (yours != null)
        yours.lent ? l10n.expenseRowYouLent(yoursText!) : l10n.expenseRowYouOwe(yoursText!),
      if (e.syncFailed) l10n.groupScreenSyncFailed else if (e.pending) l10n.groupScreenSyncing,
      if (recurring) l10n.expenseRowRecurring,
      if (receipts) l10n.expenseRowHasReceipts,
      if (notes) l10n.expenseRowHasNotes,
    ], l10n.spokenSentenceEnd);
    return ListTile(
      leading: CategoryIconGlyph(category: category, isSettlement: e.isSettlement),
      title: Semantics(
        label: label,
        excludeSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(builder: (context, constraints) {
              final marks = [
                if (receipts) LucideIcons.paperclip,
                if (notes) LucideIcons.notebookPen,
              ];
              // A settlement's title is italic, not bold, as its amount is:
              // a payment between people, not an expense (#224).
              final rowTitleStyle = e.isSettlement ? _settlementTitleStyle : _titleStyle;
              final titleStyle = DefaultTextStyle.of(context).style.merge(rowTitleStyle);
              final amountStyle = Money.styleOf(context, isSettlement: e.isSettlement);
              final markWidth = 4 + titleMarkSize(context);
              final titleRoom = constraints.maxWidth - 8 - _textWidth(context, amount, amountStyle);
              // A large text size leaves room for only a few letters a line,
              // so the title gets two, unless a word of it wouldn't fit a
              // line and would be broken in the middle.
              final lines = MediaQuery.textScalerOf(context).scale(10) > 13 &&
                      e.title.split(' ').every((word) => _textWidth(context, word, titleStyle) + (recurring ? markWidth : 0) <= titleRoom)
                  ? 2
                  : 1;
              // The marks go when they and the amount leave no room for a few
              // letters of the title (a narrow phone, a large text size, #208);
              // they're read out and shown in the details all the same. Past
              // that, the amount shrinks rather than overflow.
              final fits = _textWidth(context, 'Mmm…', titleStyle) +
                      (marks.length + (recurring ? 1 : 0)) * markWidth <=
                  titleRoom;
              return Row(children: [
                // The repeat mark goes right after the title and is cut with
                // it; receipts and notes are separate marks after the title.
                Expanded(
                    child: Text.rich(
                        TextSpan(children: [
                          TextSpan(text: e.title, style: rowTitleStyle),
                          if (recurring) ...[
                            TextSpan(text: ' ', style: rowTitleStyle),
                            WidgetSpan(
                                alignment: PlaceholderAlignment.middle,
                                child: Icon(LucideIcons.repeat, size: titleMarkSize(context), color: mark)),
                          ],
                        ]),
                        maxLines: lines,
                        overflow: TextOverflow.ellipsis)),
                if (fits)
                  for (final icon in marks) _Mark(icon, mark),
                const SizedBox(width: 8),
                Flexible(
                    flex: 0,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: constraints.maxWidth - 8),
                      child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerEnd,
                          child: Money(amount, isSettlement: e.isSettlement)),
                    )),
              ]);
            }),
            if (sentence != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(sentence,
                    maxLines: MediaQuery.textScalerOf(context).scale(14) > 18.2 ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: mark, letterSpacing: captionLetterSpacing)),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 2,
                children: [
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    const CaptionIcon(LucideIcons.calendar),
                    const SizedBox(width: 4),
                    Text(shortDate,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: mark,
                            letterSpacing: captionLetterSpacing,
                            fontFeatures: const [FontFeature.tabularFigures()])),
                  ]),
                  // The sync state first, then what you lent or owe.
                  if (_status(context) case final status?) status,
                  if (yours != null) _yourAmount(context, yours.lent, yoursText!),
                ],
              ),
            ),
          ],
        ),
      ),
      // Every row opens its details (issue #90), pending and failed
      // ones included; the sheet decides what each state can do.
      onTap: onTap,
    );
  }

  static const _titleStyle = TextStyle(fontWeight: FontWeight.w600);
  static const _settlementTitleStyle =
      TextStyle(fontWeight: FontWeight.w400, fontStyle: FontStyle.italic);

  /// How wide [text] lays out in [style] at the current text size.
  static double _textWidth(BuildContext context, String text, TextStyle? style) =>
      (TextPainter(
              text: TextSpan(text: text, style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 1)
            ..layout())
          .width;

  /// The name a person goes by in a row: the active user is "you" (in lower
  /// case mid-sentence, "You" first), anyone else their name, "Former
  /// member" when no name is known.
  String _personName(BuildContext context, String id, {required bool first}) {
    if (id == activeUserId) return context.l10n.expenseRowYou;
    final name = names[id]?.trim() ?? '';
    if (name.isEmpty) return context.l10n.expenseFormerMember;
    return first ? _capitalize(name) : name;
  }

  static String _capitalize(String text) =>
      text.isEmpty ? text : text[0].toUpperCase() + text.substring(1);

  /// Who paid, in lower case as the row's sentence takes it mid-line: "you",
  /// "Ana", "Ana and Bea", or none when nobody is known for it.
  String? _payerName(BuildContext context) {
    final e = expense;
    final l10n = context.l10n;
    if (e.isMultiPayer) {
      final payers = [for (final p in e.payers) _personName(context, p.participantId, first: false)];
      return payers.length == 2 ? l10n.expenseListTwo(payers[0], payers[1]) : payers.join(l10n.expenseListSeparator);
    }
    return _payerForSpeech(context, first: false)?.toLowerCase();
  }

  /// The single payer as a sentence subject would give them: "You" (or
  /// "you" when not first), their name, or null when unknown.
  String? _payerForSpeech(BuildContext context, {bool first = true}) {
    final e = expense;
    if (e.isMultiPayer || e.paidBy.isEmpty) return null;
    if (activeUserId != null && e.paidBy == activeUserId) {
      return first ? context.l10n.expenseRowYouFirst : context.l10n.expenseRowYou;
    }
    final name = names[e.paidBy]?.trim() ?? '';
    if (name.isNotEmpty) return _capitalize(name);
    return names.isEmpty ? null : context.l10n.expenseFormerMember;
  }

  /// Who an expense is split between, in the web's words: "everyone" when
  /// it is the whole group of four people or more; else the active user
  /// first as "you", then up to two names, and the count from three on.
  String? _splitText(BuildContext context) {
    final e = expense;
    if (e.isSettlement || e.paidFor.isEmpty || names.isEmpty) return null;
    final l10n = context.l10n;
    final ids = <String>[];
    for (final s in e.paidFor) {
      if (!ids.contains(s.participantId)) ids.add(s.participantId);
    }
    if (ids.length == groupPersonIds.length && groupPersonIds.length >= 4 && groupPersonIds.every(ids.contains)) {
      return l10n.expenseCardEveryone;
    }
    // The active user, when they're on it, goes first: "you, Bea".
    final me = activeUserId;
    final ordered = me != null && ids.contains(me) ? [me, ...ids.where((id) => id != me)] : ids;
    final whose = [for (final id in ordered) _personName(context, id, first: false)];
    if (whose.length == 1) return whose[0];
    if (whose.length == 2) return l10n.expenseListTwo(whose[0], whose[1]);
    return l10n.expenseRowSplitCount(whose.length);
  }

  /// Line two, in the web's words, as one whole message so each language
  /// can order it: "Paid by you · split between you, Bea", "Paid by Ana for
  /// Bea" for one person, "Received by Ana · split between you" for money
  /// coming in, and "you paid Bea" for a settlement.
  String? _sentence(BuildContext context, String? payer, String? people) {
    final e = expense;
    final l10n = context.l10n;
    if (e.isSettlement) {
      // A payment between people: "Jo paid you", "You paid Ana", "you paid
      // Bea". The recipient is the first name in the split sentence when
      // there is one recipient; with several, the first two.
      final recipients = [for (final s in e.paidFor) s.participantId];
      if (payer == null || recipients.isEmpty) return payer == null ? null : _capitalize(payer);
      final to = recipients.length == 1
          ? _personName(context, recipients.single, first: false)
          : (people ?? l10n.expenseFormerMember);
      final subject = _payerForSpeech(context) ?? l10n.expenseFormerMember;
      return l10n.expenseRowPaidToward(_capitalize(subject.toLowerCase()), to);
    }
    // The active user reads "you" mid-sentence ("Paid by you · split between
    // you, Bea"); anyone else's name (or "Former member") goes as a subject.
    final subject = _payerForSpeech(context, first: false) ?? l10n.expenseFormerMember;
    final who = subject == l10n.expenseRowYou ? l10n.expenseRowYou : _capitalize(subject);
    // No names at hand: no sentence about who paid or the split (the row
    // shows the date and the amount alone).
    if (people == null) return null;
    if (e.amountCents < 0) return l10n.expenseRowReceivedSplit(who, people);
    if (e.paidFor.length == 1) return l10n.expenseRowPaidForOne(who, people);
    return l10n.expenseRowPaidSplit(who, people);
  }

  /// The sync state while the expense isn't on the server yet; null once
  /// it's there.
  Widget? _status(BuildContext context) {
    final e = expense;
    final l10n = context.l10n;
    if (e.syncFailed) {
      final error = Theme.of(context).colorScheme.error;
      return Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.error_outline, size: context.textScaled(13), color: error),
        const SizedBox(width: 2),
        Flexible(
            child: Text(l10n.groupScreenSyncFailed,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: error))),
      ]);
    }
    if (e.pending) {
      return Text(l10n.groupScreenSyncing,
          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11));
    }
    return null;
  }

  /// What you lent (paid, less your share) or owe (your share of what
  /// someone else paid); null when you're not in it, or for a
  /// settlement, whose amount already says it.
  ({int cents, bool lent})? _yourPart() =>
      expense.isSettlement ? null : lentOrOwed(expense, activeUserId);

  /// [_yourPart] as Balances colors it, with an arrow out or in.
  Widget _yourAmount(BuildContext context, bool lent, String amount) {
    final colors = SpliitColors.of(context);
    // Dimmed like the rest of the caption (#211).
    return Opacity(opacity: colors.secondaryMoneyOpacity, child: Row(mainAxisSize: MainAxisSize.min, children: [
      CaptionIcon(lent ? LucideIcons.arrowUpRight : LucideIcons.arrowDownLeft,
          color: lent ? colors.moneyPositive : colors.moneyNegative),
      const SizedBox(width: 2),
      // Shrunk rather than wrapped when there's no room (#208).
      Flexible(
          child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Money(amount,
                  size: MoneySize.support,
                  sign: lent ? MoneySign.positive : MoneySign.negative))),
    ]));
  }
}

/// A small mark after the title: the expense has receipts or notes. Read
/// out with the row's label.
class _Mark extends StatelessWidget {
  const _Mark(this.icon, this.color);

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(start: 4),
        child: Icon(icon, size: titleMarkSize(context), color: color),
      );
}
