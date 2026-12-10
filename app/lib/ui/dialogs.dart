import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/language.dart';
import '../core/project.dart';
import '../platform/platform.dart' as platform;
import '../platform/window_chrome.dart';
import '../services/connection.dart';
import '../services/settings.dart';
import '../services/workspace.dart';
import 'camera_hole.dart';
import 'common.dart';
import 'snippets_dialog.dart';
import 'theme.dart';

Future<void> showNewProjectDialog(BuildContext context, Workspace ws, {String initialName = '', Language? language}) {
  return showDialog<void>(
    context: context,
    builder: (context) => _NewProjectDialog(workspace: ws, initialName: initialName, language: language),
  );
}

class _NewProjectDialog extends StatefulWidget {
  const _NewProjectDialog({required this.workspace, required this.initialName, this.language});

  final Workspace workspace;
  final String initialName;
  final Language? language;

  @override
  State<_NewProjectDialog> createState() => _NewProjectDialogState();
}

class _NewProjectDialogState extends State<_NewProjectDialog> {
  late final _name = TextEditingController(text: widget.initialName);
  late Language _lang = widget.language ?? widget.workspace.active?.project.language ?? Language.csharp;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final name = _name.text.trim().isEmpty ? 'Scratch' : _name.text;
    Navigator.of(context).pop();
    await widget.workspace.create(name, _lang);
  }

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    return AlertDialog(
      title: const Text('새 프로젝트', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('파일 하나가 곧 프로젝트입니다.', style: TextStyle(fontSize: 13, color: c.textMuted)),
            const SizedBox(height: 14),
            Row(
              children: [
                for (final l in Language.values)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => setState(() => _lang = l),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            color: _lang == l ? l.color.withValues(alpha: 0.12) : c.surfaceHigh,
                            border: Border.all(color: _lang == l ? l.color : c.border, width: _lang == l ? 1.5 : 1),
                          ),
                          child: Column(
                            children: [
                              LanguageBadge(l, size: 30),
                              const SizedBox(height: 6),
                              Text(l.displayName, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _name,
              autofocus: true,
              decoration: InputDecoration(hintText: '이름 (예: Scratch)', suffixText: _lang.extension),
              onSubmitted: (_) => _create(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('취소')),
        FilledButton(onPressed: _create, child: const Text('만들기')),
      ],
    );
  }
}

Future<void> showRenameDialog(BuildContext context, Workspace ws, Project p) async {
  final ctrl = TextEditingController(text: p.name)
    ..selection = TextSelection(baseOffset: 0, extentOffset: p.name.length);
  final result = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('이름 바꾸기', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: 340,
        child: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(suffixText: p.language.extension),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('취소')),
        FilledButton(onPressed: () => Navigator.of(context).pop(ctrl.text), child: const Text('확인')),
      ],
    ),
  );
  ctrl.dispose();
  if (result != null && result.trim().isNotEmpty) await ws.rename(p, result);
}

Future<void> confirmDelete(BuildContext context, Workspace ws, Project p) async {
  final c = DotPadColors.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('삭제', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      content: Text('${p.fileName} 을(를) 삭제할까요? 되돌릴 수 없습니다.'),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('취소')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: c.error),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('삭제'),
        ),
      ],
    ),
  );
  if (ok == true) await ws.delete(p);
}

/// Ctrl+P: jump to any project by typing part of its name, or create one.
Future<void> showQuickSwitcher(BuildContext context, Workspace ws) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'quick-open',
    barrierColor: Colors.black.withValues(alpha: 0.35),
    transitionDuration: const Duration(milliseconds: 90),
    pageBuilder: (context, a1, a2) => _QuickSwitcher(workspace: ws),
  );
}

class _QuickSwitcher extends StatefulWidget {
  const _QuickSwitcher({required this.workspace});

  final Workspace workspace;

  @override
  State<_QuickSwitcher> createState() => _QuickSwitcherState();
}

class _QuickSwitcherState extends State<_QuickSwitcher> {
  final _query = TextEditingController();
  int _index = 0;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<Object> get _entries {
    final q = _query.text.trim();
    final lower = q.toLowerCase();
    final all = widget.workspace.recent;
    final matches =
        q.isEmpty
              ? all.skip(all.length > 1 ? 1 : 0).followedBy(all.take(all.length > 1 ? 1 : 0)).toList()
              : all.where((p) => _fuzzy(p.fileName.toLowerCase(), lower)).toList()
          ..sort((a, b) {
            if (q.isEmpty) return 0;
            final ap = a.name.toLowerCase().startsWith(lower) ? 0 : 1;
            final bp = b.name.toLowerCase().startsWith(lower) ? 0 : 1;
            return ap.compareTo(bp);
          });
    return [
      ...matches,
      if (q.isNotEmpty)
        for (final l in Language.values) (q, l),
    ];
  }

