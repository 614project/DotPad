/// Where the phone's front camera cuts into the screen (Android full screen draws the top bar under it).
enum CameraHole {
  /// From the cutout Android reports.
  auto('자동'),
  none('없음'),
  center('가운데'),
  left('왼쪽'),
  right('오른쪽');

  const CameraHole(this.label);

  final String label;

  static CameraHole parse(String? name) => CameraHole.values.asNameMap()[name] ?? CameraHole.auto;
}
