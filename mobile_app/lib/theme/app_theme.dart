import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// The LOCUS palette. The same values as web_app/frontend/src/tokens.css, so
/// the phone and the website are one design system rather than two that
/// happen to both be teal. Every text/background pair below was measured.
///
/// Teal [primary] carries actions. Amber [accent] is a FILL only -- it
/// measures 2.1:1 on [surface], so words in that hue use [accentText].
/// The dashboard palette, from web_app/frontend/src/index.css.
///
/// index.css is what styles every signed-in page on the web, and its :root is
/// the source for all of this. tokens.css (cream ground, amber accent) is the
/// LANDING page's system -- var(--lc-*) is read only by Landing.css, Auth.css
/// and Background.css -- so it is the wrong palette to match here.
///
/// The ink and the semantic text colours below are not the obvious ones: the
/// comments in index.css record why, and they are measured, so they are kept
/// verbatim rather than rounded to something tidier.
/// A full set of the values that change between light and dark.
///
/// Only the NEUTRALS and the tint/ink pairs are in here. The brand and
/// semantic FILLS -- teal, indigo, the four status colours -- are the same in
/// both themes, for the reason the web gives: a colour that means
/// "medication" has to mean it in either theme or the legend is a lie in one
/// of them.
class AppPalette {
  final Brightness brightness;
  final Color background, surface, surface2, border, borderLight, well, shadow;
  final Color textPrimary, textSecondary, textMuted, textInverse;
  final Color primaryText, successText, warningText, dangerText, infoText;
  final Color primaryLight, accentLight, successLight, warningLight,
      dangerLight, infoLight;
  const AppPalette({
    required this.brightness,
    required this.background, required this.surface, required this.surface2,
    required this.border, required this.borderLight, required this.well,
    required this.shadow,
    required this.textPrimary, required this.textSecondary,
    required this.textMuted, required this.textInverse,
    required this.primaryText, required this.successText,
    required this.warningText, required this.dangerText, required this.infoText,
    required this.primaryLight, required this.accentLight,
    required this.successLight, required this.warningLight,
    required this.dangerLight, required this.infoLight,
  });

  /// Matches web src/index.css :root. Every pair measured on the surface it
  /// sits on; the tightest is 7.4:1.
  static const light = AppPalette(
    brightness: Brightness.light,
    // A FLAT stand-in for what the web paints as a gradient (#A4E1D7 to
    // #B7D3C1). Flutter cannot put a gradient in a Color, so this is its
    // midpoint; AppColors.pageGradient is the real thing.
    background: Color(0xFFACDDCF),
    surface: Color(0xFFC7E5F2),
    surface2: Color(0xFFB5DAEA),
    border: Color(0xFF9FCDE2),
    borderLight: Color(0xFFB5DAEA),
    // The recessed fill: read-only fields, code blocks, table header rows.
    // It carries TEXT in almost every use, so it is measured like any other
    // surface rather than treated as a trough.
    well: Color(0xFFAFD6E8),
    shadow: Color(0x1A0D504C),
    textPrimary: Color(0xFF0C2523),      // 12.2:1 on the card
    textSecondary: Color(0xFF1B3733),    //  9.7:1
    textMuted: Color(0xFF213B37),        //  9.1:1
    textInverse: Color(0xFFFFFFFF),
    // Darker than they look like they need to be, and deliberately: the
    // web's containers went through five colours and these are the values
    // that survived all of them.
    primaryText: Color(0xFF073E39),
    successText: Color(0xFF083D2A),
    warningText: Color(0xFF4E3304),
    dangerText: Color(0xFF6E1B1B),
    infoText: Color(0xFF14307A),
    primaryLight: Color(0xFFBCE4F0),
    accentLight: Color(0xFFEEF2FF),
    successLight: Color(0xFFD1FAE5),
    warningLight: Color(0xFFFEF3C7),
    dangerLight: Color(0xFFFEE2E2),
    infoLight: Color(0xFFDBEAFE),
  );

