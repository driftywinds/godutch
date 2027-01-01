import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'widgets/grouped_section.dart';
import 'widgets/top_bar_buttons.dart';

/// Shared iOS-compatible identity colors; see THIRD_PARTY_NOTICES.md.
const monogramPalette = <Color>[
  Color(0xff059669),
  Color(0xff0891B2),
  Color(0xff6366F1),
  Color(0xffBE185D),
  Color(0xffEA580C),
  Color(0xffCA8A04),
  Color(0xff4D7C0F),
  Color(0xff7C3AED),
];

/// The app's own emerald (docs/decisions/ui-theme.md): deep enough in light
/// mode for white text on it, and for itself as text on a card (5.5:1),
/// which spliit-ios's #059669 isn't; bright on dark.
const _accentLight = Color(0xff047857);
const _accentDark = Color(0xff34D399);

/// The page, the cards and the text on them: near-neutral, with just enough
/// green to belong to the accent, and far enough apart that the cards stand
/// off the page and captions are read without effort.
ColorScheme _scheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final seeded = ColorScheme.fromSeed(
    seedColor: dark ? _accentDark : _accentLight,
    brightness: brightness,
  );
  return dark
      ? seeded.copyWith(
          primary: _accentDark,
          onPrimary: const Color(0xff04281C),
          primaryContainer: const Color(0xff12402F),
          onPrimaryContainer: const Color(0xffA7F3D0),
          secondaryContainer: const Color(0xff22332C),
          onSecondaryContainer: const Color(0xffD5E5DD),
          // The amount red: Material's own (#FFB4AB) is a pale pink that
          // reads faint (#217, Kenneth).
          error: const Color(0xffFF8A9B),
          surface: const Color(0xff0B1210),
          surfaceContainerLowest: const Color(0xff070C0A),
          surfaceContainerLow: const Color(0xff101916),
          surfaceContainer: const Color(0xff17211D),
          surfaceContainerHigh: const Color(0xff1E2A25),
          surfaceContainerHighest: const Color(0xff27352F),
          onSurface: const Color(0xffEAF2EE),
          onSurfaceVariant: const Color(0xffA3B3AB),
          outline: const Color(0xff7B8C84),
          outlineVariant: const Color(0xff2C3A34),
        )
      : seeded.copyWith(
          primary: _accentLight,
          onPrimary: Colors.white,
          primaryContainer: const Color(0xffD3F5E5),
          onPrimaryContainer: const Color(0xff064E3B),
          secondaryContainer: const Color(0xffE4EFEA),
          onSecondaryContainer: const Color(0xff1F3A30),
          error: const Color(0xffB4233C),
          surface: const Color(0xffF2F6F4),
          surfaceContainerLowest: Colors.white,
          surfaceContainerLow: const Color(0xffF2F6F4),
          surfaceContainer: const Color(0xffEBF1EE),
          surfaceContainerHigh: const Color(0xffE4EBE8),
          surfaceContainerHighest: const Color(0xffDCE5E1),
          onSurface: const Color(0xff10201A),
          onSurfaceVariant: const Color(0xff54645D),
          outline: const Color(0xff84958D),
          outlineVariant: const Color(0xffDBE4E0),
        );
}

/// A color as a soft tile behind a glyph or initials, and the same color
/// deep (or, in dark, light) enough to read on it: a list of people or
/// categories in solid colors shouted over the amounts beside it.
({Color background, Color foreground}) softTint(BuildContext context, Color color) {
  final scheme = Theme.of(context).colorScheme;
  final card = GroupedSection.cardColorOf(scheme);
  return scheme.brightness == Brightness.dark
      ? (
          background: Color.alphaBlend(color.withValues(alpha: 0.28), card),
          foreground: Color.lerp(color, Colors.white, 0.62)!,
        )
      : (
          background: Color.alphaBlend(color.withValues(alpha: 0.14), card),
          foreground: Color.lerp(color, Colors.black, 0.42)!,
        );
}

