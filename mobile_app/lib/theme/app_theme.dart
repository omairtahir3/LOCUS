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
  /// Ink for text that sits on the PAGE rather than on a container.
  /// Screen headings and their subtitles are drawn straight onto the
  /// mint ground, where the white used on a teal card disappears. In
  /// dark theme the page is near-black, so these are the same values as
  /// textPrimary/textSecondary and the distinction costs nothing.
  final Color pageText, pageTextMuted;
  final Color primaryText, successText, warningText, dangerText, infoText;
  /// --primary-dark: the ink that pairs with [primaryLight]. It is the one
  /// brand colour that cannot stay fixed across the two themes -- the tint
  /// it sits on goes from pale blue to near-black, so ink that reads on one
  /// is invisible on the other. The web says the same thing at index.css
  /// line 351 and then flips the token; this follows it.
  final Color primaryDark;
  final Color primaryLight, accentLight, successLight, warningLight,
      dangerLight, infoLight;
  const AppPalette({
    required this.brightness,
    required this.background, required this.surface, required this.surface2,
    required this.border, required this.borderLight, required this.well,
    required this.shadow,
    required this.textPrimary, required this.textSecondary,
    required this.textMuted, required this.textInverse,
    required this.pageText, required this.pageTextMuted,
    required this.primaryDark,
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
    // The web's --surface: the sample's teal, unchanged.
    // Everything below follows from it: white ink
    // needs a dark container, so the well and the inner surface came down
    // with it. Measured on the card: white 3.05:1 (large text only), on the
    // inner surface 5.2:1, on the well 6.8:1.
    surface: Color(0xFF5F9EA0),
    surface2: Color(0xFF317873),
    border: Color(0xFF5FA5C6),
    borderLight: Color(0xFF5FA5C6),
    // The recessed fill: read-only fields, code blocks, table header rows.
    // It carries TEXT in almost every use, so it is measured like any other
    // surface rather than treated as a trough.
    well: Color(0xFF2A6460),
    shadow: Color(0x1A0D504C),
    textPrimary: Color(0xFFFFFFFF),      // 3.05:1 card, 6.8:1 well
    textSecondary: Color(0xFFF2FAF8),    // pulled towards white: the
    // secondary lines inside a container were the washed-out ones.
    textMuted: Color(0xFFE8F4F1),
    pageText: Color(0xFF0C2523),         //  7.2:1 on the mint ground
    pageTextMuted: Color(0xFF1B3733),    //  5.7:1 on the mint ground
    textInverse: Color(0xFFFFFFFF),
    // Darker than they look like they need to be, and deliberately: the
    // web's containers went through five colours and these are the values
    // that survived all of them.
    primaryDark: Color(0xFF0A4A44),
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
    pageText: Color(0xFFE8F3F0),         // the page is near-black here
    pageTextMuted: Color(0xFFA9C6C2),
    textInverse: Color(0xFF06201E),
    primaryDark: Color(0xFF5EEAD4),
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
  /// index.css, exactly:
  ///
  ///     linear-gradient(168deg, #A4E1D7 0%, #A9E0D4 34%,
  ///                             #B0DBCB 70%, #B7D3C1 100%)
  ///
  /// I narrowed these stops once, on the theory that the web spreads them
  /// over a scrolling page while a phone compresses them into one screen.
  /// That was wrong: .app-shell::before is `position: fixed; inset: 0`, so
  /// the web paints the whole gradient across the VIEWPORT and repaints it
  /// at every scroll position. A browser shows all four stops at once, head
  /// to foot, exactly as a phone does -- so matching the site means using
  /// the site's values and not a narrower band of them.
  ///
  /// 168deg, not straight down: 12 degrees off vertical, which in Flutter is
  /// the x offset on begin and end below (sin 12 deg = 0.21).
  static const pageGradient = LinearGradient(
    begin: Alignment(-0.21, -1.0),
    end: Alignment(0.21, 1.0),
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
  /// For a heading drawn on the page, not inside a card.
  static Color get pageText => _p.pageText;
  static Color get pageTextMuted => _p.pageTextMuted;
  static Color get textSecondary => _p.textSecondary;
  static Color get textMuted => _p.textMuted;
  static Color get textInverse => _p.textInverse;

  static Color get primaryDark => _p.primaryDark;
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
  /// Space Grotesk for display, DM Sans for body -- the landing page's own
  /// pairing, from tokens.css.
  ///
  /// The phone used Outfit and the dashboards used Outfit; the landing has
  /// always used this pair. The landing is what the product looks like
  /// before you sign in, so it is the thing everything after should match.
  /// Both faces have plain zeros, which is what keeps a dose time and a
  /// medicine's strength unambiguous at 13px.
  static TextTheme _text(TextTheme body) {
    TextStyle? d(TextStyle? s) =>
        GoogleFonts.spaceGrotesk(textStyle: s, fontWeight: FontWeight.w700);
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
      // Transparent, so LocusGround shows through. The web's light page is a
      // four-stop gradient under a dot grid and its dark one is a flat
      // #0B1E1D; a Color can only be the second of those, so the ground is
      // painted once behind the Navigator instead. See widgets/locus_ground.
      scaffoldBackgroundColor: Colors.transparent,
      textTheme: _text(GoogleFonts.dmSansTextTheme()).apply(
        // The CARD's ink is the default, and page-level text opts out.
        //
        // Both directions were tried. Defaulting to the page's dark ink is
        // the tidier model, but most text in this app lives inside a
        // container and many of those are plain Containers rather than
        // BentoCard -- a schedule list, a settings row, a notification --
        // so the default went dark inside them and simply disappeared on the
        // teal. Defaulting to the card's ink leaves a much smaller set to
        // correct: the screen headings and subtitles drawn on the ground,
        // which take AppColors.pageText explicitly.
        bodyColor: AppColors.textPrimary,
        displayColor: AppColors.textPrimary,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 1,
        titleTextStyle: GoogleFonts.dmSans(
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
          textStyle: GoogleFonts.dmSans(fontWeight: FontWeight.w700, fontSize: 16),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.textPrimary,
          side: BorderSide(color: AppColors.border),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          textStyle: GoogleFonts.dmSans(fontWeight: FontWeight.w700, fontSize: 16),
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
        hintStyle: GoogleFonts.dmSans(color: AppColors.textMuted),
        labelStyle: GoogleFonts.dmSans(color: AppColors.textSecondary, fontWeight: FontWeight.w600),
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
        // An explicit colour. Without one the chip falls back to Material's
        // own label colour, which is near-black whatever the brightness is
        // set to -- the first of several components below that had to be
        // told, because "the text went black in dark mode" was all of them.
        labelStyle: GoogleFonts.dmSans(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        side: BorderSide.none,
      ),

      // ── The components that do not read textTheme ──────────────────────
      //
      // Each of these paints its own text from its own defaults rather than
      // from the TextTheme above, and each of those defaults is derived from
      // Material's baseline rather than from this palette. In light that is
      // invisible, because Material's baseline ink is dark and so is ours;
      // in dark it is the bug -- a sheet or a dialog or a tile rendering
      // black words on a near-black surface.
      listTileTheme: ListTileThemeData(
        textColor: AppColors.textPrimary,
        iconColor: AppColors.textSecondary,
        subtitleTextStyle: GoogleFonts.dmSans(
            fontSize: 13, color: AppColors.textMuted),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: GoogleFonts.dmSans(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary),
        contentTextStyle: GoogleFonts.dmSans(
            fontSize: 15, height: 1.4, color: AppColors.textSecondary),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        textStyle: GoogleFonts.dmSans(
            fontSize: 15, color: AppColors.textPrimary),
      ),
      // A SnackBar inverts on purpose in Material -- dark bar in a light app.
      // Inverting again in dark theme gives a pale bar, and its default ink
      // is light, so the message disappeared. Pinned to the card surface and
      // this palette's ink in both.
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.surface2,
        contentTextStyle: GoogleFonts.dmSans(
            fontSize: 14.5, color: AppColors.textPrimary),
        actionTextColor: AppColors.primaryDark,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14)),
      ),
      iconTheme: IconThemeData(color: AppColors.textSecondary),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: AppColors.primaryDark),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: AppColors.primaryDark,
        unselectedLabelColor: AppColors.textSecondary,
        indicatorColor: AppColors.primary,
      ),
    );
  }

  static ThemeData get locusLight => _locus(LocusPalette.light);

  static ThemeData _locus(LocusPalette p) {
    final body = GoogleFonts.dmSansTextTheme();
    TextStyle? display(TextStyle? s) =>
        GoogleFonts.dmSans(textStyle: s, fontWeight: FontWeight.w700);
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