  static bool _fuzzy(String s, String q) {
    var j = 0;
    for (var i = 0; i < s.length && j < q.length; i++) {
      if (s[i] == q[j]) j++;
    }
    return j == q.length;
  }

  void _activate(Object entry) {
    Navigator.of(context).pop();
    switch (entry) {
      case Project p:
        widget.workspace.open(p);
      case (String name, Language lang):
        widget.workspace.create(name, lang);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final entries = _entries;
    if (_index >= entries.length) _index = entries.isEmpty ? 0 : entries.length - 1;
    return Align(
      alignment: const Alignment(0, -0.6),
      child: Material(
        color: c.surface,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        elevation: 12,
        child: Container(
          width: 520,
          constraints: const BoxConstraints(maxHeight: 440),
          decoration: BoxDecoration(
            border: Border.all(color: c.border),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(10),
                child: Focus(
                  onKeyEvent: (node, e) {
                    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
                    if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
                      setState(() => _index = (_index + 1) % (entries.isEmpty ? 1 : entries.length));
                      return KeyEventResult.handled;
                    }
                    if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
                      setState(() => _index = (_index - 1 + entries.length) % (entries.isEmpty ? 1 : entries.length));
                      return KeyEventResult.handled;
                    }
                    if (e.logicalKey == LogicalKeyboardKey.escape) {
                      Navigator.of(context).pop();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: TextField(
                    controller: _query,
                    autofocus: true,
                    style: const TextStyle(fontSize: 15),
                    decoration: InputDecoration(
                      hintText: '프로젝트 이름으로 이동 · 없으면 새로 만들기',
                      prefixIcon: Icon(Icons.search, size: 18, color: c.textFaint),
                    ),
                    onChanged: (_) => setState(() => _index = 0),
                    onSubmitted: (_) {
                      if (entries.isNotEmpty) _activate(entries[_index]);
                    },
                  ),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                  itemCount: entries.length,
                  itemBuilder: (context, i) {
                    final e = entries[i];
                    final selected = i == _index;
                    final Widget leading;
                    final Widget title;
                    switch (e) {
                      case Project p:
                        leading = LanguageBadge(p.language);
                        title = Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(text: p.name),
                              TextSpan(
                                text: p.language.extension,
                                style: TextStyle(color: c.textFaint),
                              ),
                            ],
                          ),
                        );
                      case (String name, Language lang):
                        leading = Icon(Icons.add_circle_outline, size: 20, color: lang.color);
                        title = Text('새 ${lang.displayName} 프로젝트: ${Project.sanitizeName(name)}${lang.extension}');
                      default:
                        return const SizedBox.shrink();
                    }
                    return InkWell(
                      onTap: () => _activate(e),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: selected ? c.accent.withValues(alpha: 0.16) : null,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            leading,
                            const SizedBox(width: 12),
                            Expanded(
                              child: DefaultTextStyle.merge(style: const TextStyle(fontSize: 14), child: title),
                            ),
                            if (selected) Text('Enter', style: TextStyle(fontSize: 11, color: c.textFaint)),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// [session] (the open project) gives the snippet manager its language and the editor's selection.
Future<void> showSettingsDialog(
  BuildContext context,
  AppSettings settings,
  ServerConnection connection, {
  ProjectSession? session,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => _SettingsDialog(settings: settings, connection: connection, session: session),
  );
}

class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog({required this.settings, required this.connection, this.session});

  final AppSettings settings;
  final ServerConnection connection;
  final ProjectSession? session;

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late final _url = TextEditingController(text: widget.settings.serverUrl);
  late final _token = TextEditingController(text: widget.settings.token);
  late ServerMode _mode = widget.settings.serverMode;

  AppSettings get s => widget.settings;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  bool get _serverChanged => _mode != s.serverMode || _url.text.trim() != s.serverUrl || _token.text.trim() != s.token;

  void _applyServer() {
    if (!_serverChanged) return;
    s.serverMode = _mode;
    s.serverUrl = _url.text;
    s.token = _token.text;
    widget.connection.reconnect();
  }

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final info = widget.connection.info;
    final canLocal = platform.canHostLocalServer;
    final autoLabel = canLocal ? '내장 .NET' : (platform.defaultServerUri != null ? '현재 서버' : '자동');
    return AlertDialog(
      title: const Text('설정', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: 460,
        child: ListenableBuilder(
          listenable: Listenable.merge([s, widget.connection]),
          builder: (context, _) => SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                _section(context, '컴파일 서버'),
                SegmentedButton<ServerMode>(
                  segments: [
                    ButtonSegment(
                      value: ServerMode.auto,
                      label: Text(autoLabel),
                      icon: const Icon(Icons.memory, size: 16),
                    ),
                    const ButtonSegment(
                      value: ServerMode.remote,
                      label: Text('원격 서버'),
                      icon: Icon(Icons.cloud_outlined, size: 16),
                    ),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (v) => setState(() => _mode = v.first),
                ),
                const SizedBox(height: 10),
                if (_mode == ServerMode.remote || (!canLocal && platform.defaultServerUri == null)) ...[
                  TextField(
                    controller: _url,
                    decoration: const InputDecoration(labelText: '서버 주소', hintText: 'https://dotpad.example.com'),
                  ),
                  const SizedBox(height: 8),
                ],
                TextField(
                  controller: _token,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '접속 토큰 (서버에 DOTPAD_TOKEN 이 설정된 경우)'),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(
                      Icons.circle,
                      size: 9,
                      color: switch (widget.connection.status) {
                        ConnectionStatus.connected => c.success,
                        ConnectionStatus.starting => c.warning,
                        _ => c.error,
                      },
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(switch (widget.connection.status) {
                        ConnectionStatus.connected =>
                          '${widget.connection.description} · .NET ${info?.runtimeVersion}${info?.sdkVersion != null ? ' (SDK ${info!.sdkVersion})' : ''}',
                        ConnectionStatus.starting => widget.connection.startMessage ?? '연결 중…',
                        _ => widget.connection.error ?? '연결 안 됨',
                      }, style: TextStyle(fontSize: 12, color: c.textMuted)),
                    ),
                    TextButton(
                      onPressed: () {
                        if (_serverChanged) {
                          _applyServer();
                        } else {
                          widget.connection.reconnect();
                        }
                      },
                      child: Text(_serverChanged ? '적용' : '다시 연결'),
                    ),
                  ],
                ),
                _section(context, '화면'),
                SegmentedButton<ThemeMode>(
                  segments: const [
                    ButtonSegment(value: ThemeMode.dark, label: Text('다크')),
                    ButtonSegment(value: ThemeMode.light, label: Text('라이트')),
                    ButtonSegment(value: ThemeMode.system, label: Text('시스템')),
                  ],
                  selected: {s.themeMode},
                  onSelectionChanged: (v) => s.themeMode = v.first,
                ),
                const SizedBox(height: 6),
                _slider(context, '편집기 글꼴 크기', s.editorFontSize, (v) => s.editorFontSize = v),
                _slider(context, '콘솔 글꼴 크기', s.consoleFontSize, (v) => s.consoleFontSize = v),
                if (WindowChrome.isDesktop)
                  _switch(
                    context,
                    defaultTargetPlatform == TargetPlatform.linux
                        ? '제목 표시줄까지 앱 화면 넓히기 (다시 시작하면 적용)'
                        : '제목 표시줄까지 앱 화면 넓히기',
                    s.extendTitleBar,
                    (v) => s.extendTitleBar = v,
                  ),
                if (WindowChrome.isAndroid)
                  _switch(context, '전체 화면 (상태 표시줄 숨기기)', s.fullScreen, (v) => s.fullScreen = v),
                if (WindowChrome.isAndroid && s.fullScreen) ...[
                  Row(
                    children: [
                      const Expanded(child: Text('카메라 구멍 위치', style: TextStyle(fontSize: 13.5))),
                      DropdownButton<CameraHole>(
                        value: s.cameraHole,
                        isDense: true,
                        underline: const SizedBox(),
                        borderRadius: BorderRadius.circular(8),
                        style: TextStyle(fontSize: 13.5, color: c.text),
                        items: [for (final h in CameraHole.values) DropdownMenuItem(value: h, child: Text(h.label))],
                        onChanged: (v) => s.cameraHole = v ?? CameraHole.auto,
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 2, bottom: 4),
                    child: Text(
                      '상단 바의 버튼이 카메라를 피해 놓입니다. 자동은 기기가 알려 주는 위치를 따릅니다.',
                      style: TextStyle(fontSize: 11.5, color: c.textMuted),
                    ),
                  ),
                ],
                _section(context, '편집기'),
                _switch(context, '자동 완성', s.autoCompletion, (v) => s.autoCompletion = v),
                _switch(
                  context,
                  'Enter 로도 자동 완성 선택 (끄면 Tab 으로만)',
                  s.enterAcceptsCompletion,
                  (v) => s.enterAcceptsCompletion = v,
                ),
                _switch(context, '입력하는 동안 문법 검사', s.liveDiagnostics, (v) => s.liveDiagnostics = v),
                _switch(context, '자동 줄 바꿈', s.wordWrap, (v) => s.wordWrap = v),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '코드 조각${s.snippets.isEmpty ? '' : ' (내 코드 조각 ${s.snippets.length}개)'}',
                        style: const TextStyle(fontSize: 13.5),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        final session = widget.session;
                        showSnippetsDialog(
                          context,
                          s,
                          language: session?.project.language,
                          selection: session == null || session.controller.selection.isCollapsed
                              ? ''
                              : session.controller.selectedText,
                        );
                      },
                      icon: const Icon(Icons.content_paste, size: 16),
                      label: const Text('관리'),
                    ),
                  ],
                ),
                _section(context, '글꼴'),
                Text(
                  '본문: Outfit (ASCII) · SUIT (그 외 문자)\n콘솔: Consolas${!canLocal && info?.consolasAvailable != true ? ' (서버에 글꼴이 없으면 대체 글꼴 사용)' : ''}',
                  style: TextStyle(fontSize: 12, color: c.textMuted, height: 1.5),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () {
            _applyServer();
            Navigator.of(context).pop();
          },
          child: const Text('닫기'),
        ),
      ],
    );
  }

  Widget _section(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 8),
    child: Text(
      title,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: DotPadColors.of(context).textMuted,
        letterSpacing: 0.3,
      ),
    ),
  );