ThemeData _appTheme(Brightness brightness, {bool highContrast = false}) {
  final dark = brightness == Brightness.dark;
  final spliitColors = switch ((dark, highContrast)) {
    (false, false) => SpliitColors.light,
    (true, false) => SpliitColors.dark,
    (false, true) => SpliitColors.lightHighContrast,
    (true, true) => SpliitColors.darkHighContrast,
  };
  final colorScheme = _scheme(brightness);
  final theme = ThemeData(
    useMaterial3: true,
    colorScheme: colorScheme,
    // The system font's own letter spacing, as native apps on iOS, stock
    // Android and One UI have it: Material 3's type scale adds up to half
    // a point between letters (0.5 on body text), which spread ours wider
    // than any of them (#231, Kenneth).
    // With the scheme, as ThemeData's own default, so text keeps its
    // onSurface color rather than pure black or white (#232 review).
    typography: Typography.material2021(
      platform: defaultTargetPlatform,
      colorScheme: colorScheme,
      englishLike: _systemLetterSpacing(Typography.englishLike2021),
      dense: _systemLetterSpacing(Typography.dense2021),
      tall: _systemLetterSpacing(Typography.tall2021),
    ),
    extensions: [spliitColors],
  );
  // One base background for every screen, its app bar, the group
  // screen's tab bar and sheets (#186 review), so nothing changes color
  // from screen to screen, nor in the strip under them that the app
  // paints in this color (main.dart). Grouped cards (GroupedSection)
  // stand a step lighter off it.
  final base = colorScheme.surface;
  // Menus in the page's color in light mode, the lines' between card rows
  // too; in dark the cards', since the lines' lighter tone over a whole
  // menu left the emerald check and the red under 4.5:1 (#217, Kenneth).
  final menuColor = dark ? GroupedSection.cardColorOf(colorScheme) : base;
  return theme.copyWith(
    scaffoldBackgroundColor: base,
    // The bar keeps the page's color when content scrolls under it,
    // flat, instead of Material's darker tint and shadow (#188).
    // Back and close in a circle, as the top bar's other buttons (#228).
    actionIconTheme: ActionIconThemeData(
      // Flutter's own back icons (BackButtonIcon): on iOS the centered
      // rounded chevron, not Icons.adaptive's, which sits left in its box.
      backButtonIconBuilder: (context) => topBarCircleIcon(
          context,
          switch (Theme.of(context).platform) {
            TargetPlatform.iOS || TargetPlatform.macOS => Icons.arrow_back_ios_new_rounded,
            _ => Icons.arrow_back,
          }),
      closeButtonIconBuilder: (context) => topBarCircleIcon(context, Icons.close),
    ),
    appBarTheme: AppBarTheme(
      leadingWidth: TopBarButtons.leadingWidth,
      backgroundColor: base,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: theme.textTheme.titleLarge?.copyWith(
          fontSize: 21, fontWeight: FontWeight.w700, letterSpacing: -0.4),
    ),
    // Fields as filled, rounded boxes in the cards' color. A form whose
    // fields sit on cards draws them without (see ExpenseScreen).
    inputDecorationTheme: _fields(colorScheme),
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
      minimumSize: const Size(64, 52),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
      shape: _buttonShape,
      textStyle: _buttonText(theme),
    )),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
      minimumSize: const Size(64, 52),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
      shape: _buttonShape,
      side: BorderSide(color: colorScheme.outlineVariant, width: 1.5),
      backgroundColor: GroupedSection.cardColorOf(colorScheme),
      textStyle: _buttonText(theme),
    )),
    textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
      minimumSize: const Size(64, 48),
      shape: _buttonShape,
      textStyle: _buttonText(theme),
    )),
    dialogTheme: DialogThemeData(
      backgroundColor: dark
          ? colorScheme.surfaceContainerHigh
          : GroupedSection.cardColorOf(colorScheme),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
      titleTextStyle: theme.textTheme.titleLarge
          ?.copyWith(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      linearTrackColor: colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(8),
    ),
    // Menus as One UI's pop-up menus (#217), on every platform: in
    // [menuColor], well rounded, with a soft shadow and no tint, dropping
    // below their button rather than covering it.
    popupMenuTheme: PopupMenuThemeData(
      color: menuColor,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shadowColor: Colors.black.withValues(alpha: dark ? 0.6 : 0.25),
      // A hairline edge, so the menu reads on a page or card of nearly its
      // own color: a shade darker in light mode, and in dark a shade
      // lighter, halfway to the lines' tone between card rows, since a
      // darker edge vanishes on the black page (#217, Kenneth).
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(
              width: 0.5,
              color: dark
                  ? Color.lerp(menuColor, GroupedDivider.darkColor, 0.5)!
                  : Color.alphaBlend(Colors.black.withValues(alpha: 0.08), menuColor))),
      menuPadding: const EdgeInsets.symmetric(vertical: 8),
      position: PopupMenuPosition.under,
      // 17, as iOS's body text, a step over bodyLarge's 16, so the
      // labels hold their own beside the 24pt icons.
      // Dimmed when disabled, as Material's own menu style does: the menu
      // relies on this style to dim a disabled row's label (#227 review).
      labelTextStyle: WidgetStateProperty.resolveWith((states) =>
          theme.textTheme.bodyLarge?.copyWith(
              fontSize: 17,
              letterSpacing: bodyLargeLetterSpacing,
              color: states.contains(WidgetState.disabled)
                  ? colorScheme.onSurface.withValues(alpha: 0.38)
                  : colorScheme.onSurface)),
      iconColor: colorScheme.onSurfaceVariant,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: base,
      indicatorColor: colorScheme.primaryContainer,
      labelTextStyle: WidgetStateProperty.resolveWith((states) =>
          theme.textTheme.labelMedium?.copyWith(
              fontWeight: states.contains(WidgetState.selected)
                  ? FontWeight.w700
                  : FontWeight.w500,
              color: states.contains(WidgetState.selected)
                  ? colorScheme.onSurface
                  : colorScheme.onSurfaceVariant)),
      iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(
          color: states.contains(WidgetState.selected)
              ? colorScheme.onPrimaryContainer
              : colorScheme.onSurfaceVariant)),
    ),
    // In dark, sheets a step off the black page, 2/3 of the way to the
    // cards, so a sheet stands off the dimmed screen behind it and its own
    // cards still stand off it (#239). The handle dimmed there too, as
    // iOS's grabber.
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor:
          dark ? Color.lerp(base, GroupedSection.cardColorOf(colorScheme), 2 / 3) : base,
      dragHandleColor: dark ? colorScheme.onSurfaceVariant.withValues(alpha: 0.4) : null,
      // And a hairline lighter edge in dark, as iOS's sheets, to mark
      // where the sheet ends; Material's own corners.
      shape: dark
          ? RoundedRectangleBorder(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.15), width: 0.5),
            )
          : null,
    ),
    // The add buttons in the solid accent, the one thing on a screen that
    // is: what the app is for.
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: colorScheme.primary,
      foregroundColor: colorScheme.onPrimary,
      elevation: 3,
      extendedTextStyle: _buttonText(theme),
      extendedPadding: const EdgeInsets.symmetric(horizontal: 20),
    ),
    // Captions under a row's title (dates, counts, who paid) in the
    // dimmed secondary color, a step back from the titles (#211).
    listTileTheme: ListTileThemeData(
      // Rows a step more compact than Material's (#233), nearer iOS's:
      // 4 off each default height, 52 for one line, 68 for two.
      visualDensity: const VisualDensity(vertical: -1),
      subtitleTextStyle:
          theme.textTheme.bodyMedium?.copyWith(
              color: spliitColors.secondaryContent, letterSpacing: captionLetterSpacing),
    ),
    dividerTheme: DividerThemeData(
      color: theme.colorScheme.outlineVariant,
      thickness: 1,
    ),
  );
}

