// Immutable angle settings. Existing projects retain reference deghosting.
enum MergeAlgorithm {
  reference('Reference deghost'),
  consensus('Consensus deghost'),
  staticHdr('Static weighted HDR');
  const MergeAlgorithm(this.label);
  final String label;
}

class MergeSettings {
  final double localStrength, motionTolerance, outputEv;
  final bool feather;
  final MergeAlgorithm algorithm;

  const MergeSettings({
    this.localStrength = 1,
    this.motionTolerance = 1,
    this.feather = true,
    this.algorithm = MergeAlgorithm.reference,
    this.outputEv = 0,
  }) : assert(localStrength >= 0 && localStrength <= 1),
       assert(motionTolerance >= .5 && motionTolerance <= 2),
       assert(outputEv >= -3 && outputEv <= 3);

  MergeSettings copyWith({double? localStrength, double? motionTolerance,
    bool? feather, double? outputEv, MergeAlgorithm? algorithm}) => MergeSettings(
      localStrength: localStrength ?? this.localStrength,
      motionTolerance: motionTolerance ?? this.motionTolerance,
      feather: feather ?? this.feather,
      algorithm: algorithm ?? this.algorithm,
      outputEv: outputEv ?? this.outputEv,
    );

  Map<String, Object> toJson() => {
    'localStrength': localStrength, 'motionTolerance': motionTolerance,
    'feather': feather, 'outputEv': outputEv, 'algorithm': algorithm.name,
  };

  factory MergeSettings.fromJson(Object? value) {
    if (value is! Map) return const MergeSettings();
    double read(String key, double fallback, double min, double max) {
      final v = value[key];
      return v is num && v.isFinite && v >= min && v <= max
          ? v.toDouble() : fallback;
    }
    return MergeSettings(
      localStrength: read('localStrength', 1, 0, 1),
      motionTolerance: read('motionTolerance', 1, .5, 2),
      feather: value['feather'] != false,
      algorithm: MergeAlgorithm.values.firstWhere((a) => a.name == value['algorithm'], orElse: () => MergeAlgorithm.reference),
      outputEv: read('outputEv', 0, -3, 3),
    );
  }

  String get nativeConfig =>
      '$localStrength $motionTolerance ${feather ? 1 : 0} $outputEv\n';
  // Only geometry determines the registration cache. Exposure/merge changes
  // can reuse verified registration and calibration, but not the old merge.
  Object get registrationKey => localStrength;
  String get bracketRow => '$localStrength $motionTolerance ${feather ? 1 : 0} ${algorithm.index}';
  String get renderKey => '$bracketRow $outputEv';
}

// Per-angle display EV never enters the grouped radiance render.
String encodeBracketSettings(List<MergeSettings> angles, double outputEv) =>
    '${angles.length} $outputEv\n${angles.map((a) => a.bracketRow).join('\n')}\n';
