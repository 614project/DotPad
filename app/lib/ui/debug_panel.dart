import 'package:material_ui/material_ui.dart';

import '../core/protocol.dart';
import '../services/workspace.dart';
import 'common.dart';
import 'console_panel.dart' show consoleStyle;
import 'theme.dart';

/// Why the debugger stopped, for people.
String stopReasonText(DebugStop stop) => switch (stop.reason) {
  'breakpoint' => '중단점',
  'entry' => '시작',
  'pause' => '일시 중지',
  'exception' => '처리되지 않은 예외',
  _ => '한 단계 실행',
};

/// Continue / pause / step / stop buttons, shown under the top bar while a program is being debugged.
class DebugToolbar extends StatelessWidget {
  const DebugToolbar({super.key, required this.session, required this.onStop, required this.onRestart});

  final ProjectSession session;
  final VoidCallback onStop;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final stop = session.stopped;
    final paused = stop != null;
    final wide = MediaQuery.sizeOf(context).width >= 560;
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: 0.10),
        border: Border(bottom: BorderSide(color: c.warning.withValues(alpha: 0.35))),
      ),
      child: Row(
        children: [
          Icon(Icons.bug_report_outlined, size: 17, color: c.warning),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              paused
                  ? '${stopReasonText(stop)}${stop.line != null ? ' · 줄 ${stop.line! + 1}' : ''}'
                        '${stop.exception != null ? ' · ${stop.exception}' : ''}'
                  : (session.debugging ? '디버그 실행 중' : '디버그 준비 중…'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: stop?.reason == 'exception' ? c.error : c.text,
              ),
            ),
          ),
          ToolButton(
            icon: Icons.play_arrow_rounded,
            tooltip: '계속 (F5)',
            color: c.success,
            onPressed: paused ? () => session.debugAction('continue') : null,
          ),
          ToolButton(
            icon: Icons.pause_rounded,
            tooltip: '일시 중지',
            onPressed: session.debugging && !paused ? () => session.debugAction('pause') : null,
          ),
          if (wide) const SizedBox(width: 6),
          ToolButton(
            icon: Icons.redo_rounded,
            tooltip: '프로시저 단위 실행 (F10)',
            onPressed: paused ? () => session.debugAction('stepOver') : null,
          ),
          ToolButton(
            icon: Icons.south_rounded,
            tooltip: '한 단계씩 코드 실행 (F11)',
            onPressed: paused ? () => session.debugAction('stepIn') : null,
          ),
          ToolButton(
            icon: Icons.north_rounded,
            tooltip: '프로시저 나가기 (Shift+F11)',
            onPressed: paused && stop.stack.length > 1 ? () => session.debugAction('stepOut') : null,
          ),
          if (wide) const SizedBox(width: 6),
          ToolButton(icon: Icons.replay_rounded, tooltip: '다시 시작 (Ctrl+Shift+F5)', onPressed: onRestart),
          ToolButton(icon: Icons.stop_rounded, tooltip: '중지 (Shift+F5)', color: c.error, onPressed: onStop),
        ],
      ),
    );
  }
}

/// Variables and call stack of the paused program.
class DebugView extends StatefulWidget {
  const DebugView({super.key, required this.session, required this.fontSize});

  final ProjectSession session;
  final double fontSize;

  @override
  State<DebugView> createState() => _DebugViewState();
}

class _DebugViewState extends State<DebugView> {
  /// Expanded variables by path ("list/[0]"), kept across stops so a tree opened once stays open while stepping.
  final Set<String> _expanded = {};
  final _variablesScroll = ScrollController();

