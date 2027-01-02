import 'dart:async' show unawaited;
import 'dart:io';

import 'package:flutter/foundation.dart' show Uint8List, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../db/app_database.dart';
import '../l10n/context_l10n.dart';
import '../models/expense.dart';
import '../services/error_reporting.dart';
import '../services/receipt_cache.dart';
import 'error_message.dart';
import 'grouped_section.dart';

/// Opens a document that isn't a picture (a PDF attached on the web, or
/// any other file) in the system's own viewer: the browser or a document
/// app. Only web addresses are opened; anything else, or a phone with
/// nothing to open it with, says so in a snack bar.
Future<void> openAttachment(BuildContext context, ExpenseDocument document) async {
  final l10n = context.l10n;
  final uri = Uri.tryParse(document.url);
  var opened = false;
  if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty) {
    try {
      opened = await launchAttachmentUrl(uri, LaunchMode.externalApplication);
    } catch (e, st) {
      final error = ErrorReporter.instance.report(e, st, operation: 'Opening attachment ${document.id}');
      if (context.mounted) showErrorSnackBar(context, l10n.expenseAttachmentOpenFailed, diagnostics: error.diagnostics);
      return;
    }
  }
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.expenseAttachmentOpenFailed)));
  }
}

/// Hands a document's address to another app; a test replaces it to see
/// what was asked for.
@visibleForTesting
Future<bool> Function(Uri url, LaunchMode mode) launchAttachmentUrl =
    (url, mode) => launchUrl(url, mode: mode);

/// A document's name: its file's own when Cloud knows it, "Attachment"
/// otherwise.
String attachmentLabel(BuildContext context, ExpenseDocument document) {
  final name = document.fileName?.trim() ?? '';
  return name.isEmpty ? context.l10n.expenseAttachment : name;
}

/// A file that isn't a photo, as a row: a file icon and its name, opened
/// with the system's viewer. Never loaded, decoded or cached as a picture.
class AttachmentRow extends StatelessWidget {
  const AttachmentRow({super.key, required this.document, this.trailing});

  final ExpenseDocument document;

  /// At the row's end, as a form tile's remove button.
  final Widget? trailing;

  /// Whether it's a web address that can be handed to the system.
  static bool canOpen(ExpenseDocument document) {
    final uri = Uri.tryParse(document.url);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = attachmentLabel(context, document);
    final openable = canOpen(document);
    return ListTile(
      leading: Icon(Icons.insert_drive_file_outlined, color: theme.colorScheme.onSurfaceVariant),
      title: Text(label),
      minTileHeight: GroupedRow.oneLineMinHeight,
      titleAlignment: ListTileTitleAlignment.center,
      enabled: openable,
      trailing: trailing,
      onTap: openable ? () => unawaited(openAttachment(context, document)) : null,
    );
  }
}

/// An expense's receipts (#123): a row of thumbnails that open a
/// full-screen viewer. A document that isn't a picture is a row with its
/// name instead ([AttachmentRow]), opened by the system's viewer.
///
/// [documents] is null while they aren't known yet: the expense list only
/// says how many there are ([count]), so until the expense has been read
/// in full, each shows as a placeholder, loading while [online] (the
/// details sheet is reading them) and "available when online" otherwise.
/// A receipt that isn't on this device and can't be downloaded offline is
/// expected, not an error, and loads by itself once back online.
class ReceiptsSection extends StatefulWidget {
  const ReceiptsSection({
    super.key,
    required this.cache,
    required this.groupId,
    required this.count,
    required this.documents,
    required this.online,
    this.loadDiagnostics,
    this.pending = const [],
  });

  final ReceiptCache cache;
  final String groupId;
  final int count;
  final List<ExpenseDocument>? documents;

  /// Null while the platform hasn't said.
  final bool? online;

  /// Set when reading the documents failed unexpectedly (#119).
  final String? loadDiagnostics;

  /// A pending expense's photos not uploaded yet (#124), shown from this
  /// device after its documents, "Not uploaded".
  final List<ReceiptAttachmentRow> pending;

  @override
  State<ReceiptsSection> createState() => _ReceiptsSectionState();
}

class _ReceiptsSectionState extends State<ReceiptsSection> {
  /// Receipts that couldn't be shown, by URL: offline (null) or an
  /// unexpected failure (its diagnostics).
  final _unavailable = <String, String?>{};

