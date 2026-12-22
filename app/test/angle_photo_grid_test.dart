import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/studio_workflow_models.dart';
import 'package:hdrer_studio/widgets/angle_photo_grid.dart';

void main() {
  test('RAW thumbnails are cached, serialized, and paused for a render', () async {
    final started = <String>[];
    final first = Completer<Uint8List?>();
    final cache = RawThumbnailCache(loader: (path) async {
      started.add(path);
      if (path == 'a.dng') return first.future;
      return Uint8List.fromList([2]);
    });
    addTearDown(cache.dispose);
    final a = cache.get('a.dng');
    expect(identical(a, cache.get('a.dng')), isTrue);
    final b = cache.get('b.dng');
    await Future<void>.delayed(Duration.zero);
    expect(started, ['a.dng']);
    final idle = cache.pause();
    first.complete(Uint8List.fromList([1]));
    await idle;
    expect(await a, [1]);
    await Future<void>.delayed(Duration.zero);
    expect(started, ['a.dng']);
    cache.resume();
    expect(await b, [2]);
    expect(started, ['a.dng', 'b.dng']);
  });

  testWidgets('every frame wraps into the angle card and opens its own viewer', (tester) async {
    final photos = List.generate(5, (n) => ImportedPhotoItem(
      path: 'photo-$n.dng', angleLabel: 'Angle 1', exposureLabel: '$n EV'));
    final cache = RawThumbnailCache(loader: (_) async => null);
    addTearDown(cache.dispose);
    ImportedPhotoItem? selected;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
      child: SizedBox(width: 280, child: AnglePhotoGrid(photos: photos,
        cache: cache, onPhoto: (photo) => selected = photo)),
    ))));
    await tester.pumpAndSettle();
    for (final photo in photos) {
      expect(find.byKey(ValueKey(photo.path)), findsOneWidget);
    }
    final first = tester.getTopLeft(find.byKey(ValueKey(photos.first.path)));
    final last = tester.getTopLeft(find.byKey(ValueKey(photos.last.path)));
    expect(last.dy, greaterThan(first.dy));
    await tester.tap(find.byKey(ValueKey(photos.last.path)));
    expect(selected, same(photos.last));
    expect(tester.takeException(), isNull);
  });
}
