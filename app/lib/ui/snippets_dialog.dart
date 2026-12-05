import 'package:material_ui/material_ui.dart';

import '../core/language.dart';
import '../core/snippets.dart';
import '../services/settings.dart';
import 'theme.dart';

/// Lists the user's snippets and the built-in ones, and edits the user's.
///
/// [language] preselects the language of new snippets and the list filter; [selection] (the editor's selected
/// text) becomes the body of a new snippet.
Future<void> showSnippetsDialog(
  BuildContext context,
  AppSettings settings, {
  Language? language,
  String selection = '',
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => _SnippetsDialog(settings: settings, language: language, selection: selection),
  );
}

class _SnippetsDialog extends StatefulWidget {
  const _SnippetsDialog({required this.settings, this.language, this.selection = ''});

  final AppSettings settings;
  final Language? language;
  final String selection;

  @override
  State<_SnippetsDialog> createState() => _SnippetsDialogState();
}

class _SnippetsDialogState extends State<_SnippetsDialog> {
  late Language? _filter = widget.language;

  AppSettings get s => widget.settings;

  Future<void> _edit({Snippet? original, Snippet? template}) async {
    final result = await showDialog<Snippet>(
      context: context,
      builder: (context) => _SnippetEditor(
        initial:
            original ??
            template ??
            Snippet(prefix: '', body: widget.selection, languages: {if (widget.language != null) widget.language!}),
        isNew: original == null,
      ),
    );
    if (result == null) return;
    final list = [...s.snippets];
    final index = original == null ? -1 : list.indexOf(original);
    if (index >= 0) {
      list[index] = result;
    } else {
      list.add(result);
    }
    s.snippets = list;
  }