  void _onTileState(String url, _TileState state, String? diagnostics) {
    final changed = switch (state) {
      _TileState.offline => !_unavailable.containsKey(url) || _unavailable[url] != null,
      _TileState.failed => _unavailable[url] != diagnostics,
      _ => _unavailable.containsKey(url),
    };
    if (!changed) return;
    // Reported from a tile's own build-time load, so wait for the frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        switch (state) {
          case _TileState.offline:
            _unavailable[url] = null;
          case _TileState.failed:
            _unavailable[url] = diagnostics;
          case _TileState.loading || _TileState.loaded:
            _unavailable.remove(url);
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final documents = widget.documents;
    final unknownOffline = documents == null && widget.online == false;
    final failure = _unavailable.values.whereType<String>().firstOrNull ?? widget.loadDiagnostics;
    final offline = unknownOffline || _unavailable.containsValue(null);
    // Only pictures go in the grid and the viewer; a PDF or another file
    // is a row with its name, opened by the system's viewer.
    final pictures = documents?.where((d) => d.isImage).toList() ?? const <ExpenseDocument>[];
    final files = documents?.where((d) => !d.isImage).toList() ?? const <ExpenseDocument>[];

    // An inset card under its caption, as the form's receipts (Kenneth, #304).
    return Column(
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
            if (documents == null)
              for (var i = 0; i < widget.count; i++)
                _Tile(
                  key: ValueKey('receipt-placeholder-$i'),
                  child: widget.online == false || widget.loadDiagnostics != null
                      ? const _TileIcon(Icons.cloud_off_outlined)
                      : const _TileSpinner(),
                )
            else
              for (final d in pictures)
                _ReceiptThumbnail(
                  key: ValueKey(d.url),
                  cache: widget.cache,
                  groupId: widget.groupId,
                  document: d,
                  online: widget.online,
                  onState: (state, diagnostics) => _onTileState(d.url, state, diagnostics),
                  // Only the pictures are pages: a file isn't opened here.
                  onOpen: () => showReceiptViewer(context,
                      cache: widget.cache,
                      groupId: widget.groupId,
                      pages: [for (final p in pictures) StoredReceiptPage(p)],
                      initialIndex: pictures.indexOf(d)),
                ),
            for (final a in widget.pending)
              _PendingThumbnail(
                  key: ValueKey('attachment-${a.id}'), cache: widget.cache, attachment: a),
          ],
              ),
            ),
            for (final d in files) AttachmentRow(key: ValueKey('file-${d.url}'), document: d),
          ],
        ),
        if (failure != null) ...[
          const SizedBox(height: 4),
          ErrorMessage(l10n.receiptLoadFailed, diagnostics: failure),
        ] else if (offline) ...[
          const SizedBox(height: 4),
          Text(l10n.receiptAvailableWhenOnline, style: muted),
        ],
        if (widget.pending.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(l10n.receiptWaitingToUpload, style: muted),
        ],
      ],
    );
  }
}

enum _TileState { loading, loaded, offline, failed }

/// A photo not on its expense yet (#124), from this device.
class _PendingThumbnail extends StatelessWidget {
  const _PendingThumbnail({super.key, required this.cache, required this.attachment});