final _buttonShape =
    RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));

/// With a line height of its own: the theme's styles only get theirs from
/// the locale later, and the font's default is a little under it.
TextStyle? _buttonText(ThemeData theme) => theme.textTheme.labelLarge
    ?.copyWith(fontSize: 15, height: 20 / 15, fontWeight: FontWeight.w600);

InputDecorationTheme _fields(ColorScheme scheme) {
  OutlineInputBorder border(Color color, [double width = 1.5]) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: color, width: width));
  return InputDecorationTheme(
    filled: true,
    fillColor: GroupedSection.cardColorOf(scheme),
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
    border: border(scheme.outlineVariant),
    enabledBorder: border(scheme.outlineVariant),
    disabledBorder: border(scheme.outlineVariant.withValues(alpha: 0.5)),
    focusedBorder: border(scheme.primary, 2),
    errorBorder: border(scheme.error),
    focusedErrorBorder: border(scheme.error, 2),
    errorMaxLines: 3,
    helperMaxLines: 3,
  );
}

/// The colors spliit-ios adds on top of the system palette (its
/// `Palette.swift`; see THIRD_PARTY_NOTICES.md): the money axis and two
/// brand accents. Everything else comes from the color scheme.
@immutable
class SpliitColors extends ThemeExtension<SpliitColors> {
  const SpliitColors({
    required this.moneyPositive,
    required this.moneyNegative,
    required this.brandSecondary,
    required this.brandAccentSoft,
    required this.secondaryContent,
    required this.secondaryMoneyOpacity,
    required this.heroStart,
    required this.heroEnd,
    required this.notice,
    required this.noticeSoft,
  });