  @override
  void dispose() {
    _variablesScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final s = widget.session;
    final stop = s.stopped;
    if (stop == null) {
      final text = s.debugging
          ? '프로그램이 실행 중입니다. 중단점에 닿거나 일시 중지하면 변수와 호출 스택이 여기에 표시됩니다.'
          : !s.canDebug
          ? 'F# 프로젝트는 디버거를 지원하지 않습니다.'
          : '줄 번호 왼쪽을 눌러(또는 F9) 중단점을 두고 디버그(F5)로 실행하세요.\n'
                'F10 / F11 로 첫 문장부터 한 단계씩 실행할 수도 있습니다.';
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: c.textFaint, fontSize: 13, height: 1.5),
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final variables = _section(context, '변수', _variables(context, stop));
        final stack = _section(context, '호출 스택', _stack(context, stop));
        if (constraints.maxWidth >= 640) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 3, child: variables),
              VerticalDivider(width: 1, color: c.border),
              Expanded(flex: 2, child: stack),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 3, child: variables),
            Divider(height: 1, color: c.border),
            Expanded(flex: 2, child: stack),
          ],
        );
      },
    );
  }

  Widget _section(BuildContext context, String title, Widget child) {
    final c = DotPadColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          child: Text(
            title,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c.textMuted, letterSpacing: 0.2),
          ),
        ),
        Expanded(child: child),
      ],
    );
  }

  Widget _variables(BuildContext context, DebugStop stop) {
    final c = DotPadColors.of(context);
    final rows = <(DebugVariable, int, String)>[];
    void add(List<DebugVariable> list, int depth, String parent) {
      for (final v in list) {
        final path = '$parent/${v.name}';
        rows.add((v, depth, path));
        if (v.children.isNotEmpty && _expanded.contains(path)) add(v.children, depth + 1, path);
      }
    }

    add(stop.locals, 0, '');
    final exception = stop.exception;
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
        child: Text(
          exception ?? '이 위치에서 볼 수 있는 지역 변수가 없습니다.',
          style: TextStyle(fontSize: 12.5, color: exception != null ? c.error : c.textFaint, height: 1.45),
        ),
      );
    }
    final mono = consoleStyle(context, widget.fontSize);
    return SelectionArea(
      child: Scrollbar(
        controller: _variablesScroll,
        child: ListView.builder(
          controller: _variablesScroll,
          padding: const EdgeInsets.only(bottom: 8),
          itemCount: rows.length,
          itemBuilder: (context, i) {
            final (v, depth, path) = rows[i];
            final expandable = v.children.isNotEmpty;
            final open = _expanded.contains(path);
            return InkWell(
              onTap: expandable ? () => setState(() => open ? _expanded.remove(path) : _expanded.add(path)) : null,
              child: Padding(
                padding: EdgeInsets.fromLTRB(8.0 + depth * 16, 2, 12, 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 18,
                      child: expandable
                          ? Icon(
                              open ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_right,
                              size: 16,
                              color: c.textMuted,
                            )
                          : null,
                    ),
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: v.name,
                              style: TextStyle(color: c.accent),
                            ),
                            TextSpan(
                              text: ' = ',
                              style: TextStyle(color: c.textFaint),
                            ),
                            TextSpan(text: v.value),
                            if (v.type.isNotEmpty)
                              TextSpan(
                                text: '   ${v.type}',
                                style: TextStyle(color: c.textFaint, fontSize: mono.fontSize! * 0.86),
                              ),
                          ],
                        ),
                        style: mono,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _stack(BuildContext context, DebugStop stop) {
    final c = DotPadColors.of(context);
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 8),
      itemCount: stop.stack.length,
      itemBuilder: (context, i) {
        final f = stop.stack[i];
        return InkWell(
          onTap: () => widget.session.reveal(f.line, 0),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Row(
              children: [
                SizedBox(width: 18, child: i == 0 ? Icon(Icons.arrow_right_rounded, size: 18, color: c.warning) : null),
                Expanded(
                  child: Text(
                    f.name.isEmpty ? '<최상위 문>' : f.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: i == 0 ? c.text : c.textMuted),
                  ),
                ),
                Text('줄 ${f.line + 1}', style: TextStyle(fontSize: 12, color: c.textFaint)),
              ],
            ),
          ),
        );
      },
    );
  }
}