  final ReceiptCache cache;
  final ReceiptAttachmentRow attachment;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Semantics(
      label: l10n.expenseReceiptNotUploaded,
      child: _Tile(
        child: Stack(
          fit: StackFit.expand,
          children: [
            FutureBuilder<File>(
              future: cache.fileNamed(attachment.fileName),
              builder: (context, file) => file.data == null
                  ? const SizedBox.shrink()
                  : Image.file(file.data!,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const _TileIcon(Icons.broken_image_outlined)),
            ),
            ColoredBox(
              color: Colors.black45,
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.cloud_upload_outlined, color: Colors.white),
                      Text(l10n.expenseReceiptNotUploaded,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelSmall?.copyWith(color: Colors.white)),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One receipt, shown square and cropped, from this device when it's
/// stored there, downloaded when it isn't (#123).
class _ReceiptThumbnail extends StatefulWidget {
  const _ReceiptThumbnail({
    super.key,
    required this.cache,
    required this.groupId,
    required this.document,
    required this.online,
    required this.onOpen,
    this.onState,
  });

  final ReceiptCache cache;
  final String groupId;
  final ExpenseDocument document;
  final bool? online;
  final VoidCallback onOpen;
  final void Function(_TileState state, String? diagnostics)? onState;

  @override
  State<_ReceiptThumbnail> createState() => _ReceiptThumbnailViewState();
}

class _ReceiptThumbnailViewState extends State<_ReceiptThumbnail> {
  final _loader = _ReceiptLoader();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_ReceiptThumbnail old) {
    super.didUpdateWidget(old);
    // Back online: retry what couldn't load offline.
    if (old.online != true && widget.online == true && _loader.state == _TileState.offline) {
      _load();
    }
  }

  Future<void> _load() async {
    await _loader.load(widget.cache, widget.document.url, widget.groupId, onChange: () {
      if (mounted) setState(() {});
      widget.onState?.call(_loader.state, _loader.diagnostics);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final file = _loader.file;
    return Semantics(
      button: true,
      label: l10n.receiptOpen,
      child: _Tile(
        onTap: switch (_loader.state) {
          _TileState.loaded => widget.onOpen,
          _TileState.failed || _TileState.offline => _load,
          _TileState.loading => null,
        },
        child: switch (_loader.state) {
          _TileState.loaded => Image.file(file!,
              fit: BoxFit.cover,
              width: _Tile.size,
              height: _Tile.size,
              // A stored file that isn't a readable image (the server sent
              // something else): shown as broken rather than as nothing.
              errorBuilder: (_, __, ___) => const _TileIcon(Icons.broken_image_outlined)),
          _TileState.loading => const _TileSpinner(),
          _TileState.offline => const _TileIcon(Icons.cloud_off_outlined),
          _TileState.failed => const _TileIcon(Icons.broken_image_outlined),
        },
      ),
    );
  }
}

/// A stored receipt's image, filling its box (the expense form's tiles):
/// from this device, or downloaded, with the same offline and failure
/// states as the details sheet's thumbnails.
class ReceiptImage extends StatefulWidget {
  const ReceiptImage({super.key, required this.cache, required this.groupId, required this.url});

  final ReceiptCache cache;
  final String groupId;
  final String url;

  @override
  State<ReceiptImage> createState() => _ReceiptImageState();
}

class _ReceiptImageState extends State<ReceiptImage> {
  final _loader = _ReceiptLoader();

  @override
  void initState() {
    super.initState();
    _loader.load(widget.cache, widget.url, widget.groupId,
        onChange: () => mounted ? setState(() {}) : null);
  }

  @override
  Widget build(BuildContext context) => switch (_loader.state) {
        _TileState.loaded => Image.file(_loader.file!,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const _TileIcon(Icons.broken_image_outlined)),
        _TileState.loading => const _TileSpinner(),
        _TileState.offline => const _TileIcon(Icons.cloud_off_outlined),
        _TileState.failed => const _TileIcon(Icons.broken_image_outlined),
      };
}

/// Loads one receipt through the cache and classifies a failure under the
/// #119 policy: a connection failure is "offline" (expected), anything
/// else is unexpected and reported once.
class _ReceiptLoader {
  _TileState state = _TileState.loading;
  File? file;
  String? diagnostics;
  int _attempt = 0;

  Future<void> load(ReceiptCache cache, String url, String groupId,
      {required VoidCallback onChange}) async {
    final attempt = ++_attempt;
    state = _TileState.loading;
    diagnostics = null;
    onChange();
    try {
      final loaded = await cache.load(url, groupId: groupId);
      if (attempt != _attempt) return;
      file = loaded;
      state = _TileState.loaded;
    } catch (e, st) {
      if (attempt != _attempt) return;
      final error = ErrorReporter.instance.report(e, st, operation: 'Loading receipt $url');
      state = error.kind == ErrorKind.connection ? _TileState.offline : _TileState.failed;
      diagnostics = error.diagnostics;
    }
    onChange();
  }
}

class _Tile extends StatelessWidget {
  const _Tile({super.key, required this.child, this.onTap});

  static const double size = 88;
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Material(
        color: theme.colorScheme.surfaceContainerHighest,
        child: InkWell(
          onTap: onTap,
          child: SizedBox.square(dimension: size, child: Center(child: child)),
        ),
      ),
    );
  }
}

class _TileIcon extends StatelessWidget {
  const _TileIcon(this.icon);
  final IconData icon;

  @override
  Widget build(BuildContext context) =>
      Icon(icon, color: Theme.of(context).colorScheme.onSurfaceVariant);
}

class _TileSpinner extends StatelessWidget {
  const _TileSpinner();

  @override
  Widget build(BuildContext context) =>
      const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2));
}

/// One page of the full-screen viewer.
sealed class ReceiptViewerPage {
  const ReceiptViewerPage();

  /// Keeps a page's state with its receipt as pages come and go.
  Key get key;
}

/// A receipt on its expense: from this device, or downloaded.
class StoredReceiptPage extends ReceiptViewerPage {
  const StoredReceiptPage(this.document);
  final ExpenseDocument document;

  @override
  Key get key => ValueKey(document.url);
}

/// A photo added in the expense form (#148), from memory: uploaded or not,
/// and offline too.
class LocalReceiptPage extends ReceiptViewerPage {
  const LocalReceiptPage(this.bytes, {required this.identity});
  final Uint8List bytes;

  /// The photo this is, for [key].
  final Object identity;

  @override
  Key get key => ObjectKey(identity);
}

/// The receipts full screen, one per page, zoomable.
Future<void> showReceiptViewer(
  BuildContext context, {
  required ReceiptCache cache,
  required String groupId,
  required List<ReceiptViewerPage> pages,
  int initialIndex = 0,
}) =>
    Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _ReceiptViewer(
        cache: cache,
        groupId: groupId,
        pages: pages,
        initialIndex: initialIndex,
      ),
    ));

