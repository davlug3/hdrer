import 'dart:convert';
import 'dart:io';

import 'display_settings.dart';

/// Positional native recipe v2. Offsets mirror core/src/grade.h.
class Grade {
  const Grade._(this.values, [this.lines = const [[], [], [], []], this.layers = const [], this.maskLinks = const [], this.wheels = const [], this.film = const [0.0, 0.0], this.healSpots = const []]);
  // Color wheels (lift RGB, gamma RGB, gain RGB, each -1..1) + film
  // [grain, halation] (0..1). Empty wheels = neutral.
  final List<double> wheels, film;
  // Heal/clone spots: [destX, destY, radius, srcX, srcY] normalized 0..1.
  final List<List<double>> healSpots;
  bool get healActive => healSpots.isNotEmpty;
  bool get wheelsActive => wheels.length == 9 &&
      (wheels.any((v) => v != 0) || film.any((v) => v != 0));
  final List<List<double>> lines, layers;
  // -1 = independent correction; otherwise parent index * 3 + operation.
  // Operations: 0 union, 1 subtract, 2 intersect. Groups are one level deep.
  final List<int> maskLinks;
  int link(int i) => maskLinks.isEmpty ? -1 : maskLinks[i];
  int rootOf(int i) => link(i) < 0 ? i : link(i) ~/ 3;
  bool get combined => maskLinks.any((v) => v >= 0);
  bool hasChildren(int i) => List.generate(layers.length, (j) => j)
      .any((j) => j != i && rootOf(j) == i);
  bool get extended => layers.isNotEmpty || lines.any((l) => l.isNotEmpty) || wheelsActive || healActive;
  List<double> get encoded => [
    ...values,
    if (extended) ...[
      for (final line in lines) ...[line.length/2, ...line],
      layers.length.toDouble(),
      for (final layer in layers) ...[...layer.take(17), (layer.length-17)/3, ...layer.skip(17)],
      if (combined || wheelsActive || healActive) for (var i = 0; i < layers.length; i++) link(i).toDouble(),
      if (wheelsActive || healActive) ...[
        11.0, ...(wheels.length == 9 ? wheels : List<double>.filled(9, 0.0)), ...film,
      ],
      if (healActive) ...[
        14.0, healSpots.length.toDouble(),
        for (final spot in healSpots) ...spot,
      ],
    ],
  ];
  List<double> line(int i) => lines[i].isNotEmpty ? lines[i] : [
    for (var j = 0; j < 5; j++) ...[j/4, values[18+i*5+j]],
  ];
  Grade withLine(int i, List<double> points) {
    final next = [...lines]..[i] = List.unmodifiable(points);
    final v = [...values];
    for (var j = 0; j < 5; j++) { v[18+i*5+j] = j/4; }
    return Grade._(List.unmodifiable(v), List.unmodifiable(next), layers, maskLinks, wheels, film, healSpots);
  }
  Grade withLayers(List<List<double>> next, {List<int>? links}) {
    final l = links ?? (next.length == layers.length ? maskLinks : const <int>[]);
    if (l.isNotEmpty && (l.length != next.length ||
        List.generate(l.length, (i) => i).any((i) =>
          l[i] < -1 || (l[i] >= 0 &&
            (l[i] ~/ 3 >= l.length || l[i] ~/ 3 == i || l[l[i] ~/ 3] >= 0))))) {
      throw const FormatException('Invalid mask combination');
    }
    return Grade._(values, lines, List.unmodifiable(next), List.unmodifiable(l), wheels, film, healSpots);
  }
  Grade withWheels(List<double> nextWheels, double grain, double halation) {
    if (nextWheels.length != 9 ||
        nextWheels.any((v) => !v.isFinite || v < -1 || v > 1) ||
        !grain.isFinite || grain < 0 || grain > 1 ||
        !halation.isFinite || halation < 0 || halation > 1) {
      throw const FormatException('Invalid color wheels');
    }
    return Grade._(values, lines, layers, maskLinks,
        List.unmodifiable(nextWheels), List.unmodifiable([grain, halation]), healSpots);
  }

  Grade withHealSpots(List<List<double>> spots) {
    if (spots.length > 256) throw const FormatException('Too many heal spots');
    for (final spot in spots) {
      if (spot.length != 5 ||
          spot.any((v) => !v.isFinite) ||
          spot[0] < 0 || spot[0] > 1 || spot[1] < 0 || spot[1] > 1 ||
          spot[2] < .002 || spot[2] > .25 ||
          spot[3] < 0 || spot[3] > 1 || spot[4] < 0 || spot[4] > 1) {
        throw const FormatException('Invalid heal spot');
      }
    }
    return Grade._(values, lines, layers, maskLinks, wheels, film,
        List.unmodifiable([for (final spot in spots) List<double>.unmodifiable(spot)]));
  }