  /// Owed to you.
  final Color moneyPositive;

  /// You owe.
  final Color moneyNegative;

  /// Rare by design: the occasional accent that isn't about money.
  final Color brandSecondary;

  /// The accent at a whisper, behind an empty state's icon.
  final Color brandAccentSoft;

  /// Less important text and icons, a step back from the content:
  /// section headers, row captions, marks (#211). At least 4.5:1 on the
  /// cards and the page.
  final Color secondaryContent;

  /// How much of their color what you lent or owe keeps (#211).
  final double secondaryMoneyOpacity;

  /// The card a screen leads with, its two ends; what's on it is white.
  final Color heroStart;
  final Color heroEnd;

  /// A notice about the whole screen: its icon, and the card behind it.
  final Color notice;
  final Color noticeSoft;

  static const light = SpliitColors(
    moneyPositive: Color(0xff047857),
    moneyNegative: Color(0xffC2334A),
    brandSecondary: Color(0xffBE185D),
    brandAccentSoft: Color(0xffECFDF5),
    secondaryContent: Color(0xff5B6B64),
    secondaryMoneyOpacity: 1,
    heroStart: Color(0xff065F46),
    heroEnd: Color(0xff08704F),
    notice: Color(0xff92400E),
    noticeSoft: Color(0xffFEF0CD),
  );

  static const dark = SpliitColors(
    moneyPositive: Color(0xff34D399),
    moneyNegative: Color(0xffFF8A9B),
    brandSecondary: Color(0xffEC4899),
    brandAccentSoft: Color(0x2910B981),
    secondaryContent: Color(0xff9BABA3),
    secondaryMoneyOpacity: 1,
    heroStart: Color(0xff0A4534),
    heroEnd: Color(0xff0B5F47),
    notice: Color(0xffFBBF24),
    noticeSoft: Color(0xff2F2611),
  );