class _ReceiptViewer extends StatefulWidget {
  const _ReceiptViewer({
    required this.cache,
    required this.groupId,
    required this.pages,
    required this.initialIndex,
  });

  final ReceiptCache cache;
  final String groupId;
  final List<ReceiptViewerPage> pages;
  final int initialIndex;

  @override
  State<_ReceiptViewer> createState() => _ReceiptViewerState();
}

class _ReceiptViewerState extends State<_ReceiptViewer> {
  late final _controller = PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final count = widget.pages.length;
    return Theme(
      data: ThemeData.dark(useMaterial3: true),
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          title: Text(count > 1 ? l10n.receiptViewerTitle(_index + 1, count) : l10n.receiptViewerSingle),
        ),
        body: PageView.builder(
          controller: _controller,
          itemCount: count,
          onPageChanged: (i) => setState(() => _index = i),
          itemBuilder: (_, i) => switch (widget.pages[i]) {
            StoredReceiptPage(:final document) => _ReceiptPage(
                key: widget.pages[i].key,
                cache: widget.cache,
                groupId: widget.groupId,
                document: document,
              ),
            LocalReceiptPage(:final bytes) => Center(
                key: widget.pages[i].key,
                child: _Zoomable(Image.memory(bytes,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, size: 48))),
              ),
          },
        ),
      ),
    );
  }
}

class _ReceiptPage extends StatefulWidget {
  const _ReceiptPage({super.key, required this.cache, required this.groupId, required this.document});

  final ReceiptCache cache;
  final String groupId;
  final ExpenseDocument document;

  @override
  State<_ReceiptPage> createState() => _ReceiptPageState();
}

class _ReceiptPageState extends State<_ReceiptPage> {
  final _loader = _ReceiptLoader();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() => _loader.load(widget.cache, widget.document.url, widget.groupId,
      onChange: () => mounted ? setState(() {}) : null);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Center(
      child: switch (_loader.state) {
        _TileState.loaded => _Zoomable(Image.file(_loader.file!,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, size: 48))),
        _TileState.loading => const CircularProgressIndicator(),
        _TileState.offline || _TileState.failed => Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_loader.state == _TileState.offline)
                  Text(l10n.receiptAvailableWhenOnline, textAlign: TextAlign.center)
                else
                  ErrorMessage(l10n.receiptLoadFailed,
                      diagnostics: _loader.diagnostics, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                TextButton(onPressed: _load, child: Text(l10n.commonRetry)),
              ],
            ),
          ),
      },
    );
  }
}

class _Zoomable extends StatelessWidget {
  const _Zoomable(this.image);
  final Widget image;

  @override
  Widget build(BuildContext context) => InteractiveViewer(maxScale: 6, child: image);
}