  /// Matches web html[data-theme="dark"]. Tints become wells and the ink
  /// that pairs with them goes bright: a light chip on a dark card is a hole
  /// in it.
  static const dark = AppPalette(
    brightness: Brightness.dark,
    background: Color(0xFF0B1E1D),
    surface: Color(0xFF12302D),
    surface2: Color(0xFF0E2724),
    border: Color(0xFF1F443F),
    borderLight: Color(0xFF193A36),
    well: Color(0xFF0A2522),
    shadow: Color(0x57000000),
    textPrimary: Color(0xFFE8F3F0),      // 12.5:1 on the card
    textSecondary: Color(0xFFA9C6C2),    //  7.8:1
    textMuted: Color(0xFF8DAEAA),        //  5.9:1
    textInverse: Color(0xFF06201E),
    primaryText: Color(0xFF5EEAD4),      //  9.6:1
    successText: Color(0xFF6EE7B7),      //  9.3:1
    warningText: Color(0xFFFCD34D),      //  9.8:1
    dangerText: Color(0xFFFCA5A5),       //  7.4:1
    infoText: Color(0xFF93C5FD),         //  7.8:1
    primaryLight: Color(0xFF11443F),
    accentLight: Color(0xFF1B2242),
    successLight: Color(0xFF0C3A2B),
    warningLight: Color(0xFF3A2C09),
    dangerLight: Color(0xFF3A1715),
    infoLight: Color(0xFF11294A),
  );
}

/// The palette, as flat names.
///
/// The neutrals are GETTERS rather than constants, because they have to
/// change when the theme does and 1,006 call sites across 33 files read them
/// directly. Converting all of those to Theme.of(context) would be the
/// textbook answer and a far larger change; this keeps every call site as it
/// is and swaps what sits behind the name.
///
/// The brand and semantic fills stay `const`: they do not change, and
/// keeping them constant keeps `const` working at the ~50 call sites that
/// use them in a const expression.
class AppColors {
  static AppPalette _p = AppPalette.light;

  /// Called from MaterialApp's builder once the brightness is resolved, so
  /// descendants read the right values when they build.
  static void apply(Brightness b) {
    _p = b == Brightness.dark ? AppPalette.dark : AppPalette.light;
  }

  static AppPalette get palette => _p;

  // ── Fixed in both themes ────────────────────────────────────────────────
  // Primary: teal. --primary is the FILL; --primary-dark is the pressed and
  // the on-tint ink.
  static const primary = Color(0xFF0D9488);
  static const primaryDark = Color(0xFF0F766E);
  static const onPrimary = Color(0xFFFFFFFF);
  static const accent = Color(0xFF6366F1);

  // Semantic FILLS -- marks, icons, bars. None of these is legible as a
  // label; use the *Text pairs below for words.
  static const success = Color(0xFF10B981);
  static const warning = Color(0xFFF59E0B);
  static const danger = Color(0xFFEF4444);
  static const info = Color(0xFF3B82F6);

  /// The page, as the web paints it. For any screen that wants the real
  /// ground rather than the flat stand-in.
  static const pageGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFFA4E1D7), Color(0xFFA9E0D4), Color(0xFFB0DBCB), Color(0xFFB7D3C1)],
    stops: [0.0, 0.34, 0.70, 1.0],
  );

  // ── Follows the theme ───────────────────────────────────────────────────
  static Color get background => _p.background;
  static Color get surface => _p.surface;
  static Color get surface2 => _p.surface2;
  static Color get border => _p.border;
  static Color get borderLight => _p.borderLight;
  static Color get well => _p.well;
  static Color get shadow => _p.shadow;

  static Color get textPrimary => _p.textPrimary;
  static Color get textSecondary => _p.textSecondary;
  static Color get textMuted => _p.textMuted;
  static Color get textInverse => _p.textInverse;

  static Color get primaryText => _p.primaryText;
  static Color get successText => _p.successText;
  static Color get warningText => _p.warningText;
  static Color get dangerText => _p.dangerText;
  static Color get infoText => _p.infoText;

  static Color get primaryLight => _p.primaryLight;
  static Color get accentLight => _p.accentLight;
  static Color get successLight => _p.successLight;
  static Color get warningLight => _p.warningLight;
  static Color get dangerLight => _p.dangerLight;
  static Color get infoLight => _p.infoLight;

  // Amber-as-words, kept because screens still reference it.
  static Color get accentText => _p.warningText;
}

class AppTheme {
  /// Display sizes in Outfit, body in Outfit -- the pairing
  /// tokens.css names. Both have plain zeros, so times read cleanly.
  static TextTheme _text(TextTheme body) {
    TextStyle? d(TextStyle? s) =>
        GoogleFonts.outfit(textStyle: s, fontWeight: FontWeight.w700);
    return body.copyWith(
      displayLarge: d(body.displayLarge),
      displayMedium: d(body.displayMedium),
      displaySmall: d(body.displaySmall),
      headlineLarge: d(body.headlineLarge),
      headlineMedium: d(body.headlineMedium),
      headlineSmall: d(body.headlineSmall),
      titleLarge: d(body.titleLarge),
    );
  }

