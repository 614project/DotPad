# Local modifications (DotPad)

This is a vendored copy of [re_editor](https://github.com/reqable/re-editor) 0.10.0 (MIT).
DotPad needs completion prompts that arrive asynchronously from the language server, so:

- `CodeAutocomplete.refreshListenable` re-runs the prompts builder for the current caret when notified.
- The selected prompt is kept across refreshes, and Tab accepts a prompt (as Enter does).
- `CodeLineEditingController.fromTextWithSpanBuilder` creates a controller from text with a span builder
  (used to draw diagnostic squiggles).
- Typing a quote directly before the same quote steps over it (like closing brackets already did).
