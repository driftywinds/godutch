import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/spliit_client.dart';
import '../db/app_database.dart';
import '../l10n/context_l10n.dart';
import '../models/expense.dart';
import '../services/error_reporting.dart';
import '../services/receipt_cache.dart';
import '../services/receipt_photo.dart';
import 'error_message.dart';
import 'grouped_section.dart';
import 'receipts.dart';
import 'text_scaled.dart';
import 'confirm_dialog.dart';

enum ReceiptUpload { uploading, uploaded, failed }

/// A photo added in the open form (#123). It's uploaded as soon as it's
/// added, as the web app and spliit-ios do, so it's a document (a URL) by
/// the time the expense is saved.
class ReceiptAttachment {
  ReceiptAttachment(this.photo);

  final PreparedReceipt photo;
  ReceiptUpload state = ReceiptUpload.uploading;
  ExpenseDocument? document;

  /// Why the last upload failed.
  ReportedError? error;
}

/// The receipts in an open expense form (#123): the expense's existing
/// documents, and photos added here.
///
/// A photo that isn't uploaded stays in this form, "Not uploaded", with
/// Retry and Remove, and leaving asks first. For a new expense, Save
/// keeps it with the expense, on this device, and the outbox uploads it
/// before creating the expense (#124). An edit is online-only: Save waits
/// until each is uploaded or removed. Either way, a photo isn't kept if
/// the app is closed before Save: the form itself isn't a draft.
class ReceiptAttachmentsController extends ChangeNotifier {
  ReceiptAttachmentsController({
    required this.client,
    required this.cache,
    required this.groupId,
    this.ledgerId,
    List<ExpenseDocument> existing = const [],
    Future<PreparedReceipt> Function(Uint8List)? prepare,
  })  : kept = List.of(existing),
        _prepare = prepare ?? prepareReceiptPhoto;

  final SpliitClient client;
  final ReceiptCache cache;
  final String groupId;
  final String? ledgerId;
  final Future<PreparedReceipt> Function(Uint8List) _prepare;

  /// The expense's documents still attached. Removing one only removes it
  /// from the expense: the image stays in the bucket (#123).
  final List<ExpenseDocument> kept;
  final List<ReceiptAttachment> added = [];
  bool _disposed = false;

  /// Photos being prepared (shrunk) before they're added.
  int preparing = 0;

  bool get busy => preparing > 0 || added.any((a) => a.state == ReceiptUpload.uploading);
  bool get hasFailed => added.any((a) => a.state == ReceiptUpload.failed);

  /// Photos that didn't upload: saved with a new expense as attachments,
  /// for the outbox (#124).
  List<ReceiptAttachment> get unsent => [
        for (final a in added)
          if (a.state == ReceiptUpload.failed) a,
      ];

  /// Keeps [unsent] on this device for [expenseId] (#124): their files,
  /// then [save] with their rows, in one step (see
  /// ReceiptCache.storePending). [save] stores the rows, with a new
  /// expense itself when there is one.
  Future<void> keepUnsent(
      {required String expenseId,
      required Future<void> Function(List<ReceiptAttachmentsCompanion> rows) save}) {
    final photos = unsent;
    return cache.storePending([for (final a in photos) a.photo.bytes], (fileNames) {
      final now = DateTime.now();
      return save([
        for (final (i, a) in photos.indexed)
          ReceiptAttachmentsCompanion.insert(
            id: ExpenseDocument.newId(),
            groupId: groupId,
            expenseId: expenseId,
            fileName: fileNames[i],
            bytes: a.photo.bytes.length,
            width: a.photo.width,
            height: a.photo.height,
            state: AttachmentState.local,
            // In the order they were added.
            createdAt: now.add(Duration(microseconds: i)),
          ),
      ]);
    });
  }

  /// Photos added in this form: what leaving it would lose.
  bool get hasNew => added.isNotEmpty || preparing > 0;

  /// What the expense saves with: the kept documents, then the uploads.
  List<ExpenseDocument> get documents => [
        ...kept,
        for (final a in added)
          if (a.document case final d?) d,
      ];

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Prepares [original] and uploads it. Throws if the photo can't be
  /// read (it's then not added); upload failures stay on the attachment.
  /// [onPrepared] gets the photo as it's added, before its upload: what
  /// a receipt scan reads (#125).
  Future<void> add(Uint8List original, {void Function(PreparedReceipt photo)? onPrepared}) async {
    preparing++;
    _changed();
    final PreparedReceipt photo;
    try {
      photo = await _prepare(original);
    } finally {
      preparing--;
      _changed();
    }
    // The form was discarded while the photo was being prepared: nothing
    // may start after that (#131 review).
    if (_disposed) return;
    final attachment = ReceiptAttachment(photo);
    added.add(attachment);
    onPrepared?.call(photo);
    await _upload(attachment);
  }

  Future<void> retry(ReceiptAttachment a) => _upload(a);

  void remove(ReceiptAttachment a) {
    added.remove(a);
    _changed();
  }

