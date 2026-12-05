/// Moves breakpoints along with the text when lines are inserted or deleted.
///
/// The edit is located by comparing the lines of [before] and [after]: lines in the common prefix keep their
/// index and lines in the common suffix move by the change in line count. A breakpoint inside the changed region
/// stays where it is when that line still exists in the region, and is dropped when the region shrank past it
/// (its line was deleted).
Set<int> shiftBreakpoints(Set<int> breakpoints, String before, String after) {
  if (breakpoints.isEmpty || before == after) return breakpoints;
  final a = before.split('\n');
  final b = after.split('\n');
  if (a.length == b.length) return breakpoints;

  final limit = a.length < b.length ? a.length : b.length;
  var prefix = 0;
  while (prefix < limit && a[prefix] == b[prefix]) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < limit - prefix && a[a.length - 1 - suffix] == b[b.length - 1 - suffix]) {
    suffix++;
  }
  final delta = b.length - a.length;
  final changedEnd = b.length - suffix; // exclusive, in [after]
  final result = <int>{};
  for (final line in breakpoints) {
    if (line < prefix) {
      result.add(line);
    } else if (line >= a.length - suffix) {
      result.add(line + delta);
    } else if (line < changedEnd) {
      result.add(line);
    }
  }
  return result;
}