  /// Build for an explicit brightness.
  ///
  /// AppColors.apply() runs first so the getters below return that theme's
  /// values while this ThemeData is assembled. MaterialApp evaluates `theme`
  /// and `darkTheme` independently, so each gets its own palette and neither
  /// depends on which one happens to be active.
  static ThemeData themeFor(Brightness b) {
    AppColors.apply(b);
    final t = _build(b);
    AppColors.apply(Brightness.light);   // leave the default in place
    return t;
  }

  static ThemeData get lightTheme => themeFor(Brightness.light);
  static ThemeData get darkTheme => themeFor(Brightness.dark);

  static ThemeData _build(Brightness b) {
    return ThemeData(
      useMaterial3: true,
      brightness: b,
      colorScheme: ColorScheme(
        brightness: b,
        primary: AppColors.primary,
        onPrimary: AppColors.onPrimary,
        secondary: AppColors.accent,
        onSecondary: AppColors.onPrimary,
        surface: AppColors.surface,
        onSurface: AppColors.textPrimary,
        error: AppColors.danger,
        onError: AppColors.onPrimary,
      ),
      scaffoldBackgroundColor: AppColors.background,
      textTheme: _text(GoogleFonts.outfitTextTheme()).apply(
        bodyColor: AppColors.textPrimary,
        displayColor: AppColors.textPrimary,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 1,
        titleTextStyle: GoogleFonts.outfit(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
          letterSpacing: -0.02,
        ),
      ),
      cardTheme: CardThemeData(
        color: AppColors.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: AppColors.border, width: 1),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: AppColors.onPrimary,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          textStyle: GoogleFonts.outfit(fontWeight: FontWeight.w700, fontSize: 16),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.textPrimary,
          side: BorderSide(color: AppColors.border),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          textStyle: GoogleFonts.outfit(fontWeight: FontWeight.w700, fontSize: 16),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surface,
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: AppColors.primary, width: 2),
        ),
        hintStyle: GoogleFonts.outfit(color: AppColors.textMuted),
        labelStyle: GoogleFonts.outfit(color: AppColors.textSecondary, fontWeight: FontWeight.w600),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: AppColors.surface,
        selectedItemColor: AppColors.primary,
        unselectedItemColor: AppColors.textMuted,
        type: BottomNavigationBarType.fixed,
        elevation: 0,
      ),
      dividerTheme: DividerThemeData(color: AppColors.borderLight, thickness: 1),
      chipTheme: ChipThemeData(
        showCheckmark: false,
        backgroundColor: AppColors.borderLight,
        labelStyle: GoogleFonts.outfit(fontSize: 13, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        side: BorderSide.none,
      ),
    );
  }

  static ThemeData get locusLight => _locus(LocusPalette.light);

  static ThemeData _locus(LocusPalette p) {
    final body = GoogleFonts.outfitTextTheme();
    TextStyle? display(TextStyle? s) =>
        GoogleFonts.outfit(textStyle: s, fontWeight: FontWeight.w700);
    final text = body
        .copyWith(
          displayLarge: display(body.displayLarge),
          displayMedium: display(body.displayMedium),
          displaySmall: display(body.displaySmall),
          headlineLarge: display(body.headlineLarge),
          headlineMedium: display(body.headlineMedium),
          headlineSmall: display(body.headlineSmall),
          titleLarge: display(body.titleLarge),
        )
        .apply(bodyColor: p.text, displayColor: p.text);
    final shape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(LocusTokens.radiusMd));
    const tap = Size(LocusTokens.tap, LocusTokens.tap);

    return ThemeData(
      useMaterial3: true,
      brightness: p.brightness,
      colorScheme: ColorScheme(
        brightness: p.brightness,
        primary: p.primary,
        onPrimary: p.onPrimary,
        secondary: p.accentText,
        onSecondary: p.surface,
        error: p.status.danger,
        onError: p.surface,
        surface: p.surface,
        onSurface: p.text,
        onSurfaceVariant: p.text2,
        surfaceContainerHighest: p.surface2,
        outline: p.border,
      ),
      scaffoldBackgroundColor: p.bg,
      textTheme: text,
      appBarTheme: AppBarTheme(
        backgroundColor: p.bg,
        foregroundColor: p.text,
        elevation: 0,
        scrolledUnderElevation: 1,
        titleTextStyle: text.titleLarge,
      ),
      cardTheme: CardThemeData(
        color: p.surface,
        elevation: 1,
        shadowColor: p.shadow,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(LocusTokens.radiusLg)),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: p.primary,
          foregroundColor: p.onPrimary,
          elevation: 0,
          minimumSize: tap,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          shape: shape,
          textStyle: text.labelLarge?.copyWith(fontWeight: FontWeight.w700),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.text,
          side: BorderSide(color: p.border),
          minimumSize: tap,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          shape: shape,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: p.primary, minimumSize: tap),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(LocusTokens.radiusMd),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(LocusTokens.radiusMd),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(LocusTokens.radiusMd),
          borderSide: BorderSide(color: p.primary, width: 2),
        ),
        hintStyle: TextStyle(color: p.textMuted),
        labelStyle: TextStyle(color: p.text2),
      ),
      dividerTheme: DividerThemeData(color: p.border, thickness: 1),
      chipTheme: ChipThemeData(
        showCheckmark: false,
        backgroundColor: p.surface2,
        labelStyle: text.labelMedium,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(LocusTokens.radiusPill)),
        side: BorderSide.none,
      ),
    );
  }
}

