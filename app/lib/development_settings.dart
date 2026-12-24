import 'dart:io';

import 'display_settings.dart';

/// Positional native recipe v2. Offsets mirror core/src/grade.h.
class Grade {
  const Grade._(this.values);
  final List<double> values;
  static const neutral = Grade._([
    0,1,1, 0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,
    0,.25,.5,.75,1, 0,.25,.5,.75,1, 0,.25,.5,.75,1, 0,.25,.5,.75,1,
    0,0,0, 0,0,0, 0,0,0, 0,0,0, 0,0,0, 0,0,0,
  ]);
  static double minimum(int i) => i == 1 ? .1 :
      i <= 2 || (i >= 9 && i <= 11) || i == 14 || (i >= 18 && i < 38) ? 0 : -1;
  static double maximum(int i) => i == 1 ? 3 : 1;
  // Drag ranges stay small. Typed entries and saved recipes have wider bounds.
  static double floorFor(int i) => switch (i) {
    1 => .001, 9 || 10 || 11 || 14 => 0,
    0 || 2 => -4, >= 18 && < 38 => -4,
    15 || 16 || 17 => -16, _ => -10,
  };
  static double ceilingFor(int i) => switch (i) {
    1 => 100, 15 || 16 || 17 => 16,
    0 || 2 => 5, >= 18 && < 38 => 5, _ => 10,
  };
  factory Grade.parse(List<dynamic> source) {
    if (source.length != 56) throw const FormatException('Invalid grade size');
    final copy = <double>[];
    for (var i = 0; i < source.length; i++) {
      final n = source[i];
      if (n is! num || !n.isFinite || n < floorFor(i) || n > ceilingFor(i)) {
        throw const FormatException('Invalid grade value');
      }
      copy.add(n.toDouble());
    }
    if (copy[0] >= copy[2]) throw const FormatException('Invalid levels');
    return Grade._(List.unmodifiable(copy));
  }
  Grade change(int i, double value) => Grade.parse([...values]..[i] = value);
  bool get active {
    for (var i = 0; i < values.length; i++) {
      if (values[i] != neutral.values[i]) return true;
    }
    return false;
  }
}

/// A display rendition recipe, never part of the scene-linear merge key.
class DevelopmentSettings {
  const DevelopmentSettings({
    this.grade = Grade.neutral, this.ev = 0, this.tone = ToneOperator.reinhard,
    this.contrast = 0, this.highlights = 0, this.shadows = 0,
    this.whites = 0, this.blacks = 0,
  });
  final double ev, contrast, highlights, shadows, whites, blacks;
  final ToneOperator tone;
  final Grade grade;

  DevelopmentSettings copyWith({
    Grade? grade, double? ev, ToneOperator? tone, double? contrast, double? highlights,
    double? shadows, double? whites, double? blacks,
  }) => DevelopmentSettings(
    grade: grade ?? this.grade, ev: ev ?? this.ev, tone: tone ?? this.tone,
    contrast: contrast ?? this.contrast, highlights: highlights ?? this.highlights,
    shadows: shadows ?? this.shadows, whites: whites ?? this.whites,
    blacks: blacks ?? this.blacks,
  );

  String get nativeRecipe {
    final base = '$ev ${tone.index} $contrast $highlights $shadows $whites $blacks';
    return grade.active ? '2 $base ${grade.values.join(" ")}\n' : '1 $base\n';
  }

  Map<String, Object> toJson() => {
    if (grade.active) 'grade': grade.values,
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
      grade: map['grade'] == null ? Grade.neutral : Grade.parse(map['grade'] as List),
      ev: read('ev', 24, legacyEv),
      tone: ToneOperator.values.firstWhere((v) => v.name == map['tone'], orElse: () => ToneOperator.reinhard),
      contrast: read('contrast', 10), highlights: read('highlights', 10),
      shadows: read('shadows', 10), whites: read('whites', 10), blacks: read('blacks', 10),
    );
  }

  static DevelopmentSettings parse(String source) {
    final fields = source.trim().split(RegExp(r'\s+'));
    final advanced = fields.first == '2';
    if (advanced ? fields.length != 64 : fields.length != 8 || fields.first != '1') throw const FormatException('Invalid development recipe');
    final values = fields.skip(1).take(7).map(double.parse).toList();
    final tone = values[1];
    if (values.any((v) => !v.isFinite) || values[0].abs() > 24 ||
        tone != tone.roundToDouble() || tone < 0 || tone >= ToneOperator.values.length ||
        values.skip(2).any((v) => v.abs() > 10)) {
      throw const FormatException('Invalid development recipe values');
    }
    return DevelopmentSettings(grade: advanced ? Grade.parse(fields.skip(8).map(double.parse).toList()) : Grade.neutral,
      ev: values[0], tone: ToneOperator.values[tone.toInt()],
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
