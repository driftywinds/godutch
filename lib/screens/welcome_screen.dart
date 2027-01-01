import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../api/cloud_connection.dart';
import '../api/spliit_client.dart';
import '../l10n/context_l10n.dart';
import '../models/account.dart';
import '../services/error_reporting.dart';
import '../services/group_url.dart';
import '../theme.dart';
import '../widgets/api_error_text.dart';
import '../widgets/bottom_inset.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/error_message.dart';

/// First run and signed-out screen: the fork's account model is explained
/// here, with the anonymous, email and recovery routes side by side.
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({
    super.key,
    required this.client,
    required this.connection,
    required this.onSignedIn,
    this.onServerChanged,
  });

  final SpliitClient client;
  final CloudConnection connection;
  final ValueChanged<CloudAccount> onSignedIn;

  /// Null when signing in again to an account this phone already has: its
  /// server is the one it's on.
  final ValueChanged<String>? onServerChanged;

  Future<void> _open(BuildContext context, Widget screen) async {
    final account = await Navigator.of(context).push<CloudAccount>(
      MaterialPageRoute(builder: (_) => screen),
    );
    if (account != null && context.mounted) onSignedIn(account);
  }

  Future<void> _changeServer(BuildContext context) async {
    final controller = TextEditingController(
        text: connection.baseUrl == CloudConnection.defaultBaseUrl
            ? 'spliit.cloud'
            : connection.baseUrl.replaceFirst('https://', ''));
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.welcomeServerTitle),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          autocorrect: false,
          onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
          decoration: InputDecoration(
            labelText: context.l10n.welcomeServerTitle,
            hintText: context.l10n.welcomeServerHint,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.l10n.commonCancel),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(controller.text.trim()),
            child: Text(MaterialLocalizations.of(context).okButtonLabel),
          ),
        ],
      ),
    );
    if (value == null) return;
    final normalized = normalizeBaseUrl(value);
    if (normalized == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(isInsecureServerUrl(value)
                  ? context.l10n.welcomeServerInsecure
                  : context.l10n.welcomeServerInvalid)),
        );
      }
      return;
    }
    onServerChanged?.call(normalized);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: IntrinsicHeight(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: _hero(context)),
                  Padding(
                    padding: withBottomInset(
                        context, const EdgeInsets.fromLTRB(24, 28, 24, 16)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FilledButton(
                          onPressed: () => _open(
                              context, CreateAccountScreen(client: client)),
                          child: Text(l10n.welcomeCreateAccount),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: () =>
                              _open(context, SignInScreen(client: client)),
                          child: Text(l10n.welcomeSignIn),
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: () =>
                              _open(context, RecoveryScreen(client: client)),
                          child: Text(l10n.welcomeRecovery),
                        ),
                        if (onServerChanged != null)
                          TextButton.icon(
                            style: TextButton.styleFrom(
                                foregroundColor:
                                    theme.colorScheme.onSurfaceVariant),
                            icon: const Icon(Icons.dns_outlined),
                            label: Text(
                                l10n.welcomeServer(_serverLabel(connection))),
                            onPressed: () => _changeServer(context),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _hero(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = SpliitColors.of(context);
    // Reached by a push, when signing in again: the way back.
    final canPop = Navigator.of(context).canPop();
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [colors.heroStart, colors.heroEnd],
          ),
          borderRadius:
              const BorderRadius.vertical(bottom: Radius.circular(36)),
        ),
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              if (canPop)
                const Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: BackButton(color: Colors.white),
                ),
              Expanded(
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ExcludeSemantics(
                        child: Container(
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(28),
                          ),
                          child: const Image(
                              image: AssetImage(
                                  'assets/godutch/transparent-logo.png'),
                              height: 56),
                        ),
                      ),
                      const SizedBox(height: 24),
                      Text(
                        l10n.welcomeTitle,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineMedium?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.8),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        l10n.welcomeTagline,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyLarge?.copyWith(
                            color: Colors.white.withValues(alpha: 0.86)),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The server [connection] is on, as people know it: the public API's host
/// is api.spliit.cloud, the service's name spliit.cloud.
String _serverLabel(CloudConnection connection) {
  final uri = Uri.tryParse(connection.baseUrl);
  if (uri == null) return connection.baseUrl;
  final host = uri.host == 'api.spliit.cloud' ? 'spliit.cloud' : uri.host;
  return '$host${uri.hasPort ? ':${uri.port}' : ''}${uri.path == '/' ? '' : uri.path}';
}

/// The signing in and up screens' shared layout: what went wrong, the
/// fields, the one button that submits them, and what else can be done.
class _FormPage extends StatelessWidget {
  const _FormPage({
    required this.title,
    required this.formKey,
    required this.error,
    required this.fields,
    required this.submitLabel,
    required this.busy,
    required this.onSubmit,
    this.afterFields,
    this.below = const [],
  });

  final String title;
  final GlobalKey<FormState> formKey;
  final String? error;
  final List<Widget> fields;
  final String submitLabel;
  final bool busy;
  final VoidCallback onSubmit;

  /// Between the fields and the button.
  final Widget? afterFields;
  final List<Widget> below;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SingleChildScrollView(
        padding:
            withBottomInset(context, const EdgeInsets.fromLTRB(20, 16, 20, 16)),
        // AutofillGroup, so Android's autofill -- Bitwarden, Keyguard, a
        // keychain -- sees the fields as one form to fill and, when the
        // screen closes, offers to save them (Android 8+).
        child: AutofillGroup(
          child: Form(
            key: formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (error case final error?) ...[
                  Semantics(liveRegion: true, child: ErrorMessage(error)),
                  const SizedBox(height: 16),
                ],
                for (final (index, field) in fields.indexed) ...[
                  if (index > 0) const SizedBox(height: 14),
                  field,
                ],
                if (afterFields case final after?)
                  after
                else
                  const SizedBox(height: 24),
                FilledButton(
                  onPressed: busy ? null : onSubmit,
                  child: busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(submitLabel),
                ),
                if (below.isNotEmpty) const SizedBox(height: 12),
                ...below,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The email field, as it is on both email screens.
class _EmailField extends StatelessWidget {
  const _EmailField(this.controller,
      {required this.autofillHints, this.autofocus = false});

  final TextEditingController controller;
  final List<String> autofillHints;
  final bool autofocus;

  static bool valid(String email) =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return TextFormField(
      controller: controller,
      autofocus: autofocus,
      keyboardType: TextInputType.emailAddress,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: autofillHints,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(labelText: l10n.signInEmail),
      validator: (value) {
        final email = value?.trim() ?? '';
        if (email.isEmpty) return l10n.commonRequired;
        return valid(email) ? null : l10n.signInEmailInvalid;
      },
    );
  }
}

/// A password field that can show what was typed.
class _PasswordField extends StatefulWidget {
  const _PasswordField(this.controller,
      {required this.autofillHints, required this.onSubmitted, this.helper});

  final TextEditingController controller;
  final List<String> autofillHints;
  final VoidCallback onSubmitted;
  final String? helper;

  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  bool _obscure = true;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return TextFormField(
      controller: widget.controller,
      obscureText: _obscure,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: widget.autofillHints,
      textInputAction: TextInputAction.done,
      onFieldSubmitted: (_) => widget.onSubmitted(),
      decoration: InputDecoration(
        labelText: l10n.signInPassword,
        helperText: widget.helper,
        suffixIcon: IconButton(
          icon: Icon(_obscure
              ? Icons.visibility_outlined
              : Icons.visibility_off_outlined),
          tooltip: _obscure ? l10n.signInShowPassword : l10n.signInHidePassword,
          onPressed: () => setState(() => _obscure = !_obscure),
        ),
      ),
      validator: (value) =>
          (value == null || value.isEmpty) ? l10n.commonRequired : null,
    );
  }
}

/// Creates the fork's anonymous account: a name, no email, no social login.
class CreateAccountScreen extends StatefulWidget {
  const CreateAccountScreen({super.key, required this.client});

  final SpliitClient client;

  @override
  State<CreateAccountScreen> createState() => _CreateAccountScreenState();
}

class _CreateAccountScreenState extends State<CreateAccountScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final account =
          await widget.client.signInAnonymously(name: _name.text.trim());
      if (!mounted) return;
      final completed = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (sheetContext) => RecoverySetupScreen(
            client: widget.client,
            account: account,
            onSignOut: () async {
              await widget.client.signOut();
              if (sheetContext.mounted) Navigator.of(sheetContext).pop(false);
            },
          ),
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pop(completed == true ? account : null);
    } catch (e, st) {
      ErrorReporter.instance
          .report(e, st, operation: 'Creating a cloud account');
      if (!mounted) return;
      setState(() =>
          _error = authErrorText(context, e, context.l10n.createAccountFailed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// An email account signs in once its address is verified, so its screen
  /// leads to Sign in, whose account this screen hands on.
  Future<void> _withEmail() async {
    final navigator = Navigator.of(context);
    final email = await navigator.push<String>(MaterialPageRoute(
        builder: (_) => EmailSignUpScreen(client: widget.client)));
    if (email == null || !mounted) return;
    final account = await navigator.push<CloudAccount>(MaterialPageRoute(
        builder: (_) =>
            SignInScreen(client: widget.client, initialEmail: email)));
    if (account != null && mounted) navigator.pop(account);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _FormPage(
      title: l10n.createAccountTitle,
      formKey: _formKey,
      error: _error,
      busy: _busy,
      onSubmit: _submit,
      submitLabel: l10n.createAccountSubmit,
      fields: [
        TextFormField(
          controller: _name,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => _submit(),
          decoration: InputDecoration(
            labelText: l10n.createAccountNameLabel,
            helperText: l10n.createAccountNameHelper,
          ),
          validator: (value) {
            final name = value?.trim() ?? '';
            if (name.isEmpty) return l10n.commonRequired;
            if (name.length < 2) return l10n.createAccountNameShort;
            return null;
          },
        ),
      ],
      below: [
        TextButton(
          onPressed: _busy ? null : _withEmail,
          child: Text(l10n.signUpEmailTitle),
        ),
      ],
    );
  }
}

/// Creates a regular email account. Cloud sends a verification link; the
/// account can sign in once that link has been opened (the web page
/// completes it, then this app's Sign in works). Pops the email it was
/// created with.
class EmailSignUpScreen extends StatefulWidget {
  const EmailSignUpScreen({super.key, required this.client});

  final SpliitClient client;

  @override
  State<EmailSignUpScreen> createState() => _EmailSignUpScreenState();
}

class _EmailSignUpScreenState extends State<EmailSignUpScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final email = _email.text.trim();
    try {
      await widget.client.signUpWithEmail(
        name: _name.text.trim(),
        email: email,
        password: _password.text,
      );
      if (!mounted) return;
      await showConfirmDialog(context,
          title: context.l10n.signUpEmailSentTitle,
          message: [context.l10n.signUpEmailSent],
          cancel: MaterialLocalizations.of(context).okButtonLabel);
      if (!mounted) return;
      Navigator.of(context).pop(email);
    } catch (e, st) {
      ErrorReporter.instance
          .report(e, st, operation: 'Creating an email account');
      if (!mounted) return;
      setState(() =>
          _error = authErrorText(context, e, context.l10n.signUpEmailFailed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _FormPage(
      title: l10n.signUpEmailTitle,
      formKey: _formKey,
      error: _error,
      busy: _busy,
      onSubmit: _submit,
      submitLabel: l10n.signUpEmailSubmit,
      fields: [
        TextFormField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          autofillHints: const [AutofillHints.name],
          autocorrect: false,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(labelText: l10n.createAccountNameLabel),
          validator: (value) => (value == null || value.trim().isEmpty)
              ? l10n.commonRequired
              : null,
        ),
        _EmailField(_email, autofillHints: const [
          AutofillHints.newUsername,
          AutofillHints.email,
        ]),
        _PasswordField(
          _password,
          // A new password, so managers offer to generate and save one
          // rather than fill an old one in.
          autofillHints: const [AutofillHints.newPassword],
          helper: l10n.signUpPasswordRules,
          onSubmitted: _submit,
        ),
      ],
    );
  }
}

class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key, required this.client, this.initialEmail});

  final SpliitClient client;
  final String? initialEmail;

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _email = TextEditingController(text: widget.initialEmail);
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final account = await widget.client.signInWithEmail(
        email: _email.text.trim(),
        password: _password.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(account);
    } catch (e, st) {
      ErrorReporter.instance
          .report(e, st, operation: 'Signing in to Spliit Cloud');
      if (!mounted) return;
      setState(
          () => _error = authErrorText(context, e, context.l10n.signInFailed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forgot() async {
    final email = _email.text.trim();
    if (!_EmailField.valid(email)) {
      setState(() => _error = context.l10n.signInEmailInvalid);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.client.requestPasswordReset(email);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.passwordResetSent)),
      );
    } catch (e, st) {
      ErrorReporter.instance
          .report(e, st, operation: 'Requesting a password reset');
      if (!mounted) return;
      setState(() => _error =
          authErrorText(context, e, context.l10n.passwordResetFailed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Over this screen rather than in its place: a replaced route's answer
  /// never reaches the screen waiting for it, and the account was lost.
  Future<void> _createInstead() async {
    final account = await Navigator.of(context).push<CloudAccount>(
        MaterialPageRoute(
            builder: (_) => CreateAccountScreen(client: widget.client)));
    if (account != null && mounted) Navigator.of(context).pop(account);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _FormPage(
      title: l10n.signInTitle,
      formKey: _formKey,
      error: _error,
      busy: _busy,
      onSubmit: _submit,
      submitLabel: l10n.signInSubmit,
      fields: [
        // Signs the account in, so a manager fills it in; both hints,
        // since managers look for either.
        _EmailField(_email,
            autofocus: widget.initialEmail == null,
            autofillHints: const [
              AutofillHints.username,
              AutofillHints.email,
            ]),
        _PasswordField(
          _password,
          autofillHints: const [AutofillHints.password],
          onSubmitted: _submit,
        ),
      ],
      afterFields: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(
            onPressed: _busy ? null : _forgot,
            child: Text(l10n.signInForgot),
          ),
        ),
      ),
      below: [
        TextButton(
          onPressed: _busy ? null : _createInstead,
          child: Text(l10n.signInNoAccount, textAlign: TextAlign.center),
        ),
      ],
    );
  }
}

/// Pastes a saved anonymous recovery link or its code.
class RecoveryScreen extends StatefulWidget {
  const RecoveryScreen({super.key, required this.client, this.initialLink});

  final SpliitClient client;

  /// The link the app was opened with.
  final String? initialLink;

  @override
  State<RecoveryScreen> createState() => _RecoveryScreenState();
}

class _RecoveryScreenState extends State<RecoveryScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _code = TextEditingController(text: widget.initialLink);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    final l10n = context.l10n;
    final code = parseRecoveryLink(_code.text);
    if (code == null) {
      setState(() => _error = l10n.recoveryFailed);
      return;
    }
    // The code is the whole account: it only ever goes to the server it's
    // for. One typed without its link can't say.
    final link = RegExp(r'https?://\S+', caseSensitive: false)
        .firstMatch(_code.text)
        ?.group(0);
    final host = link == null ? '' : Uri.tryParse(link)?.host ?? '';
    final connection = widget.client.connection;
    if (host.isNotEmpty &&
        !sameCloudHost(host, Uri.parse(connection.baseUrl).host)) {
      setState(() =>
          _error = l10n.recoveryOtherServer(host, _serverLabel(connection)));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final account = await widget.client.signInWithRecoveryCode(code);
      if (!mounted) return;
      Navigator.of(context).pop(account);
    } catch (e, st) {
      ErrorReporter.instance
          .report(e, st, operation: 'Recovering a cloud account');
      if (!mounted) return;
      setState(
          () => _error = authErrorText(context, e, l10n.recoveryFailed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _FormPage(
      title: l10n.recoveryTitle,
      formKey: _formKey,
      error: _error,
      busy: _busy,
      onSubmit: _submit,
      submitLabel: l10n.recoverySubmit,
      fields: [
        TextFormField(
          controller: _code,
          autofocus: widget.initialLink == null,
          minLines: 1,
          maxLines: 3,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: l10n.recoveryPasteLabel,
            helperText: l10n.recoveryPasteHelper,
          ),
          validator: (value) => (value == null || value.trim().isEmpty)
              ? l10n.commonRequired
              : null,
        ),
      ],
    );
  }
}

/// Full-screen, non-dismissible recovery setup used after anonymous
/// sign-up and on launch while Cloud still reports setup incomplete.
///
/// Cloud refuses every account-bound API (including the group list) until
/// the recovery link is acknowledged (`ANONYMOUS_SETUP_REQUIRED`), so this
/// gate is part of the account, not an optional reminder.
class RecoverySetupScreen extends StatefulWidget {
  const RecoverySetupScreen({
    super.key,
    required this.client,
    required this.account,
    this.onSignOut,
    this.onDone,
  });

  final SpliitClient client;
  final CloudAccount account;
  final Future<void> Function()? onSignOut;
  final VoidCallback? onDone;

  @override
  State<RecoverySetupScreen> createState() => _RecoverySetupScreenState();
}

class _RecoverySetupScreenState extends State<RecoverySetupScreen> {
  AnonymousRecoveryKey? _key;
  bool _busy = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _setup();
  }

  Future<void> _setup() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final key = await widget.client.setupAnonymousRecovery();
      if (!mounted) return;
      setState(() {
        _key = key;
        _busy = false;
      });
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Creating a recovery link');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.kind == ErrorKind.connection
            ? context.l10n.errorConnection
            : context.l10n.recoverySetupFailed;
      });
    }
  }

  Future<void> _copy() async {
    final key = _key;
    if (key == null) return;
    await Clipboard.setData(ClipboardData(text: key.recoveryUrl));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.recoveryCopied)),
    );
  }

  Future<void> _share() async {
    final key = _key;
    if (key == null) return;
    await SharePlus.instance.share(ShareParams(
        text: key.recoveryUrl, subject: context.l10n.recoveryTitle));
  }

  /// No link was saved yet: signing out now loses the account.
  Future<void> _signOut() async {
    final l10n = context.l10n;
    final confirmed = await showConfirmDialog(context,
        title: l10n.accountSignOut,
        message: [l10n.accountSignOutNoRecovery],
        action: l10n.accountSignOut,
        destructive: true);
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    await widget.onSignOut!();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _done() async {
    final key = _key;
    if (key == null) return;
    setState(() => _busy = true);
    try {
      await widget.client.acknowledgeAnonymousRecovery(key.code);
      if (!mounted) return;
      if (widget.onDone != null) {
        widget.onDone!();
      } else {
        Navigator.of(context).pop(true);
      }
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Confirming a recovery link');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.kind == ErrorKind.connection
            ? context.l10n.errorConnection
            : context.l10n.recoverySetupFailed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final key = _key;
    return PopScope(
      canPop: false,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.recoverySaveTitle),
          automaticallyImplyLeading: false,
        ),
        body: SingleChildScrollView(
          padding: withBottomInset(context, const EdgeInsets.all(20)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(Icons.key_outlined,
                  size: 48, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 16),
              Text(l10n.recoverySaveBody,
                  style: Theme.of(context).textTheme.bodyLarge),
              const SizedBox(height: 20),
              if (_busy)
                const Center(child: CircularProgressIndicator())
              else if (_error != null) ...[
                ErrorMessage(_error!),
                const SizedBox(height: 12),
                OutlinedButton(
                    onPressed: _setup, child: Text(l10n.commonRetry)),
              ] else if (key != null) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: SelectableText(
                    key.recoveryUrl,
                    style:
                        const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  ),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.copy),
                      label: Text(l10n.recoveryCopy),
                      onPressed: _copy,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.share_outlined),
                      label: Text(l10n.recoveryShare),
                      onPressed: _share,
                    ),
                  ),
                ]),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _busy || _error != null ? null : _done,
                child: Text(l10n.recoveryDone),
              ),
              if (widget.onSignOut != null)
                TextButton(
                  onPressed: _busy ? null : _signOut,
                  child: Text(l10n.accountSignOut),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The recovery link again, from the account screen.
///
/// Returns true once the user confirms they saved it, false when they
/// skipped. Either way the account already exists; this only decides
/// whether the safeguard is marked as done.
Future<bool> showRecoveryLinkSheet(
  BuildContext context, {
  required SpliitClient client,
  required CloudAccount account,
}) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _RecoveryLinkSheet(client: client, account: account),
  );
  return saved ?? false;
}

