import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Every colour the app uses, as named roles, once for the dark theme and once for the light one (v0.13.0). The values were checked
/// for contrast against the surface each one sits on (WCAG: 4.5:1 for text, 3:1 for graphics such as donut layers, rings, switches and
/// the focus ring); `test/core/theme_contrast_test.dart` keeps that true. Nothing else in the app should name a colour literally: it
/// asks [AppTheme] for the role.
class AppPalette {
  final Brightness brightness;

  // surfaces, lowest to highest
  final Color bg, surface, surfaceHigh, surfaceHigher;

  // text
  final Color text, textMuted, textFaint, textDisabled;

  // brand
  final Color brand, brandText, onBrand;

  // status: one value each, readable both as text and as a fill
  final Color green, amber, red;

  // controls
  final Color focus, switchOff, scrim, patternInk;

  // goal colours (the server stores a key such as "pink")
  final Color goalBrand, goalGreen, goalAmber, goalPink, goalCyan, goalViolet;

  // Money Map donut layers
  final Color layerTax, layerFixed, layerFlex, layerFront, layerSave, layerPlan, layerUnb, layerLeft;

  const AppPalette({
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.surfaceHigh,
    required this.surfaceHigher,
    required this.text,
    required this.textMuted,
    required this.textFaint,
    required this.textDisabled,
    required this.brand,
    required this.brandText,
    required this.onBrand,
    required this.green,
    required this.amber,
    required this.red,
    required this.focus,
    required this.switchOff,
    required this.scrim,
    required this.patternInk,
    required this.goalBrand,
    required this.goalGreen,
    required this.goalAmber,
    required this.goalPink,
    required this.goalCyan,
    required this.goalViolet,
    required this.layerTax,
    required this.layerFixed,
    required this.layerFlex,
    required this.layerFront,
    required this.layerSave,
    required this.layerPlan,
    required this.layerUnb,
    required this.layerLeft,
  });

  static const dark = AppPalette(
    brightness: Brightness.dark,
    bg: Color(0xFF070C18),
    surface: Color(0xFF0D1526),
    surfaceHigh: Color(0xFF141E33),
    surfaceHigher: Color(0xFF1B2842),
    text: Color(0xFFE8EDF7),
    textMuted: Color(0xFFA3AEC4),
    textFaint: Color(0xFF8793AC),
    textDisabled: Color(0xFF6B7790),
    brand: Color(0xFF3563AE),
    brandText: Color(0xFF9DBEF0),
    onBrand: Color(0xFFFFFFFF),
    green: Color(0xFF34D399),
    amber: Color(0xFFFBBF24),
    red: Color(0xFFF87171),
    focus: Color(0xFF9DBEF0),
    switchOff: Color(0xFF6B7790),
    scrim: Color(0x99000000),
    patternInk: Color(0x52000000),
    goalBrand: Color(0xFF5B8FE0),
    goalGreen: Color(0xFF34D399),
    goalAmber: Color(0xFFFBBF24),
    goalPink: Color(0xFFF472B6),
    goalCyan: Color(0xFF22D3EE),
    goalViolet: Color(0xFFA78BFA),
    layerTax: Color(0xFFF87171),
    layerFixed: Color(0xFF60A5FA),
    layerFlex: Color(0xFFA78BFA),
    layerFront: Color(0xFFFBBF24),
    layerSave: Color(0xFF34D399),
    layerPlan: Color(0xFF94A3B8),
    layerUnb: Color(0xFFCBD5E1),
    layerLeft: Color(0xFF64748B),
  );

