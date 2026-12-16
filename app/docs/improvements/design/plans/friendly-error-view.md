# Fix: Show a friendly view when a widget fails to build

> Follow the steps in order. Run every check. If anything in "STOP if"
> happens, stop and report instead of improvising.

- **Link**: https://flutterpro.design/details/md/friendly-error-view
- **Needs new dependency**: none

## Why

When a widget fails to build, Flutter swaps it with the red screen in debug and an empty grey box in release. Showing a friendly error view in theme colors avoids raw exception text in release while still supporting long-press error copying and debug diagnostics.

## Where

```dart
// lib/main.dart:9-18 — current
void main() => runApp(const StudioApp());
class StudioApp extends StatelessWidget {
  const StudioApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title:'HDRer Studio',
    theme:ThemeData(colorScheme:ColorScheme.fromSeed(seedColor:Colors.teal),useMaterial3:true),
    darkTheme:ThemeData(colorScheme:ColorScheme.fromSeed(seedColor:Colors.teal,brightness:Brightness.dark),useMaterial3:true),
    home:const Studio());
}
```

## The fix

Add `FriendlyErrorView` in `lib/widgets/friendly_error_view.dart` and assign `ErrorWidget.builder = (details) => FriendlyErrorView(details: details);` in `main()` before `runApp(const StudioApp())`. Imitate `lib/main.dart`.

```dart
// target in lib/main.dart
void main() {
  ErrorWidget.builder = (details) => FriendlyErrorView(details: details);
  runApp(const StudioApp());
}
```

```dart
// target in lib/widgets/friendly_error_view.dart
class FriendlyErrorView extends StatefulWidget {
  const FriendlyErrorView({
    super.key,
    required this.details,
  });

  final FlutterErrorDetails details;

  @override
  State<FriendlyErrorView> createState() => _FriendlyErrorViewState();
}
```

## Steps

1. Create `lib/widgets/friendly_error_view.dart` with `FriendlyErrorView`, `_FullView`, `_CompactView`, `_Badge`, and `_DebugText` adapting to available space and copying error details to the clipboard on long press.
2. In `lib/main.dart`, import `package:hdrer_studio/widgets/friendly_error_view.dart` and set `ErrorWidget.builder = (details) => FriendlyErrorView(details: details);` inside `main()` before `runApp(const StudioApp())`.

## Check it

`dart analyze` exits clean.
`grep -c "ErrorWidget.builder" lib/main.dart` -> 1
`grep -c "FriendlyErrorView" lib/widgets/friendly_error_view.dart` -> 3

## Don't touch

- `lib/native/engine.dart`, `lib/lens_profile.dart`, and `lib/raw_formats.dart` (native engine and helper files are out of scope).
- No new dependencies unless declared in the header.
- No refactors, renames, or cleanups beyond the fix.

## STOP if

- The code at any location in "Where" doesn't match the quoted excerpt (the codebase moved on since this plan was written).
- The fix seems to require touching something in "Don't touch".
- A check fails twice.

## When you're done

If any widget fails to build, users now see a calm "Something went wrong" view in theme colors instead of a blank grey box in release, and long-pressing copies the error details to the clipboard. Open `lib/main.dart` and `lib/widgets/friendly_error_view.dart` to see the error view setup.
