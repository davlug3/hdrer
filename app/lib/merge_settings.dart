// Project-wide, immutable HDR settings. Native bracket.v1 validates the
// identical ranges. Defaults preserve the v28 quality pipeline.
class MergeSettings {
  final double localStrength, motionTolerance, outputEv;
  final bool feather;

  const MergeSettings({
    this.localStrength = 1,
    this.motionTolerance = 1,
    this.feather = true,
    this.outputEv = 0,
  }) : assert(localStrength >= 0 && localStrength <= 1),
       assert(motionTolerance >= .5 && motionTolerance <= 2),
       assert(outputEv >= -3 && outputEv <= 3);

  MergeSettings copyWith({double? localStrength, double? motionTolerance,
    bool? feather, double? outputEv}) => MergeSettings(
      localStrength: localStrength ?? this.localStrength,
      motionTolerance: motionTolerance ?? this.motionTolerance,
      feather: feather ?? this.feather,
      outputEv: outputEv ?? this.outputEv,
    );

  Map<String, Object> toJson() => {
    'localStrength': localStrength, 'motionTolerance': motionTolerance,
    'feather': feather, 'outputEv': outputEv,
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
      outputEv: read('outputEv', 0, -3, 3),
    );
  }

  String get nativeConfig =>
      '$localStrength $motionTolerance ${feather ? 1 : 0} $outputEv\n';
  // Only geometry determines the registration cache. Exposure/merge changes
  // can reuse verified registration and calibration, but not the old merge.
  Object get registrationKey => localStrength;
  Object get renderKey => nativeConfig;
}
