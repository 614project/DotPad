import 'package:material_ui/material_ui.dart';

import '../core/language.dart';
import 'theme.dart';

class LanguageBadge extends StatelessWidget {
  const LanguageBadge(this.language, {super.key, this.size = 22});

  final Language language;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: language.color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(size * 0.28),
        border: Border.all(color: language.color.withValues(alpha: 0.35)),
      ),
      child: Text(
        language.badge,
        style: TextStyle(fontSize: size * 0.42, fontWeight: FontWeight.w700, color: language.color, height: 1),
      ),
    );
  }
}

/// A compact icon button with a tooltip.
class ToolButton extends StatefulWidget {
  const ToolButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
    this.size = 18,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final double size;
  final bool active;

  @override
  State<ToolButton> createState() => _ToolButtonState();
}

class _ToolButtonState extends State<ToolButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final enabled = widget.onPressed != null;
    final hover = _hover && enabled;
    final Color iconColor = !enabled
        ? c.textFaint
        : widget.color ?? (widget.active ? c.accent : (hover ? c.text : c.textMuted));
    return Tooltip(
      message: widget.tooltip,
      // Its own (transparent) material: ink drawn on the page's material would hide under a coloured bar.
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: widget.onPressed,
          onHover: (v) => setState(() => _hover = v),
          hoverColor: Colors.transparent,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 90),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: widget.active
                  ? c.accent.withValues(alpha: hover ? 0.24 : 0.16)
                  : (hover ? c.text.withValues(alpha: 0.10) : Colors.transparent),
              borderRadius: BorderRadius.circular(7),
            ),
            child: Icon(widget.icon, size: widget.size, color: iconColor),
          ),
        ),
      ),
    );
  }
}

/// A draggable divider between two panes.
class Splitter extends StatelessWidget {
  const Splitter({super.key, required this.axis, required this.onDrag, this.onDragEnd});

  /// [Axis.horizontal] for a vertical bar between left and right panes.
  final Axis axis;
  final ValueChanged<double> onDrag;
  final VoidCallback? onDragEnd;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final horizontal = axis == Axis.horizontal;
    return MouseRegion(
      cursor: horizontal ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: horizontal ? (d) => onDrag(d.delta.dx) : null,
        onVerticalDragUpdate: horizontal ? null : (d) => onDrag(d.delta.dy),
        onHorizontalDragEnd: horizontal ? (_) => onDragEnd?.call() : null,
        onVerticalDragEnd: horizontal ? null : (_) => onDragEnd?.call(),
        child: SizedBox(
          width: horizontal ? 5 : double.infinity,
          height: horizontal ? double.infinity : 5,
          child: Center(
            child: Container(
              width: horizontal ? 1 : double.infinity,
              height: horizontal ? double.infinity : 1,
              color: c.border,
            ),
          ),
        ),
      ),
    );
  }
}

class PillButton extends StatefulWidget {
  const PillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.color,
    this.filled = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final Color? color;
  final bool filled;

  @override
  State<PillButton> createState() => _PillButtonState();
}

class _PillButtonState extends State<PillButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final col = widget.color ?? c.accent;
    final enabled = widget.onPressed != null;
    final hover = _hover && enabled;
    final filled = widget.filled;
    // Hover: a filled pill gets lighter, an outlined one gets a tint and a border in its colour.
    final Color background = filled
        ? (!enabled ? col.withValues(alpha: 0.45) : (hover ? Color.lerp(col, Colors.white, 0.16)! : col))
        : (hover ? col.withValues(alpha: 0.14) : Colors.transparent);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: widget.onPressed,
        onHover: (v) => setState(() => _hover = v),
        hoverColor: Colors.transparent,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          padding: EdgeInsets.symmetric(horizontal: widget.label.isEmpty ? 9 : 12, vertical: 6),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(8),
            border: filled ? null : Border.all(color: hover ? col.withValues(alpha: 0.7) : c.border),
            boxShadow: filled && hover
                ? [BoxShadow(color: col.withValues(alpha: 0.35), blurRadius: 8, offset: const Offset(0, 2))]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon, size: 16, color: filled ? Colors.white : (enabled ? col : c.textFaint)),
              if (widget.label.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: filled ? Colors.white : (enabled ? c.text : c.textFaint),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

IconData kindIcon(String kind) => switch (kind) {
  'class' => Icons.data_object,
  'struct' => Icons.view_in_ar_outlined,
  'interface' => Icons.share_outlined,
  'enum' || 'enumMember' => Icons.format_list_numbered,
  'delegate' => Icons.call_split,
  'namespace' || 'module' => Icons.folder_outlined,
  'method' => Icons.functions,
  'property' => Icons.tune,
  'field' || 'constant' => Icons.label_outline,
  'event' => Icons.bolt,
  'local' => Icons.abc,
  'typeParameter' => Icons.text_fields,
  'keyword' => Icons.key_outlined,
  'snippet' => Icons.content_paste,
  _ => Icons.notes,
};

Color kindColor(String kind) => switch (kind) {
  'class' || 'struct' || 'interface' || 'delegate' || 'typeParameter' => const Color(0xFFFFCB6B),
  'enum' || 'enumMember' || 'constant' => const Color(0xFFF78C6C),
  'namespace' || 'module' => const Color(0xFF9CA3AF),
  'method' => const Color(0xFFA78BFA),
  'property' || 'field' || 'event' => const Color(0xFF60A5FA),
  'local' => const Color(0xFF7FDBCA),
  'keyword' => const Color(0xFFC792EA),
  _ => const Color(0xFF9CA3AF),
};
