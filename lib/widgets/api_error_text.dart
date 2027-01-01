import 'package:flutter/widgets.dart';

import '../api/spliit_client.dart';
import '../l10n/context_l10n.dart';
import '../services/error_reporting.dart';

/// What to tell the user about a request the server refused, in the app's
/// language. The server's own words, which are English, only where the app
/// has none for the case and is in English itself. [forbidden] says who may
/// do it, when the screen knows.
String apiErrorText(BuildContext context, SpliitApiException error,
    {String? forbidden}) {
  final l10n = context.l10n;
  if (classifyError(error) == ErrorKind.connection) return l10n.errorConnection;
  if (error.isUnauthorized) return l10n.cloudSignInRequired;
  if (error.isForbidden) return forbidden ?? l10n.errorForbidden;
  if (error.statusCode == 429) return l10n.errorRateLimited;
  final message = error.message?.trim() ?? '';
  if (message.isNotEmpty && context.appLocale.languageCode == 'en') return message;
  if (error.isNotFound) return l10n.errorNotFound;
  return l10n.errorServerRefused;
}

/// As [apiErrorText], for signing in and up. [fallback] is what the screen
/// says when the reason has no words of its own.
String authErrorText(BuildContext context, Object error, String fallback) {
  final l10n = context.l10n;
  if (classifyError(error) == ErrorKind.connection) return l10n.errorConnection;
  if (error is! CloudAuthException) return fallback;
  if (error.statusCode == 429) return l10n.errorRateLimited;
  return switch (error.code) {
    'INVALID_EMAIL_OR_PASSWORD' => l10n.authInvalidCredentials,
    'EMAIL_NOT_VERIFIED' => l10n.authEmailNotVerified,
    'USER_ALREADY_EXISTS' ||
    'USER_ALREADY_EXISTS_USE_ANOTHER_EMAIL' =>
      l10n.authAccountExists,
    'ANONYMOUS_SIGNUP_ACCOUNT_CONFLICT' => l10n.authSignOutFirst,
    'ANONYMOUS_SIGNUP_RATE_LIMITED' => l10n.errorRateLimited,
    'EMAIL_AUTH_DISABLED' => l10n.authEmailDisabled,
    'PASSWORD_POLICY_NOT_MET' ||
    'PASSWORD_TOO_SHORT' =>
      l10n.signUpPasswordRules,
    'INVALID_EMAIL' => l10n.signInEmailInvalid,
    _ => error.message.isNotEmpty &&
            error.code != null &&
            context.appLocale.languageCode == 'en'
        ? error.message
        : fallback,
  };
}
