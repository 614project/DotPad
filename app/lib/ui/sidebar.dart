import 'package:material_ui/material_ui.dart';

import '../core/project.dart';
import '../platform/platform.dart' as platform;
import '../services/workspace.dart';
import 'common.dart';
import 'dialogs.dart';
import 'theme.dart';

class Sidebar extends StatefulWidget {
  const Sidebar({super.key, required this.workspace, this.onOpened});

  final Workspace workspace;

  /// Called after a project is opened (closes the drawer on phones).
  final VoidCallback? onOpened;

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  final _filter = TextEditingController();

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final ws = widget.workspace;
    final q = _filter.text.trim().toLowerCase();
    final projects = ws.sorted.where((p) => q.isEmpty || p.fileName.toLowerCase().contains(q)).toList();
    return Container(
      color: c.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 6),
            child: Row(
              children: [
                Text(
                  '프로젝트',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.textMuted, letterSpacing: 0.4),
                ),
                const SizedBox(width: 6),
                Text('${ws.projects.length}', style: TextStyle(fontSize: 12, color: c.textFaint)),
                const Spacer(),
                ToolButton(
                  icon: Icons.add,
                  tooltip: '새 프로젝트 (Ctrl+N)',
                  onPressed: () async {
                    await showNewProjectDialog(context, ws);
                    widget.onOpened?.call();
                  },
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
            child: SizedBox(
              height: 32,
              child: TextField(
                controller: _filter,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText: '검색',
                  prefixIcon: Icon(Icons.search, size: 16, color: c.textFaint),
                  prefixIconConstraints: const BoxConstraints(minWidth: 32),
                  contentPadding: const EdgeInsets.symmetric(vertical: 6),
                ),
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              itemCount: projects.length,
              itemBuilder: (context, i) => _ProjectTile(project: projects[i], workspace: ws, onOpened: widget.onOpened),
            ),
          ),
          if (ws.store.location != null)
            Container(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.border)),
              ),
              padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
              child: Row(
                children: [
                  Icon(Icons.folder_outlined, size: 14, color: c.textFaint),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Tooltip(
                      message: ws.store.location!,
                      child: Text(
                        ws.store.location!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: c.textFaint),
                      ),
                    ),
                  ),
                  if (platform.canHostLocalServer && !platform.isMobilePlatform)
                    ToolButton(
                      icon: Icons.open_in_new,
                      size: 14,
                      tooltip: '폴더 열기',
                      onPressed: () => platform.revealInFileManager(ws.store.location!),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ProjectTile extends StatelessWidget {
  const _ProjectTile({required this.project, required this.workspace, this.onOpened});

  final Project project;
  final Workspace workspace;
  final VoidCallback? onOpened;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final active = workspace.active?.project == project;
    return GestureDetector(
      onSecondaryTapDown: (d) => _menu(context, d.globalPosition),
      onLongPressStart: (d) => _menu(context, d.globalPosition),
      child: Material(
        color: active ? c.accent.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          hoverColor: c.text.withValues(alpha: 0.05),
          onTap: () {
            workspace.open(project);
            onOpened?.call();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            child: Row(
              children: [
                LanguageBadge(project.language, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: project.name,
                          style: TextStyle(color: active ? c.text : c.text.withValues(alpha: 0.88)),
                        ),
                        TextSpan(
                          text: project.language.extension,
                          style: TextStyle(color: c.textFaint),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, fontWeight: active ? FontWeight.w600 : FontWeight.w500),
                  ),
                ),
                if (active)
                  ListenableBuilder(
                    listenable: workspace.active!,
                    builder: (context, _) => workspace.active?.isBusy == true
                        ? Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: SizedBox(
                              width: 10,
                              height: 10,
                              child: CircularProgressIndicator(strokeWidth: 1.5, color: c.success),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _menu(BuildContext context, Offset at) async {
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: const [
        PopupMenuItem(value: 'rename', child: Text('이름 바꾸기')),
        PopupMenuItem(value: 'duplicate', child: Text('복제')),
        PopupMenuItem(value: 'delete', child: Text('삭제')),
      ],
    );
    if (!context.mounted) return;
    switch (choice) {
      case 'rename':
        await showRenameDialog(context, workspace, project);
      case 'duplicate':
        await workspace.duplicate(project);
      case 'delete':
        await confirmDelete(context, workspace, project);
    }
  }
}
