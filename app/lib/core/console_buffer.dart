import 'package:flutter/foundation.dart';

enum ConsoleKind { stdout, stderr, input, system, systemError, success }

class ConsoleSegment {
  ConsoleSegment(this.kind, this.text);
  final ConsoleKind kind;
  String text;
}

class ConsoleLine {
  final List<ConsoleSegment> segments = [];

  String get text => segments.map((s) => s.text).join();
}

/// Program output split into lines of styled segments. Updates are coalesced to one notification per frame.
class ConsoleBuffer extends ChangeNotifier {
  static const int maxLines = 20000;

  final List<ConsoleLine> lines = [ConsoleLine()];
  int revision = 0;
  bool _scheduled = false;

  bool get isEmpty => lines.length == 1 && lines.first.segments.isEmpty;

  void clear() {
    lines
      ..clear()
      ..add(ConsoleLine());
    _changed();
  }

  void append(ConsoleKind kind, String text) {
    if (text.isEmpty) return;
    final parts = text.replaceAll('\r\n', '\n').split('\n');
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) lines.add(ConsoleLine());
      final part = parts[i];
      if (part.isEmpty) continue;
      final line = lines.last;
      if (line.segments.isNotEmpty && line.segments.last.kind == kind) {
        line.segments.last.text += part;
      } else {
        line.segments.add(ConsoleSegment(kind, part));
      }
    }
    if (lines.length > maxLines) lines.removeRange(0, lines.length - maxLines);
    _changed();
  }

  /// Writes [text] on its own line.
  void appendLine(ConsoleKind kind, String text) {
    if (lines.last.segments.isNotEmpty) lines.add(ConsoleLine());
    append(kind, '$text\n');
  }

  String get plainText => lines.map((l) => l.text).join('\n');

  void _changed() {
    revision++;
    if (_scheduled) return;
    _scheduled = true;
    Future<void>.delayed(const Duration(milliseconds: 16), () {
      _scheduled = false;
      notifyListeners();
    });
  }
}