  static const light = AppPalette(
    brightness: Brightness.light,
    bg: Color(0xFFE8EBF0),
    surface: Color(0xFFF9FAFC),
    surfaceHigh: Color(0xFFEDF0F4),
    surfaceHigher: Color(0xFFDFE3E9),
    text: Color(0xFF111B30),
    textMuted: Color(0xFF475269),
    textFaint: Color(0xFF525D73),
    textDisabled: Color(0xFF7F8899),
    brand: Color(0xFF1E3A6E),
    brandText: Color(0xFF1E3F7A),
    onBrand: Color(0xFFFFFFFF),
    green: Color(0xFF065F46),
    amber: Color(0xFF8A3C0C),
    red: Color(0xFFB01B1B),
    focus: Color(0xFF1E3A6E),
    switchOff: Color(0xFF7A8496),
    scrim: Color(0x800A1020),
    patternInk: Color(0x73FFFFFF),
    goalBrand: Color(0xFF1F4690),
    goalGreen: Color(0xFF047857),
    goalAmber: Color(0xFFB45309),
    goalPink: Color(0xFFBE185D),
    goalCyan: Color(0xFF0E7490),
    goalViolet: Color(0xFF6D28D9),
    layerTax: Color(0xFFB91C1C),
    layerFixed: Color(0xFF1D4ED8),
    layerFlex: Color(0xFF6D28D9),
    layerFront: Color(0xFFB45309),
    layerSave: Color(0xFF047857),
    layerPlan: Color(0xFF334155),
    layerUnb: Color(0xFF6B7280),
    layerLeft: Color(0xFF6B7A91),
  );
}

/// The app's colours and themes. The role getters answer for the theme currently on screen ([brightness]), so a screen writes
/// `AppTheme.surfaceHigh` once and it is right in both themes. The app sets [brightness] when the theme changes and rebuilds every
/// screen (see `ThemeBridge`).
class AppTheme {
  AppTheme._();

  /// Which palette the getters below answer for. Set by `ThemeBridge`; dark until the app says otherwise (tests rely on that).
  static Brightness brightness = Brightness.dark;

  static bool get isDark => brightness == Brightness.dark;
  static AppPalette get p => isDark ? AppPalette.dark : AppPalette.light;

  // Brand and status
  static Color get brand => p.brand;
  /// Brand-coloured text and icons (links, selected labels): lighter than [brand] on dark, darker on light, so it stays readable.
  static Color get brandLight => p.brandText;
  static Color get onBrand => p.onBrand;
  static Color get green => p.green;
  static Color get amber => p.amber;
  static Color get red => p.red;

  // Surface layers
  static Color get bg => p.bg;
  static Color get surface => p.surface;
  static Color get surfaceHigh => p.surfaceHigh;
  static Color get surfaceHigher => p.surfaceHigher;

  // Text
  static Color get text => p.text;
  static Color get textMuted => p.textMuted;
  static Color get textFaint => p.textFaint;
  static Color get textDisabled => p.textDisabled;

  /// The ink for decorative things drawn in the text colour at low opacity (borders, dividers, tracks, tints):
  /// `AppTheme.fg.withValues(alpha: 0.07)`.
  static Color get fg => isDark ? Colors.white : p.text;

  // Controls and charts
  /// The fill of the selected tab or segment: a raised surface that stands out from the track around it (white on the light theme, the
  /// highest surface on the dark one). Its label is [text], so it keeps its contrast in both themes.
  static Color get selectedFill => isDark ? p.surfaceHigher : Colors.white;
  /// A pale tint of [c] laid on the card surface, for a warning or status box. (A translucent colour over the page itself came out beige in
  /// the light theme.) Pair it with a hairline in [c] where the severity matters.
  static Color tinted(Color c, {double strength = 0.09}) => Color.alphaBlend(c.withValues(alpha: strength), p.surface);
  /// A hairline under a raised thing in the light theme (the dark theme separates by surface steps instead).
  static List<BoxShadow> get lift => isDark ? const [] : const [BoxShadow(color: Color(0x14101828), blurRadius: 3, offset: Offset(0, 1))];
  static Color get trackBorder => fg.withValues(alpha: isDark ? 0.1 : 0.14);
  static Color get focus => p.focus;
  static Color get switchOff => p.switchOff;
  static Color get scrim => p.scrim;
  /// The colour of a drop shadow: black either way, stronger on dark.
  static Color get shadow => Colors.black.withValues(alpha: isDark ? 0.45 : 0.18);
  static Color get patternInk => p.patternInk;