  void _delete(Snippet snippet) => s.snippets = [...s.snippets]..remove(snippet);

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    return AlertDialog(
      title: Row(
        children: [
          const Expanded(
            child: Text('코드 조각', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
          FilledButton.tonalIcon(
            onPressed: () => _edit(),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('새 코드 조각'),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        height: 480,
        child: ListenableBuilder(
          listenable: s,
          builder: (context, _) {
            bool visible(Snippet x) => _filter == null || x.appliesTo(_filter!);
            final mine = s.snippets.where(visible).toList();
            final builtin = builtinSnippets.where(visible).toList();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '접두어를 입력하면 자동 완성 목록에 나타나고, 고르면 본문이 들어갑니다. '
                  'Tab 으로 다음 자리(\$1, \$2 …, 마지막 \$0)로 이동합니다.',
                  style: TextStyle(fontSize: 12, color: c.textMuted, height: 1.45),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  children: [
                    ChoiceChip(
                      label: const Text('전체'),
                      selected: _filter == null,
                      onSelected: (_) => setState(() => _filter = null),
                    ),
                    for (final l in Language.values)
                      ChoiceChip(
                        label: Text(l.badge),
                        selected: _filter == l,
                        onSelected: (_) => setState(() => _filter = l),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    children: [
                      _header(context, '내 코드 조각'),
                      if (mine.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                          child: Text(
                            '아직 없습니다. 새로 만들거나 아래 기본 코드 조각을 복사해 고쳐 보세요.',
                            style: TextStyle(fontSize: 12.5, color: c.textFaint),
                          ),
                        ),
                      for (final x in mine)
                        _tile(
                          context,
                          x,
                          actions: [
                            IconButton(
                              tooltip: '편집',
                              icon: const Icon(Icons.edit_outlined, size: 18),
                              onPressed: () => _edit(original: x),
                            ),
                            IconButton(
                              tooltip: '삭제',
                              icon: const Icon(Icons.delete_outline, size: 18),
                              onPressed: () => _delete(x),
                            ),
                          ],
                          onTap: () => _edit(original: x),
                        ),
                      _header(context, '기본 코드 조각'),
                      for (final x in builtin)
                        _tile(
                          context,
                          x,
                          actions: [
                            IconButton(
                              tooltip: '복사해서 내 코드 조각으로',
                              icon: const Icon(Icons.copy_outlined, size: 18),
                              onPressed: () => _edit(template: x.copyWith()),
                            ),
                          ],
                          onTap: () => _edit(template: x.copyWith()),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('닫기'))],
    );
  }

  Widget _header(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
    child: Text(
      title,
      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: DotPadColors.of(context).textMuted),
    ),
  );

  Widget _tile(BuildContext context, Snippet x, {required List<Widget> actions, VoidCallback? onTap}) {
    final c = DotPadColors.of(context);
    final langs = x.languages.isEmpty ? '모든 언어' : x.languages.map((l) => l.badge).join(' · ');
    final preview = x.expand().text.split('\n').first;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          children: [
            Container(
              constraints: const BoxConstraints(minWidth: 64),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: c.surfaceHigh, borderRadius: BorderRadius.circular(6)),
              child: Text(
                x.prefix,
                style: TextStyle(
                  fontFamily: DotPadFonts.console,
                  fontFamilyFallback: DotPadFonts.consoleFallback,
                  fontSize: 13,
                  color: c.accent,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    x.description.isEmpty ? preview : x.description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13.5),
                  ),
                  Text(
                    '$langs  ·  $preview',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: c.textFaint),
                  ),
                ],
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

class _SnippetEditor extends StatefulWidget {
  const _SnippetEditor({required this.initial, required this.isNew});

  final Snippet initial;
  final bool isNew;

  @override
  State<_SnippetEditor> createState() => _SnippetEditorState();
}

class _SnippetEditorState extends State<_SnippetEditor> {
  late final _prefix = TextEditingController(text: widget.initial.prefix);
  late final _description = TextEditingController(text: widget.initial.description);
  late final _body = TextEditingController(text: widget.initial.body);
  late final Set<Language> _languages = {...widget.initial.languages};

  static final RegExp _validPrefix = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

  @override
  void dispose() {
    _prefix.dispose();
    _description.dispose();
    _body.dispose();
    super.dispose();
  }

  String? get _prefixError {
    final p = _prefix.text.trim();
    if (p.isEmpty) return null;
    return _validPrefix.hasMatch(p) ? null : '영문자, 숫자, _ 만 쓸 수 있습니다 (숫자로 시작 불가)';
  }

  bool get _valid => _prefix.text.trim().isNotEmpty && _prefixError == null && _body.text.isNotEmpty;

  void _save() {
    if (!_valid) return;
    Navigator.of(context).pop(
      Snippet(
        prefix: _prefix.text.trim(),
        body: _body.text,
        description: _description.text.trim(),
        languages: _languages,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    return AlertDialog(
      title: Text(
        widget.isNew ? '새 코드 조각' : '코드 조각 편집',
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 150,
                    child: TextField(
                      controller: _prefix,
                      autofocus: widget.isNew,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: '접두어',
                        hintText: 'cw',
                        errorText: _prefixError,
                        errorMaxLines: 3,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _description,
                      decoration: const InputDecoration(labelText: '설명 (선택)'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('언어', style: TextStyle(fontSize: 12.5, color: c.textMuted)),
                  for (final l in Language.values)
                    FilterChip(
                      label: Text(l.badge),
                      selected: _languages.contains(l),
                      onSelected: (on) => setState(() => on ? _languages.add(l) : _languages.remove(l)),
                    ),
                  Text(
                    _languages.isEmpty ? '선택하지 않으면 모든 언어' : '',
                    style: TextStyle(fontSize: 11.5, color: c.textFaint),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _body,
                minLines: 6,
                maxLines: 14,
                onChanged: (_) => setState(() {}),
                style: TextStyle(
                  fontFamily: DotPadFonts.console,
                  fontFamilyFallback: DotPadFonts.consoleFallback,
                  fontSize: 13.5,
                  height: 1.4,
                ),
                decoration: const InputDecoration(
                  labelText: '본문',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '\$1, \$2 … : Tab 으로 차례로 이동하는 자리 · \${1:기본값} : 기본값이 선택된 자리 · \$0 : 마지막 커서 위치\n'
                '\\\$ : \$ 문자 그대로 · 탭 문자는 들여쓰기 한 단계, 둘째 줄부터는 넣는 줄의 들여쓰기를 따릅니다.',
                style: TextStyle(fontSize: 11.5, color: c.textFaint, height: 1.5),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('취소')),
        FilledButton(onPressed: _valid ? _save : null, child: const Text('저장')),
      ],
    );
  }
}
