import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/native/background_render.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = BackgroundRender.channel;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    channel.setMethodCallHandler(null);
  });

  test('Android holds one lease through project binding and progress', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'start' ? 42 : null;
    });
    final lease = (await BackgroundRender.start('Stitching panorama', android: true))!;
    await lease.bindProject('/data/user/0/example/project');
    await lease.update(detail: 'Merge', progress: 0.4, force: true);
    await lease.finish();
    await lease.finish(); // Cleanup is idempotent.
    await lease.update(progress: 1, force: true);
    expect(calls.map((call) => call.method), ['start', 'project', 'update', 'finish']);
    expect(calls[0].arguments, {'label': 'Stitching panorama'});
    expect(calls[1].arguments, {'id': 42, 'path': '/data/user/0/example/project'});
    expect(calls[2].arguments, {'id': 42, 'detail': 'Merge', 'progress': 0.4, 'force': true});
    expect(calls[3].arguments, {'id': 42});
    expect(lease.ensureActive, throwsStateError);
  });

  test('service startup failure blocks unprotected processing', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'background_processing', message: 'Not visible');
    });
    await expectLater(
      BackgroundRender.start('Merge', android: true),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('Not visible'))),
    );
  });

  test('notification failure does not abort processing', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'start') return 42;
      if (call.method == 'update') throw PlatformException(code: 'notification');
      return null;
    });
    final lease = (await BackgroundRender.start('Merge', android: true))!;
    await lease.update(progress: 0.1, force: true);
    lease.ensureActive();
    await lease.finish();
  });

  test('other platforms do not call the Android bridge', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      fail('Unexpected Android method: ${call.method}');
    });
    expect(await BackgroundRender.start('Merge', android: false), isNull);
  });
}
