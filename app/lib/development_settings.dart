import 'dart:io';

import 'display_settings.dart';

/// A display rendition recipe, never part of the scene-linear merge key.
class DevelopmentSettings {
  const DevelopmentSettings({
    this.ev = 0, this.tone = ToneOperator.reinhard,
    this.contrast = 0, this.highlights = 0, this.shadows = 0,
    this.whites = 0, this.blacks = 0,
  });
  final double ev, contrast, highlights, shadows, whites, blacks;
  final ToneOperator tone;

  DevelopmentSettings copyWith({
    double? ev, ToneOperator? tone, double? contrast, double? highlights,
    double? shadows, double? whites, double? blacks,
  }) => DevelopmentSettings(
    ev: ev ?? this.ev, tone: tone ?? this.tone,
    contrast: contrast ?? this.contrast, highlights: highlights ?? this.highlights,
    shadows: shadows ?? this.shadows, whites: whites ?? this.whites,
    blacks: blacks ?? this.blacks,
  );

  String get nativeRecipe => '1 $ev ${tone.index} $contrast $highlights $shadows $whites $blacks\n';

  Map<String, Object> toJson() => {
    'ev': ev, 'tone': tone.name, 'contrast': contrast, 'highlights': highlights,
    'shadows': shadows, 'whites': whites, 'blacks': blacks,
  };
  factory DevelopmentSettings.fromJson(Object? source, {double legacyEv = 0}) {
    final map = source is Map ? source : const {};
    double read(String key, double range, [double fallback = 0]) {
      final value = map[key];
      return value is num && value.isFinite && value.abs() <= range ? value.toDouble() : fallback;
    }
    return DevelopmentSettings(
      ev: read('ev', 6, legacyEv),
      tone: ToneOperator.values.firstWhere((v) => v.name == map['tone'], orElse: () => ToneOperator.reinhard),
      contrast: read('contrast', 1), highlights: read('highlights', 1),
      shadows: read('shadows', 1), whites: read('whites', 1), blacks: read('blacks', 1),
    );
  }

  static DevelopmentSettings parse(String source) {
    final fields = source.trim().split(RegExp(r'\s+'));
    if (fields.length != 8 || fields.first != '1') throw const FormatException('Invalid development recipe');
    final values = fields.skip(1).map(double.parse).toList();
    final tone = values[1];
    if (values.any((v) => !v.isFinite) || values[0].abs() > 6 ||
        tone != tone.roundToDouble() || tone < 0 || tone >= ToneOperator.values.length ||
        values.skip(2).any((v) => v.abs() > 1)) {
      throw const FormatException('Invalid development recipe values');
    }
    return DevelopmentSettings(ev: values[0], tone: ToneOperator.values[tone.toInt()],
      contrast: values[2], highlights: values[3], shadows: values[4], whites: values[5], blacks: values[6]);
  }

  static DevelopmentSettings? read(String root) {
    final file = File('$root/develop.v1');
    return file.existsSync() ? parse(file.readAsStringSync()) : null;
  }

  /// Legacy projects stored display EV in immutable merge configuration.
  static DevelopmentSettings readOrLegacy(String root) {
    final saved = read(root);
    if (saved != null) return saved;
    for (final entry in {'brackets.v2': 1, 'composites.v1': 1, 'stack.v1': 2, 'bracket.v1': 3}.entries) {
      final file = File('$root/${entry.key}');
      if (!file.existsSync()) continue;
      final fields = file.readAsStringSync().trim().split(RegExp(r'\s+'));
      final value = fields.length > entry.value ? double.tryParse(fields[entry.value]) : null;
      if (value != null && value.isFinite && value.abs() <= 3) return DevelopmentSettings(ev: value);
    }
    return const DevelopmentSettings();
  }

  Future<void> write(String root) async {
    final file = File('$root/develop.v1');
    if (await file.exists() && await file.readAsString() == nativeRecipe) return;
    final temp = await File('$root/develop.v1.tmp').writeAsString(nativeRecipe, flush: true);
    await temp.rename(file.path);
  }

  Future<bool> previewMatches(String root) async {
    final marker = File('$root/preview/development.snapshot');
    return await marker.exists() && await marker.readAsString() == nativeRecipe;
  }
}