  Widget _switch(BuildContext context, String label, bool value, ValueChanged<bool> onChanged) => Row(
    children: [
      Expanded(child: Text(label, style: const TextStyle(fontSize: 13.5))),
      Switch(value: value, onChanged: onChanged, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
    ],
  );

  Widget _slider(BuildContext context, String label, double value, ValueChanged<double> onChanged) => Row(
    children: [
      SizedBox(width: 120, child: Text(label, style: const TextStyle(fontSize: 13.5))),
      Expanded(
        child: Slider(value: value, min: 10, max: 28, divisions: 18, onChanged: onChanged),
      ),
      SizedBox(
        width: 30,
        child: Text(value.round().toString(), textAlign: TextAlign.end, style: const TextStyle(fontSize: 13)),
      ),
    ],
  );
}

/// Ctrl+G: moves the caret to a line ("줄" or "줄,열").
Future<void> showGoToLineDialog(BuildContext context, ProjectSession session) async {
  final ctrl = session.controller;
  final count = ctrl.lineCount;
  final input = TextEditingController(text: '${ctrl.selection.extentIndex + 1}')
    ..selection = TextSelection(baseOffset: 0, extentOffset: '${ctrl.selection.extentIndex + 1}'.length);
  String? error;
  final target = await showDialog<(int, int)>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        void submit() {
          final parts = input.text.split(RegExp(r'[,:\s]+')).where((p) => p.isNotEmpty).toList();
          final line = parts.isEmpty ? null : int.tryParse(parts[0]);
          final column = parts.length > 1 ? int.tryParse(parts[1]) : 1;
          if (line == null || line < 1 || line > count || column == null || column < 1) {
            setState(() => error = '1 ~ $count 사이의 줄 번호를 입력하세요.');
            return;
          }
          Navigator.of(context).pop((line - 1, column - 1));
        }

        return AlertDialog(
          title: const Text('줄로 이동'),
          content: SizedBox(
            width: 320,
            child: TextField(
              controller: input,
              autofocus: true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: '줄 번호 (1 - $count)', errorText: error, hintText: '줄 또는 줄,열'),
              onSubmitted: (_) => submit(),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('취소')),
            FilledButton(onPressed: submit, child: const Text('이동')),
          ],
        );
      },
    ),
  );
  input.dispose();
  if (target != null) session.reveal(target.$1, target.$2);
}
