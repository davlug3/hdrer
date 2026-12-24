// Immutable angle settings. Existing projects retain reference deghosting.
enum MergeAlgorithm {
  reference('Reference deghost'),
  consensus('Consensus deghost'),
  staticHdr('Static weighted HDR'),
  average('Average stack', 0),
  majority('Consensus stack', 1),
  cleanPlate('Clean plate', 2),
  additive('Additive · sum', 3),
  lighten('Lighten · maximum', 4),
  darken('Darken · minimum', 5),
  median('Median stack', 6),
  exposureBlend('Well-exposed blend', 7),
  screen('Screen blend', 8);
  const MergeAlgorithm(this.label, [this.stackMode = -1]);
  final String label;
  final int stackMode;
  bool get isHdr => stackMode < 0;
  static MergeAlgorithm fromStack(int mode) => values.firstWhere((a) => a.stackMode == mode, orElse: () => consensus);
}

class MergeSettings {
  final double localStrength, motionTolerance, outputEv, radianceEv;
  final bool feather;
  final MergeAlgorithm algorithm;

  const MergeSettings({
    this.localStrength = 1,
    this.motionTolerance = 1,
    this.feather = true,
    this.algorithm = MergeAlgorithm.reference,
    this.outputEv = 0,
    this.radianceEv = 0,
  }) : assert(localStrength >= 0 && localStrength <= 2),
       assert(motionTolerance >= .01 && motionTolerance <= 5),
       assert(outputEv >= -3 && outputEv <= 3),
       assert(radianceEv >= -16 && radianceEv <= 16);

  MergeSettings copyWith({double? localStrength, double? motionTolerance,
    bool? feather, double? outputEv, double? radianceEv, MergeAlgorithm? algorithm}) => MergeSettings(
      localStrength: localStrength ?? this.localStrength,
      motionTolerance: motionTolerance ?? this.motionTolerance,
      feather: feather ?? this.feather,
      algorithm: algorithm ?? this.algorithm,
      outputEv: outputEv ?? this.outputEv,
      radianceEv: radianceEv ?? this.radianceEv,
    );

  Map<String, Object> toJson() => {
    'localStrength': localStrength, 'motionTolerance': motionTolerance,
    'feather': feather, 'outputEv': outputEv, 'radianceEv': radianceEv, 'algorithm': algorithm.name,
  };

  factory MergeSettings.fromJson(Object? value) {
    if (value is! Map) return const MergeSettings();
    double read(String key, double fallback, double min, double max) {
      final v = value[key];
      return v is num && v.isFinite && v >= min && v <= max
          ? v.toDouble() : fallback;
    }
    return MergeSettings(
      localStrength: read('localStrength', 1, 0, 2),
      motionTolerance: read('motionTolerance', 1, .01, 5),
      feather: value['feather'] != false,
      algorithm: MergeAlgorithm.values.firstWhere((a) => a.name == value['algorithm'], orElse: () => MergeAlgorithm.reference),
      outputEv: read('outputEv', 0, -3, 3),
      radianceEv: read('radianceEv', 0, -16, 16),
    );
  }

  String get nativeConfig =>
      '$localStrength $motionTolerance ${feather ? 1 : 0} $outputEv\n';
  // Only geometry determines the registration cache. Exposure/merge changes
  // can reuse verified registration and calibration, but not the old merge.
  Object get registrationKey => localStrength;
  String get bracketRow => '$localStrength $motionTolerance ${feather ? 1 : 0} ${algorithm.index}';
  String get renderKey => '$bracketRow $radianceEv';
}

// Per-angle display EV never enters the grouped radiance render.
String encodeBracketSettings(List<MergeSettings> angles, double outputEv) =>
    '${angles.length} $outputEv\n${angles.map((a) => a.bracketRow).join('\n')}\n';

String encodeStackSettings(MergeSettings settings) =>
    '${settings.localStrength} ${settings.motionTolerance} ${settings.outputEv}\n';

String encodeCompositeSettings(List<MergeSettings> angles, double outputEv) =>
    '${angles.length} $outputEv\n${angles.map((a) => '${a.localStrength} ${a.motionTolerance} ${a.algorithm.stackMode}').join('\n')}\n';
