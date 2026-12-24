import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/development_settings.dart';
import 'package:hdrer_studio/display_settings.dart';

void main() {
  test('recipe round trips and migrates legacy EV without doubling it', () {
    const initial = DevelopmentSettings(ev: 2, tone: ToneOperator.filmic, shadows: .5, blacks: -.25);
    expect(DevelopmentSettings.parse(initial.nativeRecipe).nativeRecipe, initial.nativeRecipe);
    expect(DevelopmentSettings.fromJson(initial.toJson()).nativeRecipe, initial.nativeRecipe);
    expect(DevelopmentSettings.fromJson(null, legacyEv: -2).ev, -2);
    expect(DevelopmentSettings.fromJson({'ev': 2}, legacyEv: -2).ev, 2);
    for (final bad in ['1 25 0 0 0 0 0 0', '1 0 7 0 0 0 0 0', '1 NaN 0 0 0 0 0 0',
      '1 0 0 0 0 0 0 11', '1 0 0 0 0 0 0']) {
      expect(() => DevelopmentSettings.parse(bad), throwsFormatException);
    }
  });
  test('saved recipe overrides legacy and preview freshness is tracked', () async {
    final folder = await Directory.systemTemp.createTemp('hdrer-develop-');
    addTearDown(() => folder.delete(recursive: true));
    await File('${folder.path}/stack.v1').writeAsString('1 1 2\n');
    expect(DevelopmentSettings.readOrLegacy(folder.path).ev, 2);
    final recipe = const DevelopmentSettings(ev: -1, highlights: -.2);
    await recipe.write(folder.path);
    expect(DevelopmentSettings.readOrLegacy(folder.path).ev, -1);
    expect(await recipe.previewMatches(folder.path), isFalse);
    await Directory('${folder.path}/preview').create();
    await File('${folder.path}/preview/development.snapshot').writeAsString(recipe.nativeRecipe);
    expect(await recipe.previewMatches(folder.path), isTrue);
    expect(await recipe.copyWith(ev: 0).previewMatches(folder.path), isFalse);
  });
}