  void removeExisting(ExpenseDocument d) {
    kept.remove(d);
    _changed();
  }

  Future<void> _upload(ReceiptAttachment a) async {
    // Never start an upload for a discarded form. One already sent may
    // leave an orphan in the bucket, which is accepted (#124).
    if (_disposed) return;
    a
      ..state = ReceiptUpload.uploading
      ..error = null;
    _changed();
    try {
      // A group cached before it knew its ledger (or an older server) has
      // no ledgerId: the client's compatibility path signs the upload
      // without one, rather than refusing to attach a receipt at all.
      final url = await client.uploadReceipt(a.photo.bytes, ledgerId: ledgerId);
      // Shown from this device, not downloaded back. Best effort.
      try {
        await cache.store(url,
            groupId: groupId, bytes: a.photo.bytes, kind: ReceiptFileKind.capture);
      } catch (e, st) {
        ErrorReporter.instance.report(e, st, operation: 'Storing an uploaded receipt');
      }
      a
        ..document = ExpenseDocument(
            id: ExpenseDocument.newId(), url: url, width: a.photo.width, height: a.photo.height)
        ..state = ReceiptUpload.uploaded;
    } catch (e, st) {
      a
        ..error = ErrorReporter.instance.report(e, st, operation: 'Uploading a receipt')
        ..state = ReceiptUpload.failed;
    }
    _changed();
  }
}

/// The form's Receipts card (#123, #259): thumbnails with Remove, Retry on
/// the ones that didn't upload, and Add receipt. Tapping one opens them
/// all full screen at that one (#148), existing receipts and photos added
/// here alike, uploaded or not. A failed upload says so under the card.
class ReceiptsCard extends StatelessWidget {
  const ReceiptsCard(
      {super.key, required this.controller, required this.onAdd, this.keepsUnsent = false});

  final ReceiptAttachmentsController controller;

  /// Whether Save keeps photos that didn't upload (a new expense, #124),
  /// which the message says.
  final bool keepsUnsent;

  /// Asks where the photo comes from and adds it.
  final void Function(ReceiptSource source) onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        // Only pictures are thumbnails and pages of the viewer; a PDF or
        // another file is a row with its name, opened by the system's own
        // viewer instead.
        final pictures = controller.kept.where((d) => d.isImage).toList();
        final pages = <ReceiptViewerPage>[
          for (final d in pictures) StoredReceiptPage(d),
          for (final a in controller.added) LocalReceiptPage(a.photo.bytes, identity: a),
        ];
        void open(int index) => showReceiptViewer(context,
            cache: controller.cache, groupId: controller.groupId, pages: pages, initialIndex: index);
        final failure = controller.added
            .where((a) => a.state == ReceiptUpload.failed)
            .map((a) => a.error)
            .firstOrNull;
        return Padding(
          padding: const EdgeInsets.fromLTRB(
              GroupedSection.inset, 0, GroupedSection.inset, GroupedSection.spacing),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GroupedSection(
                caption: l10n.expenseReceiptsHeading,
                margin: EdgeInsets.zero,
                dividerIndent: 56,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(GroupedSection.inset),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (i, d) in pictures.indexed)
                          _RemovableTile(
                            key: ValueKey(d.url),
                            onRemove: () => controller.removeExisting(d),
                            onTap: () => open(i),
                            child: ReceiptImage(
                                cache: controller.cache, groupId: controller.groupId, url: d.url),
                          ),
                        for (final (i, a) in controller.added.indexed)
                          _RemovableTile(
                            key: ObjectKey(a),
                            onRemove: () => controller.remove(a),
                            onRetry: a.state == ReceiptUpload.failed ? () => controller.retry(a) : null,
                            onTap: () => open(pictures.length + i),
                            child: _AddedPhoto(a),
                          ),
                        for (var i = 0; i < controller.preparing; i++)
                          const _RemovableTile(child: _Spinner()),
                        _AddTile(onAdd: onAdd),
                      ],
                    ),
                  ),
                  // A file that isn't a photo (a PDF attached on the web):
                  // its name, opened by the system's viewer, and removable
                  // like a photo.
                  for (final d in controller.kept.where((d) => !d.isImage))
                    AttachmentRow(
                      key: ValueKey('file-${d.url}'),
                      document: d,
                      trailing: IconButton(
                        tooltip: l10n.expenseAttachmentRemove,
                        icon: const Icon(Icons.close),
                        onPressed: () => controller.removeExisting(d),
                      ),
                    ),
                ],
              ),
              if (failure != null) ...[
                const SizedBox(height: 6),
                ErrorMessage(
                  switch ((failure.kind == ErrorKind.connection, keepsUnsent)) {
                    (true, true) => l10n.expenseReceiptNotUploadedConnection,
                    (false, true) => l10n.expenseReceiptNotUploadedServer,
                    (true, false) => l10n.expenseReceiptNotUploadedConnectionEdit,
                    (false, false) => l10n.expenseReceiptNotUploadedServerEdit,
                  },
                  diagnostics: failure.diagnostics,
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _AddedPhoto extends StatelessWidget {
  const _AddedPhoto(this.a);
  final ReceiptAttachment a;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.memory(a.photo.bytes,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined)),
        if (a.state != ReceiptUpload.uploaded)
          ColoredBox(
            color: Colors.black45,
            child: Center(
              child: a.state == ReceiptUpload.uploading
                  ? Semantics(label: l10n.expenseReceiptUploading, child: const _Spinner(light: true))
                  : FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.cloud_off_outlined, color: Colors.white),
                          Text(l10n.expenseReceiptNotUploaded,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.labelSmall?.copyWith(color: Colors.white)),
                        ],
                      ),
                    ),
            ),
          ),
      ],
    );
  }
}

