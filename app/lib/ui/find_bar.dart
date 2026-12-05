import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

import 'common.dart';
import 'theme.dart';

/// Find / replace bar shown above the editor (Ctrl+F, Ctrl+H).
class FindBar extends StatelessWidget implements PreferredSizeWidget {
  const FindBar({super.key, required this.controller, required this.readOnly});

  final CodeFindController controller;
  final bool readOnly;

  @override
  Size get preferredSize {
    final v = controller.value;
    if (v == null) return Size.zero;
    return Size(double.infinity, v.replaceMode ? 84 : 46);
  }

  @override
  Widget build(BuildContext context) {
    final v = controller.value;
    if (v == null) return const SizedBox.shrink();
    final c = DotPadColors.of(context);
    final result = v.result;
    final count = result == null || result.matches.isEmpty ? '결과 없음' : '${result.index + 1}/${result.matches.length}';
    return Material(
      color: c.surface,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: _field(
                    context,
                    controller.findInputController,
                    controller.findInputFocusNode,
                    '찾기',
                    onSubmit: controller.nextMatch,
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 64,
                  child: Text(count, style: TextStyle(fontSize: 12, color: c.textMuted)),
                ),
                ToolButton(
                  icon: Icons.text_fields,
                  tooltip: '대소문자 구분',
                  active: v.option.caseSensitive,
                  onPressed: controller.toggleCaseSensitive,
                ),
                ToolButton(icon: Icons.code, tooltip: '정규식', active: v.option.regex, onPressed: controller.toggleRegex),
                ToolButton(icon: Icons.keyboard_arrow_up, tooltip: '이전', onPressed: controller.previousMatch),
                ToolButton(icon: Icons.keyboard_arrow_down, tooltip: '다음', onPressed: controller.nextMatch),
                if (!readOnly)
                  ToolButton(
                    icon: Icons.find_replace,
                    tooltip: '바꾸기',
                    active: v.replaceMode,
                    onPressed: controller.toggleMode,
                  ),
                ToolButton(icon: Icons.close, tooltip: '닫기 (Esc)', onPressed: controller.close),
              ],
            ),
            if (v.replaceMode) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: _field(
                      context,
                      controller.replaceInputController,
                      controller.replaceInputFocusNode,
                      '바꿀 내용',
                      onSubmit: controller.replaceMatch,
                    ),
                  ),
                  const SizedBox(width: 8),
                  PillButton(icon: Icons.done, label: '바꾸기', filled: false, onPressed: controller.replaceMatch),
                  const SizedBox(width: 6),
                  PillButton(icon: Icons.done_all, label: '모두', filled: false, onPressed: controller.replaceAllMatches),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _field(
    BuildContext context,
    TextEditingController text,
    FocusNode focus,
    String hint, {
    required VoidCallback onSubmit,
  }) {
    return SizedBox(
      height: 32,
      child: TextField(
        controller: text,
        focusNode: focus,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          hintText: hint,
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        ),
        onSubmitted: (_) {
          onSubmit();
          focus.requestFocus();
        },
      ),
    );
  }
}