/// Spacing, radii, touch target and motion; same numbers as src/tokens.css.
class LocusTokens {
  static const space1 = 4.0, space2 = 8.0, space3 = 12.0, space4 = 16.0;
  static const space5 = 24.0, space6 = 32.0, space7 = 48.0, space8 = 72.0;
  static const radiusSm = 10.0, radiusMd = 16.0, radiusLg = 24.0, radiusPill = 999.0;
  static const tap = 48.0;
  static const durFast = Duration(milliseconds: 140);
  static const durBase = Duration(milliseconds: 220);
  static const durSlow = Duration(milliseconds: 420);
  static const easeOut = Cubic(0.22, 1, 0.36, 1);

  /// [d], or zero when the system asks for reduced animations.
  static Duration motion(BuildContext context, Duration d) =>
      MediaQuery.of(context).disableAnimations ? Duration.zero : d;
}

/// Status colours: always shown with an icon and a word, never alone.
class LocusStatus {
  final Color taken, takenBg, verify, verifyBg, missed, missedBg;
  final Color cameraOff, cameraOffBg, danger, dangerBg;
  const LocusStatus({
    required this.taken, required this.takenBg,
    required this.verify, required this.verifyBg,
    required this.missed, required this.missedBg,
    required this.cameraOff, required this.cameraOffBg,
    required this.danger, required this.dangerBg,
  });

  // Light theme only, so there is one set.
  static LocusStatus of(BuildContext context) => LocusPalette.light.status;
}

/// The palette (light theme only); values match src/tokens.css, each text pair
/// checked at >= 4.5:1. Teal [primary] is for actions; amber [accent] is a
/// fill only, and text in that hue uses [accentText].
class LocusPalette {
  final Brightness brightness;
  final Color bg, surface, surface2, border, text, text2, textMuted;
  final Color primary, onPrimary, accent, onAccent, accentText, shadow;
  final LocusStatus status;
  const LocusPalette({
    required this.brightness,
    required this.bg, required this.surface, required this.surface2,
    required this.border, required this.text, required this.text2,
    required this.textMuted, required this.primary, required this.onPrimary,
    required this.accent, required this.onAccent,
    required this.accentText, required this.shadow, required this.status,
  });


  static LocusPalette get light => LocusPalette(
    brightness: Brightness.light,
    bg: AppColors.background, surface: AppColors.surface,
    surface2: AppColors.surface2,
    border: AppColors.border, text: AppColors.textPrimary,
    text2: AppColors.textSecondary, textMuted: AppColors.textMuted,
    primary: AppColors.primary, onPrimary: AppColors.onPrimary,
    accent: AppColors.accent,
    onAccent: AppColors.textPrimary, accentText: AppColors.accentText,
    shadow: AppColors.shadow,
    status: LocusStatus(
      taken: AppColors.success, takenBg: AppColors.successLight,
      verify: AppColors.info, verifyBg: AppColors.infoLight,
      missed: Color(0xFF8A3874), missedBg: Color(0xFFF4E4EF),
      cameraOff: Color(0xFF535C68), cameraOffBg: Color(0xFFE8EAEE),
      danger: AppColors.danger, dangerBg: AppColors.dangerLight,
    ),
  );

}
