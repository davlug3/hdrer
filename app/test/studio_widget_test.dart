import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/studio_theme.dart';
import 'package:hdrer_studio/studio_validation.dart';
import 'package:hdrer_studio/widgets/friendly_error_view.dart';

void main() {
  testWidgets('switches tabs and scrolls list to top when reselecting active tab',
      (WidgetTester tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildStudioTheme(brightness: Brightness.dark),
        home: StatefulBuilder(
          builder: (context, setState) {
            var tab = 0;
            return StatefulBuilder(
              builder: (context, setInner) => Scaffold(
                bottomNavigationBar: NavigationBar(
                  selectedIndex: tab,
                  onDestinationSelected: (n) {
                    if (n == tab) {
                      if (controller.hasClients && controller.offset > 0) {
                        controller.animateTo(
                          0,
                          duration: const Duration(milliseconds: 200),
                          curve: Curves.easeOutCubic,
                        );
                      }
                      return;
                    }
                    setInner(() => tab = n);
                  },
                  destinations: const [
                    NavigationDestination(icon: Icon(Icons.tune), label: 'New'),
                    NavigationDestination(icon: Icon(Icons.folder), label: 'Projects'),
                  ],
                ),
                body: ListView.builder(
                  controller: controller,
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: 40,
                  itemBuilder: (context, index) => SizedBox(
                    height: 60,
                    child: Text('Tab $tab Item $index'),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );

    expect(find.text('Tab 0 Item 0'), findsOneWidget);
    controller.jumpTo(500);
    await tester.pump();
    expect(controller.offset, 500);

    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();
    expect(controller.offset, 0);

    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    expect(find.text('Tab 1 Item 0'), findsOneWidget);
  });

  testWidgets('renders FriendlyErrorView with friendly message and compact fallback',
      (WidgetTester tester) async {
    final details = FlutterErrorDetails(
      exception: StateError('Boom'),
      stack: StackTrace.current,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildStudioTheme(brightness: Brightness.dark),
        home: SizedBox(
          width: 400,
          height: 500,
          child: FriendlyErrorView(details: details),
        ),
      ),
    );

    expect(find.text('Something went wrong'), findsOneWidget);
    expect(find.text('Restarting the app should fix it.'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildStudioTheme(brightness: Brightness.dark),
        home: SizedBox(
          width: 80,
          height: 80,
          child: FriendlyErrorView(details: details),
        ),
      ),
    );

    expect(find.byIcon(Icons.priority_high_rounded), findsOneWidget);
  });

  test('validates studio group counts, project config, and RAW stats messages', () {
    expect(
      validatePickedGroup(
        paths: ['/tmp/a.dng', '/tmp/b.dng'],
        fileNames: ['a.dng', 'b.dng'],
        isRaw: true,
        existingGroupCount: 0,
        existingTotalPhotos: 0,
      ),
      isNull,
    );
    expect(
      validatePickedGroup(
        paths: ['/tmp/a.jpg'],
        fileNames: ['a.jpg'],
        isRaw: false,
        existingGroupCount: 0,
        existingTotalPhotos: 0,
      ),
      contains('2–16 photos per angle'),
    );

    final stats = parseRawStatsLines([
      'no_usable_exposure 9',
      'negative_channels_clamped 2',
    ]);
    final msg = buildStageCompletionMessage(
      completedStageIndex: 2,
      hasRawProfile: true,
      rawStats: stats,
    );
    expect(msg, contains('9 angle pixels have no usable exposure'));
    expect(msg, contains('2 negative color values were set to zero'));
  });
}
