enum ToneOperator {
  reinhard('Reinhard'),
  drago('Drago'),
  durand('Durand-style base/detail'),
  filmic('Filmic (Hable)'),
  aces('ACES-inspired'),
  local('Local adaptive'),
  agx('AgX'),
  acesRrtodt('ACES RRT/ODT');

  const ToneOperator(this.label);
  final String label;
}

enum OutputSpace {
  srgb('sRGB'),
  p3('Display P3'),
  adobe('Adobe RGB'),
  rec709('Rec.709'),
  rec2020('Rec.2020'),
  acescg('ACEScg');

  const OutputSpace(this.label);
  final String label;
  List<OutputTransfer> get transfers => switch (this) {
    srgb || p3 => [OutputTransfer.srgb, OutputTransfer.linear],
    adobe => [OutputTransfer.adobe, OutputTransfer.linear],
    rec709 => [OutputTransfer.rec709, OutputTransfer.linear],
    rec2020 => [
      OutputTransfer.rec709,
      OutputTransfer.hlg,
      OutputTransfer.pq,
      OutputTransfer.linear,
    ],
    acescg => [OutputTransfer.linear],
  };
}

enum OutputTransfer {
  srgb('sRGB'),
  adobe('Gamma 2.199'),
  rec709('Rec.709 / SDR OETF'),
  hlg('HLG (scene signal)'),
  pq('PQ (1000-nit target)'),
  linear('Linear');

  const OutputTransfer(this.label);
  final String label;
}

class DisplayStats {
  const DisplayStats(
    this.width,
    this.height,
    this.covered,
    this.shadows,
    this.highlights,
    this.histogram,
  );
  final int width, height, covered, shadows, highlights;
  final List<int> histogram;
}
