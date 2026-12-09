import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show SingleActivator;

import '../services/editor_keymap.dart';
import '../services/workspace.dart';

const _k = LogicalKeyboardKey.keyK;
const _e = LogicalKeyboardKey.keyE;
const _m = LogicalKeyboardKey.keyM;
const _r = LogicalKeyboardKey.keyR;

SingleActivator _ctrl(LogicalKeyboardKey key, {bool shift = false, bool alt = false}) =>
    SingleActivator(key, control: true, shift: shift, alt: alt);

KeyBinding _chord(LogicalKeyboardKey first, LogicalKeyboardKey second) => KeyBinding(_ctrl(first), _ctrl(second));

KeyBinding _key(LogicalKeyboardKey key, {bool control = false, bool shift = false, bool alt = false}) =>
    KeyBinding(SingleActivator(key, control: control, shift: shift, alt: alt));

/// Visual Studio's editor shortcuts, active while the editor has focus. Box selection and extra carets
/// (Shift+Alt+arrows, Shift+Alt+. ; ,) are handled by the editor's multi-caret controller.
List<KeyCommand> visualStudioCommands({
  required ProjectSession? Function() active,
  required void Function(ProjectSession s) goToLine,
  required void Function() goToAll,
  required void Function() toggleWordWrap,
  required void Function() showPanel,
  required double Function() lineHeight,
}) {
  KeyCommand cmd(KeyBinding b, String name, void Function(ProjectSession s) run) => KeyCommand(b, name, () {
    final s = active();
    if (s != null) run(s);
  }, enabled: () => active() != null);

  return [
    // Editing lines.
    cmd(_key(LogicalKeyboardKey.keyD, control: true), '줄 복제', (s) => s.commands.duplicate()),
    cmd(_key(LogicalKeyboardKey.keyL, control: true), '줄 잘라내기', (s) => s.commands.cutLine()),
    cmd(_key(LogicalKeyboardKey.keyL, control: true, shift: true), '줄 삭제', (s) => s.commands.deleteLine()),
    cmd(_key(LogicalKeyboardKey.enter, control: true, shift: true), '아래에 줄 삽입', (s) => s.commands.openLineBelow()),
    cmd(_key(LogicalKeyboardKey.enter, control: true, alt: true), '위에 줄 삽입', (s) => s.commands.openLineAbove()),

    // Comments.
    cmd(_chord(_k, LogicalKeyboardKey.keyC), '선택 영역 주석 처리', (s) => s.commands.comment()),
    cmd(_chord(_k, LogicalKeyboardKey.keyU), '선택 영역 주석 처리 제거', (s) => s.commands.uncomment()),
    cmd(_chord(_k, LogicalKeyboardKey.slash), '줄 주석 토글', (s) => s.commands.toggleComment()),
    cmd(_chord(_e, LogicalKeyboardKey.keyC), '선택 영역 주석 처리', (s) => s.commands.comment()),
    cmd(_chord(_e, LogicalKeyboardKey.keyU), '선택 영역 주석 처리 제거', (s) => s.commands.uncomment()),
    cmd(_key(LogicalKeyboardKey.slash, control: true), '줄 주석 토글', (s) => s.commands.toggleComment()),

    // Format.
    cmd(_chord(_k, LogicalKeyboardKey.keyD), '문서 서식', (s) => s.language.format()),
    cmd(_chord(_e, LogicalKeyboardKey.keyD), '문서 서식', (s) => s.language.format()),
    cmd(_chord(_k, LogicalKeyboardKey.keyF), '선택 영역 서식', (s) => s.language.format(selectionOnly: true)),
    cmd(_chord(_e, LogicalKeyboardKey.keyF), '선택 영역 서식', (s) => s.language.format(selectionOnly: true)),

    // Refactoring and navigation.
    cmd(_chord(_r, _r), '이름 바꾸기', (s) => s.language.startRename()),
    cmd(_key(LogicalKeyboardKey.f2), '이름 바꾸기', (s) => s.language.startRename()),
    cmd(_key(LogicalKeyboardKey.f12), '정의로 이동', (s) => s.language.goToDefinition()),
    cmd(_key(LogicalKeyboardKey.f12, shift: true), '모든 참조 찾기', (s) {
      showPanel();
      s.language.findAllReferences();
    }),
    cmd(_chord(_k, _r), '모든 참조 찾기', (s) {
      showPanel();
      s.language.findAllReferences();
    }),
    cmd(_chord(_k, LogicalKeyboardKey.keyI), '요약 정보', (s) => s.language.showQuickInfo()),
    cmd(_key(LogicalKeyboardKey.keyG, control: true), '줄로 이동', goToLine),
    KeyCommand(_key(LogicalKeyboardKey.keyT, control: true), '모두 이동 (프로젝트)', goToAll),

    // Selection and case.
    cmd(_key(LogicalKeyboardKey.bracketRight, control: true), '짝 괄호로 이동', (s) => s.commands.gotoBrace()),
    cmd(
      _key(LogicalKeyboardKey.bracketRight, control: true, shift: true),
      '짝 괄호까지 선택',
      (s) => s.commands.gotoBrace(extend: true),
    ),
    cmd(_key(LogicalKeyboardKey.keyU, control: true), '소문자로', (s) => s.commands.lowercase()),
    cmd(_key(LogicalKeyboardKey.keyU, control: true, shift: true), '대문자로', (s) => s.commands.uppercase()),
    cmd(_key(LogicalKeyboardKey.keyW, control: true), '단어 선택', (s) => s.commands.selectWord()),
    cmd(_key(LogicalKeyboardKey.equal, shift: true, alt: true), '선택 영역 확장', (s) => s.commands.expandSelection()),
    cmd(_key(LogicalKeyboardKey.minus, shift: true, alt: true), '선택 영역 축소', (s) => s.commands.shrinkSelection()),
    cmd(_key(LogicalKeyboardKey.arrowUp, control: true), '한 줄 위로 스크롤', (s) => _scrollLine(s, -lineHeight())),
    cmd(_key(LogicalKeyboardKey.arrowDown, control: true), '한 줄 아래로 스크롤', (s) => _scrollLine(s, lineHeight())),

    // Find.
    cmd(_key(LogicalKeyboardKey.f3), '다음 찾기', (s) => _findNext(s, forward: true)),
    cmd(_key(LogicalKeyboardKey.f3, shift: true), '이전 찾기', (s) => _findNext(s, forward: false)),
    cmd(_key(LogicalKeyboardKey.f3, control: true), '선택한 단어 찾기', _findWord),

    // Outlining.
    cmd(_chord(_m, _m), '개요 확장/축소', (s) => s.commands.toggleFold()),
    cmd(_chord(_m, LogicalKeyboardKey.keyL), '모든 개요 확장/축소', (s) => s.commands.toggleAllFolds()),
    cmd(_chord(_m, LogicalKeyboardKey.keyO), '정의로 축소', (s) => s.commands.collapseToDefinitions()),
    cmd(_chord(_m, LogicalKeyboardKey.keyP), '개요 중지 (모두 펼치기)', (s) => s.commands.expandAll()),

    // View and debugging.
    KeyCommand(_chord(_e, LogicalKeyboardKey.keyW), '자동 줄 바꿈', toggleWordWrap),
    cmd(_key(LogicalKeyboardKey.f9, control: true, shift: true), '모든 중단점 삭제', (s) => s.clearBreakpoints()),
  ];
}

void _scrollLine(ProjectSession s, double delta) {
  final v = s.scroll.verticalScroller;
  if (!v.hasClients) return;
  final p = v.position;
  v.jumpTo((p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent));
}

void _findNext(ProjectSession s, {required bool forward}) {
  final f = s.find;
  if (f.value == null || f.findInputController.text.isEmpty) {
    f.findMode();
    return;
  }
  forward ? f.nextMatch() : f.previousMatch();
  final match = f.currentMatchSelection;
  if (match != null) {
    s.controller.selection = match;
    s.controller.makeCursorCenterIfInvisible();
  }
}

void _findWord(ProjectSession s) {
  if (s.controller.selection.isCollapsed) s.commands.selectWord();
  s.find.findMode();
  s.focusNode.requestFocus();
}
