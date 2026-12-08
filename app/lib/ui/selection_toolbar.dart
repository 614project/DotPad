import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

/// Phones and tablets: the editor shows [mobileSelectionToolbar] there (desktops use the keyboard).
bool get isTouchPlatform =>
    defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;

/// The cut / copy / paste popup the editor shows on phones after a long press, a double tap or a handle drag.
final SelectionToolbarController mobileSelectionToolbar = MobileSelectionToolbarController(
  builder: buildSelectionToolbar,
);

Widget buildSelectionToolbar({
  required BuildContext context,
  required TextSelectionToolbarAnchors anchors,
  required CodeLineEditingController controller,
  required VoidCallback onDismiss,
  required VoidCallback onRefresh,
}) {
  void then(VoidCallback action) {
    action();
    onDismiss();
  }

  final selected = !controller.selection.isCollapsed;
  final everything = _coversAll(controller);
  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: anchors,
    buttonItems: [
      if (selected) ContextMenuButtonItem(label: '잘라내기', onPressed: () => then(controller.cut)),
      if (selected) ContextMenuButtonItem(label: '복사', onPressed: () => then(controller.copy)),
      ContextMenuButtonItem(label: '붙여넣기', onPressed: () => then(controller.paste)),
      if (!everything)
        ContextMenuButtonItem(
          label: '모두 선택',
          onPressed: () {
            controller.selectAll();
            onRefresh();
          },
        ),
    ],
  );
}

bool _coversAll(CodeLineEditingController controller) {
  final s = controller.selection;
  final lines = controller.codeLines;
  return s.startIndex == 0 &&
      s.startOffset == 0 &&
      s.endIndex == lines.length - 1 &&
      s.endOffset == lines[lines.length - 1].length;
}