  /// With the system's Increase Contrast: secondary content undimmed,
  /// the light and dark schemes' onSurfaceVariant.
  static final lightHighContrast = light.copyWith(
      secondaryContent: const Color(0xff33413B), secondaryMoneyOpacity: 1);
  static final darkHighContrast = dark.copyWith(
      secondaryContent: const Color(0xffCBD8D1), secondaryMoneyOpacity: 1);

  /// The app theme's colors, or the defaults for the ambient brightness
  /// where the theme has none (a test's bare MaterialApp).
  static SpliitColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<SpliitColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  SpliitColors copyWith({
    Color? moneyPositive,
    Color? moneyNegative,
    Color? brandSecondary,
    Color? brandAccentSoft,
    Color? secondaryContent,
    double? secondaryMoneyOpacity,
    Color? heroStart,
    Color? heroEnd,
    Color? notice,
    Color? noticeSoft,
  }) =>
      SpliitColors(
        moneyPositive: moneyPositive ?? this.moneyPositive,
        moneyNegative: moneyNegative ?? this.moneyNegative,
        brandSecondary: brandSecondary ?? this.brandSecondary,
        brandAccentSoft: brandAccentSoft ?? this.brandAccentSoft,
        secondaryContent: secondaryContent ?? this.secondaryContent,
        secondaryMoneyOpacity: secondaryMoneyOpacity ?? this.secondaryMoneyOpacity,
        heroStart: heroStart ?? this.heroStart,
        heroEnd: heroEnd ?? this.heroEnd,
        notice: notice ?? this.notice,
        noticeSoft: noticeSoft ?? this.noticeSoft,
      );

  @override
  SpliitColors lerp(SpliitColors? other, double t) {
    if (other == null) return this;
    return SpliitColors(
      moneyPositive: Color.lerp(moneyPositive, other.moneyPositive, t)!,
      moneyNegative: Color.lerp(moneyNegative, other.moneyNegative, t)!,
      brandSecondary: Color.lerp(brandSecondary, other.brandSecondary, t)!,
      brandAccentSoft: Color.lerp(brandAccentSoft, other.brandAccentSoft, t)!,
      secondaryContent: Color.lerp(secondaryContent, other.secondaryContent, t)!,
      secondaryMoneyOpacity:
          lerpDouble(secondaryMoneyOpacity, other.secondaryMoneyOpacity, t)!,
      heroStart: Color.lerp(heroStart, other.heroStart, t)!,
      heroEnd: Color.lerp(heroEnd, other.heroEnd, t)!,
      notice: Color.lerp(notice, other.notice, t)!,
      noticeSoft: Color.lerp(noticeSoft, other.noticeSoft, t)!,
    );
  }
}

/// Go Dutch's light theme -- Material 3, seeded from spliit-ios's
/// emerald accent.
/// Paired with [goDutchDarkTheme] below so the app actually has
/// something to switch to when the system is in dark mode (issue #25;
/// see the doc comment on [GoDutchApp]'s `MaterialApp` for why a
/// `darkTheme` was the whole bug).
ThemeData get goDutchLightTheme => _appTheme(Brightness.light);

/// Go Dutch's dark theme -- same Material 3 + emerald seed as
/// [goDutchLightTheme], opposite [Brightness.dark], so system dark
/// mode gets a genuinely dark version of this app's own look rather
/// than a generic Material dark theme.
ThemeData get goDutchDarkTheme => _appTheme(Brightness.dark);

/// The themes with the system's Increase Contrast on (iOS's
/// accessibility setting; MaterialApp picks them by itself): secondary
/// content undimmed (#211).
ThemeData get goDutchLightHighContrastTheme =>
    _appTheme(Brightness.light, highContrast: true);
ThemeData get goDutchDarkHighContrastTheme => _appTheme(Brightness.dark, highContrast: true);