class _RecoveryLinkSheet extends StatefulWidget {
  const _RecoveryLinkSheet({required this.client, required this.account});

  final SpliitClient client;
  final CloudAccount account;

  @override
  State<_RecoveryLinkSheet> createState() => _RecoveryLinkSheetState();
}

class _RecoveryLinkSheetState extends State<_RecoveryLinkSheet> {
  AnonymousRecoveryKey? _key;
  bool _busy = true;
  bool _copied = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _setup();
  }

  Future<void> _setup() async {
    try {
      AnonymousRecoveryKey key;
      try {
        key = await widget.client.setupAnonymousRecovery();
      } on CloudAuthException catch (e) {
        // An already-saved key can't be shown again; replacing it is the
        // only way to get a new copy, and the server asks for an explicit
        // confirmation before doing so.
        if (e.code != 'RECOVERY_KEY_ALREADY_ACKNOWLEDGED') rethrow;
        key = await widget.client.replaceAnonymousRecovery();
      }
      if (!mounted) return;
      setState(() {
        _key = key;
        _busy = false;
      });
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Creating a recovery link');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.kind == ErrorKind.connection
            ? context.l10n.errorConnection
            : context.l10n.recoverySetupFailed;
      });
    }
  }

  Future<void> _copy() async {
    final key = _key;
    if (key == null) return;
    await Clipboard.setData(ClipboardData(text: key.recoveryUrl));
    if (!mounted) return;
    setState(() => _copied = true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.recoveryCopied)),
    );
  }

  Future<void> _share() async {
    final key = _key;
    if (key == null) return;
    await SharePlus.instance.share(
      ShareParams(text: key.recoveryUrl, subject: context.l10n.recoveryTitle),
    );
  }

  Future<void> _done() async {
    final key = _key;
    if (key == null) {
      Navigator.of(context).pop(false);
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.client.acknowledgeAnonymousRecovery(key.code);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Confirming a recovery link');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.kind == ErrorKind.connection
            ? context.l10n.errorConnection
            : context.l10n.recoverySetupFailed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final key = _key;
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 4,
        bottom: MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(Icons.key_outlined,
                size: 36, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 12),
            Text(l10n.recoverySaveTitle,
                textAlign: TextAlign.center,
                style: Theme.of(context)
                    .textTheme
                    .titleLarge
                    ?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(
              l10n.recoverySaveBody,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            if (_busy)
              const Center(child: CircularProgressIndicator())
            else if (_error != null)
              ErrorMessage(_error!, textAlign: TextAlign.center)
            else if (key != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: SelectableText(
                  key.recoveryUrl,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: Icon(_copied ? Icons.check : Icons.copy),
                      label: Text(l10n.recoveryCopy),
                      onPressed: _copy,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.share_outlined),
                      label: Text(l10n.recoveryShare),
                      onPressed: _share,
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy || _error != null ? null : _done,
              child: Text(l10n.recoveryDone),
            ),
            TextButton(
              onPressed: _busy ? null : () => Navigator.of(context).pop(false),
              child: Text(l10n.recoverySkip),
            ),
          ],
        ),
      ),
    );
  }
}
