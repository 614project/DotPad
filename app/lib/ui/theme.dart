import 'package:material_ui/material_ui.dart';

/// Fonts: ASCII text is drawn with Outfit (the bundled copy only contains U+0020–U+007E), every other
/// character falls back to SUIT. Console output uses Consolas.
abstract final class DotPadFonts {
  static const ui = 'Outfit';
  static const uiFallback = ['SUIT'];
  static const console = 'Consolas';
  static const consoleFallback = ['Consolas', 'SUIT'];
}

@immutable
class DotPadColors extends ThemeExtension<DotPadColors> {
  const DotPadColors({
    required this.background,
    required this.surface,
    required this.surfaceHigh,
    required this.editor,
    required this.border,
    required this.text,
    required this.textMuted,
    required this.textFaint,
    required this.accent,
    required this.success,
    required this.warning,
    required this.error,
    required this.consoleBackground,
    required this.consoleText,
    required this.consoleInput,
    required this.selection,
    required this.currentLine,
    required this.syntax,
  });

  final Color background;
  final Color surface;
  final Color surfaceHigh;
  final Color editor;
  final Color border;
  final Color text;
  final Color textMuted;
  final Color textFaint;
  final Color accent;
  final Color success;
  final Color warning;
  final Color error;
  final Color consoleBackground;
  final Color consoleText;
  final Color consoleInput;
  final Color selection;
  final Color currentLine;
  final Map<String, TextStyle> syntax;

  static DotPadColors of(BuildContext context) => Theme.of(context).extension<DotPadColors>()!;

  static const dark = DotPadColors(
    background: Color(0xFF111216),
    surface: Color(0xFF17181D),
    surfaceHigh: Color(0xFF202128),
    editor: Color(0xFF14151A),
    border: Color(0xFF26282F),
    text: Color(0xFFE6E7EB),
    textMuted: Color(0xFF9A9CA8),
    textFaint: Color(0xFF5E616D),
    accent: Color(0xFF8B7CF6),
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    error: Color(0xFFF87171),
    consoleBackground: Color(0xFF0E0F12),
    consoleText: Color(0xFFDADCE2),
    consoleInput: Color(0xFF7DD3FC),
    selection: Color(0x558B7CF6),
    currentLine: Color(0x0FFFFFFF),
    syntax: {
      'root': TextStyle(color: Color(0xFFDCDEE6)),
      'keyword': TextStyle(color: Color(0xFFC792EA)),
      'built_in': TextStyle(color: Color(0xFF82AAFF)),
      'type': TextStyle(color: Color(0xFF7FDBCA)),
      'literal': TextStyle(color: Color(0xFFFF9CAC)),
      'number': TextStyle(color: Color(0xFFF78C6C)),
      'string': TextStyle(color: Color(0xFFC3E88D)),
      'subst': TextStyle(color: Color(0xFFDCDEE6)),
      'char.escape': TextStyle(color: Color(0xFF89DDFF)),
      'comment': TextStyle(color: Color(0xFF636A7E), fontStyle: FontStyle.italic),
      'doctag': TextStyle(color: Color(0xFF7F86A0)),
      'meta': TextStyle(color: Color(0xFF89DDFF)),
      'title': TextStyle(color: Color(0xFF82AAFF)),
      'title.class': TextStyle(color: Color(0xFFFFCB6B)),
      'title.function': TextStyle(color: Color(0xFF82AAFF)),
      'params': TextStyle(color: Color(0xFFDCDEE6)),
      'symbol': TextStyle(color: Color(0xFFF78C6C)),
      'operator': TextStyle(color: Color(0xFF89DDFF)),
      'punctuation': TextStyle(color: Color(0xFF89DDFF)),
      'variable': TextStyle(color: Color(0xFFF07178)),
      'attr': TextStyle(color: Color(0xFFFFCB6B)),
      'section': TextStyle(color: Color(0xFFC792EA)),
    },
  );

