enum FramingState {
  idle,
  scanning,
  locked,
  aligned,
  capturing,
}

enum AspectRatioOption {
  r4x5('4:5', 4 / 5),
  r3x4('3:4', 3 / 4),
  r1x1('1:1', 1.0),
  r16x9('16:9', 16 / 9);

  final String label;
  final double value;
  const AspectRatioOption(this.label, this.value);
}

enum FilmLook {
  clean('Clean', 'Asli tanpa color grade'),
  gold('Gold 200', 'Warm vintage daylight'),
  portra('Portra 400', 'Soft contrast & skin tone'),
  cinestill('Cine 800T', 'Cool shadow & highlight glow'),
  trix('Tri-X 400', 'Classic monochrome punch');

  final String label;
  final String description;
  const FilmLook(this.label, this.description);
}

enum FrameStyle {
  none('None'),
  thinWhite('Border'),
  polaroid('Instant'),
  filmStrip('Film');

  final String label;
  const FrameStyle(this.label);
}
