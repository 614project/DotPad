import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show SingleActivator;

/// A key binding: one key combination, or a chord of two (Visual Studio's "Ctrl+K, Ctrl+C").
class KeyBinding {
  const KeyBinding(this.first, [this.second]);

  final SingleActivator first;

  /// The chord's second key. Visual Studio takes it with or without Ctrl ("Ctrl+K, C" works too).
  final SingleActivator? second;

  String get label => second == null ? keyLabel(first) : '${keyLabel(first)}, ${keyLabel(second!)}';
}

/// One command of the keymap.
class KeyCommand {
  const KeyCommand(this.binding, this.name, this.run, {this.enabled});

  final KeyBinding binding;

  /// Shown in the shortcut list.
  final String name;
  final VoidCallback run;

  /// When this returns false the key goes on to the editor as if unbound.
  final bool Function()? enabled;
}

String keyLabel(SingleActivator a) {
  final parts = <String>[
    if (a.control) 'Ctrl',
    if (a.meta) 'Cmd',
    if (a.alt) 'Alt',
    if (a.shift) 'Shift',
    _keyName(a.trigger),
  ];
  return parts.join('+');
}

String _keyName(LogicalKeyboardKey key) {
  const names = {
    0x0000002e: '.', // period
    0x0000003b: ';',
    0x0000002c: ',',
    0x0000002f: '/',
    0x0000005d: ']',
    0x0000003d: '=',
    0x0000002d: '-',
  };
  final named = names[key.keyId];
  if (named != null) return named;
  if (key == LogicalKeyboardKey.arrowUp) return '↑';
  if (key == LogicalKeyboardKey.arrowDown) return '↓';
  if (key == LogicalKeyboardKey.arrowLeft) return '←';
  if (key == LogicalKeyboardKey.arrowRight) return '→';
  if (key == LogicalKeyboardKey.enter) return 'Enter';
  if (key == LogicalKeyboardKey.space) return 'Space';
  final label = key.keyLabel;
  return label.length == 1 ? label.toUpperCase() : label;
}

/// Dispatches key events to [commands], including two-key chords. While a chord's first key is pressed,
/// [hint] says so (as Visual Studio's status bar does).
class EditorKeymap {
  EditorKeymap(this.commands);

  List<KeyCommand> commands;

  final ValueNotifier<String?> hint = ValueNotifier<String?>(null);

  SingleActivator? _pending;
  Timer? _hintTimer;

  bool get isWaitingForChord => _pending != null;

  void dispose() {
    _hintTimer?.cancel();
    hint.dispose();
  }

  /// Handles a key event. Returns whether it was used.
  bool handle(KeyEvent event, HardwareKeyboard keyboard) {
    if (event is KeyUpEvent) return false;
    if (_isModifier(event.logicalKey)) return _pending != null;
    final pending = _pending;
    if (pending != null) {
      if (event is KeyRepeatEvent) return true;
      _pending = null;
      for (final c in commands) {
        final second = c.binding.second;
        if (second == null || !_same(c.binding.first, pending)) continue;
        if (_secondMatches(second, event, keyboard) && (c.enabled?.call() ?? true)) {
          _setHint(null);
          c.run();
          return true;
        }
      }
      _setHint('(${keyLabel(pending)}, ${_pressedLabel(event, keyboard)}) 키 조합은 명령이 아닙니다.', clearAfter: 3);
      return true;
    }
    for (final c in commands) {
      final b = c.binding;
      if (!_accepts(b.first, event, keyboard)) continue;
      if (b.second != null) {
        _pending = b.first;
        _setHint('(${keyLabel(b.first)})을(를) 눌렀습니다. 두 번째 키를 기다리는 중...');
        return true;
      }
      if (c.enabled?.call() ?? true) {
        c.run();
        return true;
      }
    }
    return false;
  }

  /// Cancels a half-entered chord (e.g. when the editor loses focus).
  void cancel() {
    if (_pending == null) return;
    _pending = null;
    _setHint(null);
  }

  void _setHint(String? text, {int? clearAfter}) {
    _hintTimer?.cancel();
    hint.value = text;
    if (text != null && clearAfter != null) {
      _hintTimer = Timer(Duration(seconds: clearAfter), () => hint.value = null);
    }
  }

  /// [SingleActivator.accepts], also matching punctuation by its physical key (Shift+Alt+= reports "+" on
  /// some platforms).
  static bool _accepts(SingleActivator a, KeyEvent event, HardwareKeyboard keyboard) {
    if (a.accepts(event, keyboard)) return true;
    if (!_samePhysical(a.trigger, event)) return false;
    return keyboard.isControlPressed == a.control &&
        keyboard.isMetaPressed == a.meta &&
        keyboard.isAltPressed == a.alt &&
        keyboard.isShiftPressed == a.shift;
  }

  static bool _same(SingleActivator a, SingleActivator b) =>
      a.trigger == b.trigger && a.control == b.control && a.meta == b.meta && a.alt == b.alt && a.shift == b.shift;

  static bool _secondMatches(SingleActivator second, KeyEvent event, HardwareKeyboard keyboard) {
    if (event.logicalKey != second.trigger && !_samePhysical(second.trigger, event)) return false;
    return keyboard.isShiftPressed == second.shift && keyboard.isAltPressed == second.alt;
  }

  /// Punctuation keys report a shifted logical key on some layouts; compare the physical key too.
  static bool _samePhysical(LogicalKeyboardKey key, KeyEvent event) {
    const map = {
      0x0000002f: PhysicalKeyboardKey.slash,
      0x0000002e: PhysicalKeyboardKey.period,
      0x0000003b: PhysicalKeyboardKey.semicolon,
      0x0000002c: PhysicalKeyboardKey.comma,
      0x0000003d: PhysicalKeyboardKey.equal,
      0x0000002d: PhysicalKeyboardKey.minus,
      0x0000005d: PhysicalKeyboardKey.bracketRight,
    };
    return map[key.keyId] == event.physicalKey;
  }

  static String _pressedLabel(KeyEvent event, HardwareKeyboard keyboard) {
    return keyLabel(
      SingleActivator(
        event.logicalKey,
        control: keyboard.isControlPressed,
        alt: keyboard.isAltPressed,
        shift: keyboard.isShiftPressed,
        meta: keyboard.isMetaPressed,
      ),
    );
  }

  static bool _isModifier(LogicalKeyboardKey key) => _modifiers.contains(key);

  static final _modifiers = {
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
  };
}