class _RemovableTile extends StatelessWidget {
  const _RemovableTile({super.key, required this.child, this.onRemove, this.onRetry, this.onTap});

  /// 88 at the usual text size, growing as a glyph does (#294), so
  /// "Add receipt" has room to wrap beside the thumbnails.
  static double sizeOf(BuildContext context) => context.textScaled(88);
  final Widget child;
  final VoidCallback? onRemove;

  /// Uploads it again: a corner button, since a tap opens it (#148).
  final VoidCallback? onRetry;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox.square(
      dimension: sizeOf(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Material(
                color: theme.colorScheme.surfaceContainerHighest,
                child: InkWell(onTap: onTap, child: child),
              ),
            ),
          ),
          if (onRetry != null)
            Positioned(
                top: 2,
                left: 2,
                child: _CornerButton(icon: Icons.refresh, tooltip: context.l10n.commonRetry, onTap: onRetry!)),
          if (onRemove != null)
            Positioned(
                top: 2,
                right: 2,
                child: _CornerButton(
                    icon: Icons.close, tooltip: context.l10n.expenseReceiptRemove, onTap: onRemove!)),
        ],
      ),
    );
  }
}

/// A small round button on a tile's corner.
class _CornerButton extends StatelessWidget {
  const _CornerButton({required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.black54,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Tooltip(
            message: tooltip,
            child: Padding(padding: const EdgeInsets.all(4), child: Icon(icon, size: 16, color: Colors.white)),
          ),
        ),
      );
}

class _AddTile extends StatelessWidget {
  const _AddTile({required this.onAdd});
  final void Function(ReceiptSource source) onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final size = _RemovableTile.sizeOf(context);
    return SizedBox.square(
      dimension: size,
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.all(4),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        onPressed: () async {
          final source = await chooseReceiptSource(context);
          if (source != null) onAdd(source);
        },
        // The label wraps in the tile's width, under the icon, both growing
        // with the text (#294); scaled down only if even that is too tall,
        // so the tile stays square.
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(
            width: size - 2 * 4,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add_a_photo_outlined, color: theme.colorScheme.primary),
                const SizedBox(height: 4),
                Text(l10n.expenseReceiptAdd,
                    textAlign: TextAlign.center, style: theme.textTheme.labelSmall),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Says the camera or photo library is off for the app, in a dialog that
/// stays until closed. With [openSettings] (the iPhone), it offers Settings
/// and warns that changing it there restarts the app, losing what isn't
/// saved: iOS ends an app when its permissions change (#171).
Future<void> showReceiptAccessOff(BuildContext context, ReceiptSource source,
    {Future<bool> Function()? openSettings}) async {
  final l10n = context.l10n;
  final settings = await showConfirmDialog(context,
      title: source == ReceiptSource.camera ? l10n.expenseReceiptCameraAccessOff : l10n.expenseReceiptPhotoAccessOff,
      message: [if (openSettings != null) l10n.expenseReceiptAccessRestart],
      action: openSettings == null ? null : l10n.expenseReceiptAccessSettings,
      // Only telling, without Settings to offer: a lone OK.
      cancel: openSettings == null ? l10n.expenseReceiptAccessOk : null);
  if (settings) await openSettings?.call();
}

/// This app's page in the iPhone's Settings; false if it didn't open.
Future<bool> openAppSettings() async {
  try {
    return await launchUrl(Uri.parse('app-settings:'));
  } catch (_) {
    return false;
  }
}

/// Asks whether the photo comes from the camera or the library; null
/// when dismissed.
Future<ReceiptSource?> chooseReceiptSource(BuildContext context) {
  final l10n = context.l10n;
  return showModalBottomSheet<ReceiptSource>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.photo_camera_outlined),
            title: Text(l10n.expenseReceiptTakePhoto),
            onTap: () => Navigator.pop(sheetContext, ReceiptSource.camera),
          ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: Text(l10n.expenseReceiptChoosePhoto),
            onTap: () => Navigator.pop(sheetContext, ReceiptSource.library),
          ),
        ],
      ),
    ),
  );
}

class _Spinner extends StatelessWidget {
  const _Spinner({this.light = false});
  final bool light;

  @override
  Widget build(BuildContext context) => Center(
        child: SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2, color: light ? Colors.white : null),
        ),
      );
}
