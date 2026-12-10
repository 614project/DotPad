# Local modifications (DotPad)

This is a vendored copy of [re_editor](https://github.com/reqable/re-editor) 0.10.0 (MIT).
DotPad needs completion prompts that arrive asynchronously from the language server, so:

- `CodeAutocomplete.refreshListenable` re-runs the prompts builder for the current caret when notified.
- The selected prompt is kept across refreshes, and Tab accepts a prompt (as Enter does).
- `CodeLineEditingController.fromTextWithSpanBuilder` creates a controller from text with a span builder
  (used to draw diagnostic squiggles).
- Typing a quote directly before the same quote steps over it (like closing brackets already did).
- Android / iOS keyboards: the line handed to the keyboard now has an invisible marker at both ends
  (`_kPrefix`, `_kSuffix` in `_code_input.dart`). Caret-only updates that land on a marker (Gboard / Samsung
  Keyboard space-bar cursor drag, keyboard arrow keys) move to the previous / next line instead of
  deleting the line break or stopping; deleting the trailing marker is a forward delete.
- Autocomplete prompts are shown while the keyboard composes an identifier (Android keyboards compose
  every word), and accepting a prompt commits the composition first (`_code_editable.dart`).
- The prompt overlay stays above the on-screen keyboard (`_code_autocomplete.dart`).
- `CodeAutocompleteResult.apply` lets a prompt insert itself (DotPad's multi-line snippets).
- Android / iOS key events (`_onMobileKey` in `code_editor.dart`): arrow keys, Home / End, Tab, Delete and
  Ctrl+A / C / X / V / Z / Y are handled by the editor. Keyboards send arrow keys for their space-bar
  cursor drag, and without this the app's default shortcuts turned them into focus traversal. Up / Down /
  Tab still go to the completion popup while it shows.
- Tapping the caret again (`_onMobileTapUp`) shows the selection toolbar with Paste, as Android fields do.
- Multiple carets (`code_multi_cursor.dart`, `CodeEditor.multiCursorController`): Visual Studio box selection
  (Shift+Alt+arrows, Alt+drag), Ctrl+Alt+click, Shift+Alt+. / ; / , (carets at matches). Typing, Backspace /
  Delete, Enter, Tab, cut / copy / paste and caret moves apply at every caret as one undo step. The keyboard
  input goes through `_CodeInputController.multiCursor` (`_code_input.dart`); the extra selections and
  carets are painted by `_CodeFieldRender.extraSelections`, and `columnPositionAt` maps a point to a
  (line, column) past the line end for box selection.
- `extendSelectionToWordBoundaryForward` / `Backward` were swapped (forward moved left); fixed, and the
  default Alt+Shift+arrow bindings swapped back to match.
- Ctrl+Shift+drag, and dragging after a double click, select whole words (`_wordDragging`, `_snapToWord` in
  `_code_selection.dart`).
- `CodeAutocomplete.acceptWithEnter`: with false only Tab accepts a prompt and Enter starts a new line.
- `CodeLineEditingController.positionScreenOffset` gives the global position of a text position (DotPad places
  its quick info card under the caret).
- `shortcutOverrideActions` yield to an enabled action above the editor first, as the built-in actions do
  (`_code_shortcuts.dart`): an app that overrides Tab or Enter still lets the autocomplete accept a prompt.
- Esc closes the autocomplete prompts (desktop shortcuts and `_onMobileKey`).