/// The system status/navigation bar styling for the given [theme]'s
/// current brightness -- issue #24 follow-up: without this, Android
/// draws the bottom gesture/nav bar as an opaque near-black scrim (its
/// "enforced contrast" background, meant for apps that never set a
/// color at all) instead of blending with the app underneath it, the
/// way most well-behaved edge-to-edge apps look. Matches the nav bar to
/// [ThemeData.scaffoldBackgroundColor] -- what a screen's own content
/// actually shows through to -- rather than a fixed color, so it stays
/// correct across both [goDutchLightTheme] and [goDutchDarkTheme]
/// and if that background ever changes.
///
/// Note: on a device targeting Android API 35+ (this app's default,
/// since Flutter's own build config doesn't override targetSdk),
/// `systemNavigationBarColor`/`systemNavigationBarContrastEnforced`
/// below are effectively no-ops -- `Window.setNavigationBarColor` is
/// documented as doing nothing once an app targets API 35, since
/// edge-to-edge (an always-transparent system nav bar) stops being
/// optional at that point. They're kept here anyway for whatever
/// pre-35 devices this app still runs on; the fix that actually matters
/// on a current device is main.dart's Container backdrop, which paints
/// Flutter-side content behind the now-unconditionally-transparent bar
/// instead of trying to recolor the bar itself.
///
/// The status bar fields here mostly just document intent -- every
/// screen in this app has an `AppBar`, and `AppBar` sets its own nested
/// `AnnotatedRegion` for the status bar that wins over this ancestor
/// one (Flutter resolves each `SystemUiOverlayStyle` field from the
/// nearest region that sets it, not the nearest region overall). They
/// still matter as the fallback for the brief window before the first
/// screen's `AppBar` mounts, and for any future screen that doesn't use
/// one.
SystemUiOverlayStyle goDutchSystemUiOverlayStyle(ThemeData theme) {
  final navBarIsLight =
      ThemeData.estimateBrightnessForColor(theme.scaffoldBackgroundColor) ==
          Brightness.light;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: navBarIsLight ? Brightness.dark : Brightness.light,
    statusBarBrightness: navBarIsLight ? Brightness.light : Brightness.dark,
    systemNavigationBarColor: theme.scaffoldBackgroundColor,
    systemNavigationBarIconBrightness:
        navBarIsLight ? Brightness.dark : Brightness.light,
    systemNavigationBarDividerColor: Colors.transparent,
    // Without this, Android 10+ paints a translucent scrim over
    // whatever color we ask for "for legibility" -- which is exactly
    // the deep-black look reported, since our chosen color gets
    // darkened underneath it.
    systemNavigationBarContrastEnforced: false,
  );
}

/// Row titles' and menu labels' letter spacing, a little tighter than the
/// font's own, so long titles fit.
const bodyLargeLetterSpacing = -0.4;

/// Row captions' (dates, who paid, counts).
const captionLetterSpacing = -0.2;

/// [theme] with no letter spacing added to the font's own.
TextTheme _systemLetterSpacing(TextTheme theme) {
  TextStyle? none(TextStyle? style, [double spacing = 0]) => style?.copyWith(letterSpacing: spacing);
  return TextTheme(
    displayLarge: none(theme.displayLarge),
    displayMedium: none(theme.displayMedium),
    displaySmall: none(theme.displaySmall),
    headlineLarge: none(theme.headlineLarge),
    headlineMedium: none(theme.headlineMedium),
    headlineSmall: none(theme.headlineSmall),
    titleLarge: none(theme.titleLarge),
    titleMedium: none(theme.titleMedium),
    titleSmall: none(theme.titleSmall),
    bodyLarge: none(theme.bodyLarge, bodyLargeLetterSpacing),
    bodyMedium: none(theme.bodyMedium),
    // iOS's footnote size, a step up from Material's 12, for every small
    // text: notes under cards, Stats, small amounts (Kenneth, 2026-10-10).
    bodySmall: none(theme.bodySmall)?.copyWith(fontSize: 13),
    labelLarge: none(theme.labelLarge),
    labelMedium: none(theme.labelMedium),
    labelSmall: none(theme.labelSmall),
  );
}