  /// A goal's colour from the key the server stores ("pink"), or null for an unknown key.
  static Color? goalColor(String? key) => switch (key) {
        'brand' => p.goalBrand,
        'green' => p.goalGreen,
        'amber' => p.goalAmber,
        'pink' => p.goalPink,
        'cyan' => p.goalCyan,
        'violet' => p.goalViolet,
        _ => null,
      };

  /// Colours for chart series and legend dots (investments, allocations): eight that stay apart from each other in both themes.
  static List<Color> get chartPalette => [
        p.goalBrand,
        p.goalGreen,
        p.goalAmber,
        p.goalCyan,
        p.goalPink,
        p.goalViolet,
        isDark ? const Color(0xFF2DD4BF) : const Color(0xFF0F766E),
        isDark ? const Color(0xFFFB923C) : const Color(0xFFC2410C),
      ];

  /// The Android status and navigation bars for a palette: transparent status bar, the navigation bar in the surface colour, icons that
  /// contrast with both, and no extra scrim the system would otherwise add.
  static SystemUiOverlayStyle overlayStyleFor(AppPalette p) {
    final dark = p.brightness == Brightness.dark;
    final icons = dark ? Brightness.light : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: icons,
      statusBarBrightness: dark ? Brightness.dark : Brightness.light, // iOS names it the other way round
      systemNavigationBarColor: p.surface,
      systemNavigationBarIconBrightness: icons,
      systemNavigationBarContrastEnforced: false,
      systemStatusBarContrastEnforced: false,
    );
  }

  /// The app's typeface (pubspec.yaml fonts): IBM Plex Sans, 400 / 500 / 600.
  static const fontFamily = 'IBMPlexSans';

  /// Tried for a character Plex lacks: the filled circle and triangles used in a few labels (assets/fonts/NotoSansSymbols2-Subset.ttf).
  static const fontFamilyFallback = ['NotoSansSymbols2Subset'];

  static ThemeData get darkTheme => _build(AppPalette.dark);
  static ThemeData get lightTheme => _build(AppPalette.light);

  static ThemeData _build(AppPalette p) {
    final dark = p.brightness == Brightness.dark;
    final ink = dark ? Colors.white : p.text; // for low-opacity decoration
    final base = dark ? ThemeData.dark(useMaterial3: true) : ThemeData.light(useMaterial3: true);
    // Shared by the tab and segment controls below; the same values as AppTheme.selectedFill and AppTheme.lift, but taken from the palette
    // being built, which need not be the one currently active.
    final selectedFill = dark ? p.surfaceHigher : Colors.white;
    final lift = dark ? const <BoxShadow>[] : const [BoxShadow(color: Color(0x14101828), blurRadius: 3, offset: Offset(0, 1))];
    return base.copyWith(
      scaffoldBackgroundColor: p.bg,
      // A Material with no colour of its own paints this; left at Material's default it is a lavender-white (#FEF7FF) in the light theme.
      canvasColor: p.surface,
      textTheme: base.textTheme.apply(fontFamily: fontFamily, fontFamilyFallback: fontFamilyFallback, bodyColor: p.text, displayColor: p.text),
      primaryTextTheme: base.primaryTextTheme.apply(fontFamily: fontFamily, fontFamilyFallback: fontFamilyFallback, bodyColor: p.text, displayColor: p.text),
      colorScheme: (dark ? const ColorScheme.dark() : const ColorScheme.light()).copyWith(
        primary: p.brand,
        onPrimary: p.onBrand,
        primaryContainer: p.brand.withValues(alpha: 0.18),
        onPrimaryContainer: p.brandText,
        secondary: p.green,
        onSecondary: p.onBrand,
        secondaryContainer: p.green.withValues(alpha: 0.15),
        // The label on a selected segment or chip. Left at Material's default it came out dark on dark green in the dark theme.
        onSecondaryContainer: p.text,
        onSurfaceVariant: p.textMuted,
        inverseSurface: p.text,
        onInverseSurface: p.bg,
        inversePrimary: p.brandText,
        errorContainer: p.red.withValues(alpha: 0.15),
        onErrorContainer: p.red,
        surface: p.surface,
        onSurface: p.text,
        // Every surface role comes from the palette: a role left at Material's default shows up as a stray pinkish menu or sheet in the light theme.
        surfaceTint: Colors.transparent,
        surfaceDim: p.bg,
        surfaceBright: p.surface,
        surfaceContainerLowest: p.bg,
        surfaceContainerLow: p.surface,
        surfaceContainer: p.surfaceHigh,
        surfaceContainerHigh: p.surfaceHigh,
        surfaceContainerHighest: p.surfaceHigher,
        error: p.red,
        onError: p.onBrand,
        outline: ink.withValues(alpha: 0.1),
        outlineVariant: ink.withValues(alpha: 0.06),
      ),

      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        systemOverlayStyle: overlayStyleFor(p),
        titleTextStyle: TextStyle(
          color: p.text,
          fontSize: 20,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
          fontFamily: fontFamily,
        ),
        iconTheme: IconThemeData(color: p.text),
        actionsIconTheme: IconThemeData(color: p.textMuted),
      ),

      cardTheme: CardThemeData(
        color: p.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: ink.withValues(alpha: dark ? 0.08 : 0.09)),
        ),
        clipBehavior: Clip.antiAlias,
      ),

      // M3 NavigationBar (bottom)
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 68,
        indicatorColor: p.brand.withValues(alpha: dark ? 0.3 : 0.12),
        indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          return IconThemeData(
            color: states.contains(WidgetState.selected) ? p.brandText : p.textFaint,
            size: 22,
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            color: selected ? p.brandText : p.textFaint,
            fontSize: 11,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          );
        }),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      ),

      // Every tab / segment control looks the same: a quiet track, 12px corners, the selected one raised on it (see selectedFill).
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
          side: WidgetStatePropertyAll(BorderSide(color: ink.withValues(alpha: 0.1))),
          backgroundColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? selectedFill : p.surfaceHigh),
          foregroundColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? p.text : p.textMuted),
          textStyle: WidgetStateProperty.resolveWith((states) =>
              TextStyle(fontSize: 14, fontWeight: states.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500, fontFamily: fontFamily)),
        ),
      ),

      // NavigationRail (wide layout)
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: p.surface,
        elevation: 0,
        selectedIconTheme: IconThemeData(color: p.brandText, size: 22),
        unselectedIconTheme: IconThemeData(color: p.textFaint, size: 22),
        selectedLabelTextStyle: TextStyle(
          color: p.brandText, fontSize: 11, fontWeight: FontWeight.w500, fontFamily: fontFamily,
        ),
        unselectedLabelTextStyle: TextStyle(color: p.textFaint, fontSize: 11, fontFamily: fontFamily),
        indicatorColor: p.brand.withValues(alpha: 0.13),
        indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        groupAlignment: -0.9,
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: dark ? p.surfaceHigh : Colors.white.withValues(alpha: 0.7),
        hintStyle: TextStyle(color: p.textDisabled),
        labelStyle: TextStyle(color: p.textFaint),
        floatingLabelStyle: TextStyle(color: p.brandText, fontSize: 14),
        prefixIconColor: p.textFaint,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: ink.withValues(alpha: dark ? 0.08 : 0.12)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.brand, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.red),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.red, width: 1.5),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: ink.withValues(alpha: 0.04)),
        ),
      ),

      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: p.brand,
          foregroundColor: p.onBrand,
          minimumSize: const Size(double.infinity, 52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, fontFamily: fontFamily),
          elevation: 0,
          shadowColor: Colors.transparent,
        ),
      ),

      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: p.brand,
          foregroundColor: p.onBrand,
          minimumSize: const Size.fromHeight(52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, fontFamily: fontFamily),
        ),
      ),

      // Navy is a fill colour: on dark it is too deep for words, so words take the lighter brand text.
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.brandText,
          side: BorderSide(color: ink.withValues(alpha: dark ? 0.16 : 0.2)),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, fontFamily: fontFamily),
        ),
      ),

      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.brandText,
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, fontFamily: fontFamily),
        ),
      ),

      dialogTheme: DialogThemeData(
        backgroundColor: p.surfaceHigh,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: ink.withValues(alpha: dark ? 0.1 : 0.08))),
        titleTextStyle: TextStyle(
          color: p.text, fontSize: 20, fontWeight: FontWeight.w600, letterSpacing: -0.2, fontFamily: fontFamily,
        ),
        contentTextStyle: TextStyle(color: p.textMuted, fontSize: 14, height: 1.5, fontFamily: fontFamily),
      ),

      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        dragHandleColor: ink.withValues(alpha: 0.2),
        dragHandleSize: const Size(36, 4),
        showDragHandle: true,
        modalElevation: 0,
        modalBackgroundColor: p.surface,
      ),

      dividerTheme: DividerThemeData(
        color: ink.withValues(alpha: dark ? 0.07 : 0.1),
        thickness: 1,
        space: 1,
      ),

      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.surfaceHigher,
        contentTextStyle: TextStyle(color: p.text, fontSize: 14, fontWeight: FontWeight.w400, fontFamily: fontFamily),
        // Without these the action (Undo) takes the colour scheme's inverse primary, which is nearly invisible on a pale light-theme snackbar.
        actionTextColor: p.brandText,
        disabledActionTextColor: p.textDisabled,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        behavior: SnackBarBehavior.floating,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      ),

      tabBarTheme: TabBarThemeData(
        indicator: BoxDecoration(
          color: selectedFill,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: ink.withValues(alpha: dark ? 0.1 : 0.06)),
          boxShadow: lift,
        ),
        indicatorSize: TabBarIndicatorSize.tab,
        labelColor: p.text,
        unselectedLabelColor: p.textMuted,
        dividerColor: Colors.transparent,
        overlayColor: WidgetStateProperty.all(Colors.transparent),
        labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, fontFamily: fontFamily),
        unselectedLabelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500, fontFamily: fontFamily),
      ),


      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        iconColor: p.textMuted,
        textColor: p.text,
        subtitleTextStyle: TextStyle(color: p.textMuted, fontSize: 12, height: 1.4, fontFamily: fontFamily),
        titleTextStyle: TextStyle(color: p.text, fontSize: 14, fontWeight: FontWeight.w500, fontFamily: fontFamily),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),

      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: p.brand,
        linearTrackColor: ink.withValues(alpha: 0.12),
      ),

      chipTheme: ChipThemeData(
        backgroundColor: Colors.transparent,
        // Every state named, so no Material default (a faint pink tint in the light theme) shows through.
        color: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? (dark ? p.brand.withValues(alpha: 0.35) : p.brand.withValues(alpha: 0.1)) : Colors.transparent),
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        pressElevation: 0,
        selectedColor: dark ? p.brand.withValues(alpha: 0.35) : p.brand.withValues(alpha: 0.1),
        checkmarkColor: p.brandText,
        side: BorderSide(color: ink.withValues(alpha: dark ? 0.14 : 0.16)),
        shape: const StadiumBorder(),
        labelStyle: TextStyle(fontSize: 13, color: p.textMuted, fontWeight: FontWeight.w500, fontFamily: fontFamily),
        secondaryLabelStyle: TextStyle(fontSize: 13, color: p.text, fontWeight: FontWeight.w600, fontFamily: fontFamily),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      ),

      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.onBrand : Colors.white),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.brand : p.switchOff),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),

      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: ZoomPageTransitionsBuilder(),
          TargetPlatform.linux: ZoomPageTransitionsBuilder(),
          TargetPlatform.windows: ZoomPageTransitionsBuilder(),
          TargetPlatform.macOS: ZoomPageTransitionsBuilder(),
          TargetPlatform.iOS: ZoomPageTransitionsBuilder(),
        },
      ),
    );
  }
}