  static const light = DotPadColors(
    background: Color(0xFFF4F4F7),
    surface: Color(0xFFFAFAFC),
    surfaceHigh: Color(0xFFEDEDF2),
    editor: Color(0xFFFFFFFF),
    border: Color(0xFFE1E2E8),
    text: Color(0xFF1C1D22),
    textMuted: Color(0xFF61646F),
    textFaint: Color(0xFFA2A5B0),
    accent: Color(0xFF6D5AE6),
    success: Color(0xFF059669),
    warning: Color(0xFFB45309),
    error: Color(0xFFDC2626),
    consoleBackground: Color(0xFFF7F7FA),
    consoleText: Color(0xFF22232A),
    consoleInput: Color(0xFF0369A1),
    selection: Color(0x446D5AE6),
    currentLine: Color(0x0A000000),
    syntax: {
      'root': TextStyle(color: Color(0xFF24262E)),
      'keyword': TextStyle(color: Color(0xFF8B2FC9)),
      'built_in': TextStyle(color: Color(0xFF2E5FD3)),
      'type': TextStyle(color: Color(0xFF0E7C7B)),
      'literal': TextStyle(color: Color(0xFFC2185B)),
      'number': TextStyle(color: Color(0xFFB45309)),
      'string': TextStyle(color: Color(0xFF2F7D32)),
      'subst': TextStyle(color: Color(0xFF24262E)),
      'char.escape': TextStyle(color: Color(0xFF0277BD)),
      'comment': TextStyle(color: Color(0xFF8A8F9C), fontStyle: FontStyle.italic),
      'doctag': TextStyle(color: Color(0xFF6B7080)),
      'meta': TextStyle(color: Color(0xFF0277BD)),
      'title': TextStyle(color: Color(0xFF2E5FD3)),
      'title.class': TextStyle(color: Color(0xFFA15C00)),
      'title.function': TextStyle(color: Color(0xFF2E5FD3)),
      'params': TextStyle(color: Color(0xFF24262E)),
      'symbol': TextStyle(color: Color(0xFFB45309)),
      'operator': TextStyle(color: Color(0xFF0277BD)),
      'punctuation': TextStyle(color: Color(0xFF5C6370)),
      'variable': TextStyle(color: Color(0xFFC2185B)),
      'attr': TextStyle(color: Color(0xFFA15C00)),
      'section': TextStyle(color: Color(0xFF8B2FC9)),
    },
  );

  @override
  DotPadColors copyWith() => this;

  @override
  DotPadColors lerp(DotPadColors? other, double t) => t < 0.5 ? this : (other ?? this);
}

ThemeData buildTheme(Brightness brightness) {
  final c = brightness == Brightness.dark ? DotPadColors.dark : DotPadColors.light;
  final scheme = ColorScheme.fromSeed(
    seedColor: c.accent,
    brightness: brightness,
    primary: c.accent,
    surface: c.surface,
    onSurface: c.text,
    error: c.error,
  );
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: DotPadFonts.ui,
    fontFamilyFallback: DotPadFonts.uiFallback,
    scaffoldBackgroundColor: c.background,
    canvasColor: c.surface,
    dividerColor: c.border,
    visualDensity: VisualDensity.compact,
    splashFactory: NoSplash.splashFactory,
    extensions: [c],
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: c.text, displayColor: c.text),
    dividerTheme: DividerThemeData(color: c.border, space: 1, thickness: 1),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      textStyle: TextStyle(
        fontFamily: DotPadFonts.ui,
        fontFamilyFallback: DotPadFonts.uiFallback,
        fontSize: 12,
        color: c.text,
      ),
      decoration: BoxDecoration(
        color: c.surfaceHigh,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.border),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.border),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surfaceHigh,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: c.border),
      ),
      textStyle: TextStyle(
        fontFamily: DotPadFonts.ui,
        fontFamilyFallback: DotPadFonts.uiFallback,
        fontSize: 13,
        color: c.text,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: c.surfaceHigh,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: c.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: c.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: c.accent, width: 1.4),
      ),
      hintStyle: TextStyle(color: c.textFaint),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll(c.textFaint.withValues(alpha: 0.45)),
      thickness: const WidgetStatePropertyAll(6),
      radius: const Radius.circular(3),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.surfaceHigh,
      contentTextStyle: TextStyle(
        fontFamily: DotPadFonts.ui,
        fontFamilyFallback: DotPadFonts.uiFallback,
        color: c.text,
      ),
      behavior: SnackBarBehavior.floating,
    ),
  );
}