  Grade removeLayer(int index) {
    final next = [...layers]..removeAt(index);
    final links = <int>[];
    for (var i=0; i<layers.length; i++) {
      if (i == index) continue;
      final l = link(i);
      final parent = rootOf(i);
      links.add(l < 0 || parent == index ? -1 : (parent > index ? parent-1 : parent)*3+l%3);
    }
    return withLayers(next, links: links);
  }
  static const layerMin = <double>[0,0,0,0,0,.001,.001,-36000,0,0,-16,-4,-4,-4,-4,0,0];
  static const layerMax = <double>[5,1,1,1,1,2,2,36000,1,1,16,4,4,4,4,1,1];
  final List<double> values;
  static const qualifier = <double>[
    5,1,0,0,.12,.055,1,.055,.08,1,0,0,0,0,0,.05,.95,
    .08,0,0,0,.5,.5,.35,.35,0,.2,1,0,
  ];
  static const keyMin = <double>[0,0,0,0,0,0,.001,.001,-36000,0,.1,-.5];
  static const keyMax = <double>[1,1,1,2,1,1,2,2,36000,1,5,.5];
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
    if (source.length < 56) throw const FormatException('Invalid grade size');
    final copy = <double>[];
    for (var i = 0; i < 56; i++) {
      final n = source[i];
      if (n is! num || !n.isFinite || n < floorFor(i) || n > ceilingFor(i)) {
        throw const FormatException('Invalid grade value');
      }
      copy.add(n.toDouble());
    }
    if (copy[0] >= copy[2]) throw const FormatException('Invalid levels');
    if (source.length == 56) return Grade._(List.unmodifiable(copy));
    var cursor = 56;
    double take(double low, double high) {
      final n = cursor < source.length ? source[cursor++] : null;
      if (n is! num || !n.isFinite || n < low || n > high) throw const FormatException('Invalid local grade');
      return n.toDouble();
    }
    int count(int max) {
      final n = take(0, max.toDouble());
      if (n != n.toInt()) throw const FormatException('Invalid count');
      return n.toInt();
    }
    final lines = <List<double>>[], layers = <List<double>>[];
    for (var c=0; c<4; c++) {
      final line = <double>[];
      final n = count(16);
      if (n == 1) throw const FormatException('Invalid curve');
      for (var j=0; j<n; j++) {
        final x = take(0,1);
        if ((j==0 ? x!=0 : x<=line[line.length-2]) || (j==n-1 && x!=1)) {
          throw const FormatException('Invalid curve');
        }
        line.addAll([x,take(-4,5)]);
      }
      lines.add(List.unmodifiable(line));
    }
    final n = count(12);
    for (var k=0; k<n; k++) {
      final a = [for (var j=0;j<17;j++) take(layerMin[j],layerMax[j])];
      final dabs = count(2048);
      if (a.take(3).any((v) => v != v.toInt()) || a[15]>a[16] || (a[0]!=4 && a[0]!=5 && dabs>0)) {
        throw const FormatException('Invalid mask');
      }
      if(a[0]==5){
        if(dabs!=4||a[4]>a[6]||a[5]>.5||a[6]>1||a[7]<0||a[7]>1) {
          throw const FormatException('Invalid HSL key');
        }
        for(var j=0;j<12;j++){a.add(take(keyMin[j],keyMax[j]));}
        if(a[20]!=a[20].toInt()||a[18]+a[19]>=1)throw const FormatException('Invalid matte');
      } else for (var j=0;j<dabs;j++) {
        a.addAll([take(0,1),take(0,1),take(-.25,.25)]);
        if (a.last.abs()<.002) throw const FormatException('Invalid radius');
      }
      layers.add(List.unmodifiable(a));
    }
    final links = <int>[];
    final remaining = source.length - cursor;
    // Tail layouts: [] | links[n] | wheels[12] (marker 11 + 9 + film 2) |
    // links[n] + wheels[12]. The marker+count disambiguates wheels-only
    // from links-only encodings.
    List<double>? wheels;
    List<double>? film;
    void readLinks() {
      for (var i=0; i<n; i++) {
        final v = take(-1, (n*3-1).toDouble());
        if (v != v.toInt()) throw const FormatException('Invalid mask link');
        links.add(v.toInt());
      }
    }
    void readWheels() {
      final marker = take(11, 11);
      if (marker != 11) throw const FormatException('Invalid wheels marker');
      wheels = [for (var j = 0; j < 9; j++) take(-1, 1)];
      film = [take(0, 1), take(0, 1)];
    }
    List<List<double>>? heal;
    void readHeal() {
      final marker = take(14, 14);
      if (marker != 14) throw const FormatException('Invalid heal marker');
      final count = take(0, 256);
      if (count != count.toInt()) throw const FormatException('Invalid heal count');
      heal = [
        for (var j = 0; j < count.toInt(); j++)
          [take(0, 1), take(0, 1), take(.002, .25), take(0, 1), take(0, 1)],
      ];
    }
    if (remaining >= n + 14 && (remaining - n - 14) % 5 == 0 &&
        source[cursor + n] == 11 && source[cursor + n + 12] == 14) {
      readLinks();
      readWheels();
      readHeal();
    } else if (remaining == 12) {
      readWheels();
    } else if (remaining == n + 12) {
      readLinks();
      readWheels();
    } else if (remaining == n && n > 0) {
      readLinks();
      if (!links.any((v) => v >= 0)) throw const FormatException('Empty combination');
    } else if (remaining != 0) {
      throw const FormatException('Extra mask data');
    }
    final base = Grade._(List.unmodifiable(copy),List.unmodifiable(lines)).withLayers(layers, links: links);
    var result = wheels == null ? base : base.withWheels(wheels!, film![0], film![1]);
    if (heal != null) result = result.withHealSpots(heal!);
    return result;
  }
  Grade change(int i, double value) =>
      Grade._(Grade.parse([...values]..[i] = value).values, lines, layers, maskLinks, wheels, film, healSpots);
  bool get active {
    if (extended) return true;
    if (wheelsActive) return true;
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
    // Distinguish adaptive NR from cached legacy renders without changing
    // the numeric recipe layout. Native readers tokenize on whitespace.
    final separator = grade.values[10] > 0 || grade.values[11] > 0 ? '  ' : ' ';
    final base = '$ev$separator${tone.index} $contrast $highlights $shadows $whites $blacks';
    if (grade.extended) return '${grade.healActive ? 6 : grade.wheelsActive ? 5 : grade.combined ? 4 : 3} $base ${grade.encoded.join(" ")}\n';
    return grade.active ? '2 $base ${grade.values.join(" ")}\n' : '1 $base\n';
  }

  Map<String, Object> toJson() => {
    if (grade.active) 'grade': grade.encoded,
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
    final extended = fields.first == '3' || fields.first == '4' || fields.first == '5' || fields.first == '6';
    final advanced = extended || fields.first == '2';
    if (extended ? fields.length < 69 : advanced ? fields.length != 64 : fields.length != 8 || fields.first != '1') throw const FormatException('Invalid development recipe');
    final values = fields.skip(1).take(7).map(double.parse).toList();
    final tone = values[1];
    if (values.any((v) => !v.isFinite) || values[0].abs() > 24 ||
        tone != tone.roundToDouble() || tone < 0 || tone >= ToneOperator.values.length ||
        values.skip(2).any((v) => v.abs() > 10)) {
      throw const FormatException('Invalid development recipe values');
    }
    final grade = advanced ? Grade.parse(fields.skip(8).map(double.parse).toList()) : Grade.neutral;
    if (fields.first == '4' && !grade.combined) throw const FormatException('Invalid grade version');
    if (fields.first != '4' && fields.first != '5' && fields.first != '6' && grade.combined) throw const FormatException('Invalid grade version');
    return DevelopmentSettings(grade: grade,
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

/// A named snapshot of a photo/project development state (settings plus
/// optional single-photo base adjustments and radiance gain). Copies are
/// scoped by the caller's draft key and stored as JSON in preferences.
class VirtualCopy {
  const VirtualCopy(this.name, this.settings, {this.base, this.gain});
  final String name;
  final DevelopmentSettings settings;
  final List<double>? base;
  final double? gain;

  Map<String, Object?> toJson() => {
        'name': name,
        'settings': settings.toJson(),
        if (base != null) 'base': base,
        if (gain != null) 'gain': gain,
      };

  static VirtualCopy? tryParse(Object? source) {
    if (source is! Map) return null;
    final name = source['name'];
    if (name is! String || name.trim().isEmpty) return null;
    final DevelopmentSettings settings;
    try {
      settings = DevelopmentSettings.fromJson(source['settings']);
    } catch (_) {
      return null;
    }
    List<double>? base;
    final rawBase = source['base'];
    if (rawBase != null) {
      if (rawBase is! List) return null;
      base = [];
      for (final v in rawBase) {
        if (v is! num || !v.isFinite) return null;
        base.add(v.toDouble());
      }
    }
    double? gain;
    final rawGain = source['gain'];
    if (rawGain != null) {
      if (rawGain is! num || !rawGain.isFinite) return null;
      gain = rawGain.toDouble();
    }
    return VirtualCopy(name, settings, base: base, gain: gain);
  }
}

/// Decodes a stored copies list. Malformed entries are skipped (storage
/// must never block opening the editor); later duplicates win by name.
List<VirtualCopy> decodeVirtualCopies(Object? source) {
  if (source is! List) return const [];
  final byName = <String, VirtualCopy>{};
  for (final entry in source) {
    final copy = VirtualCopy.tryParse(entry);
    if (copy != null) byName[copy.name] = copy;
  }
  return byName.values.toList();
}

String encodeVirtualCopies(List<VirtualCopy> copies) =>
    jsonEncode([for (final c in copies) c.toJson()]);
