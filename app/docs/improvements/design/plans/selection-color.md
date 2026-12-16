# Fix: Match text selection colors to the app theme

> Follow the steps in order. Run every check. If anything in "STOP if"
> happens, stop and report instead of improvising.

- **Link**: https://flutterpro.design/details/md/selection-color
- **Needs new dependency**: none

## Why

`MaterialApp` applies default tinted colors for text selection in inputs. Matching `textSelectionTheme` to your app colors keeps cursor, selection highlight, and selection handles consistent with your design.

## Where

```dart
// lib/main.dart:13-17 — current
  @override
  Widget build(BuildContext context) => MaterialApp(
    title:'HDRer Studio',
    theme:ThemeData(colorScheme:ColorScheme.fromSeed(seedColor:Colors.teal),useMaterial3:true),
    darkTheme:ThemeData(colorScheme:ColorScheme.fromSeed(seedColor:Colors.teal,brightness:Brightness.dark),useMaterial3:true),
    home:const Studio());
```

## The fix

Configure `textSelectionTheme` on both light and dark `ThemeData` instances in `StudioApp.build` using `Colors.teal.withValues(alpha: 0.28)` for `selectionColor` and `Colors.teal` for `selectionHandleColor` and `cursorColor`. Imitate `lib/main.dart`.

```dart
// target
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'HDRer Studio',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
      useMaterial3: true,
      textSelectionTheme: TextSelectionThemeData(
        selectionColor: Colors.teal.withValues(alpha: 0.28),
        selectionHandleColor: Colors.teal,
        cursorColor: Colors.teal,
      ),
    ),
    darkTheme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal, brightness: Brightness.dark),
      useMaterial3: true,
      textSelectionTheme: TextSelectionThemeData(
        selectionColor: Colors.teal.withValues(alpha: 0.28),
        selectionHandleColor: Colors.teal,
        cursorColor: Colors.teal,
      ),
    ),
    home: const Studio(),
  );
```

## Steps

1. In `lib/main.dart`, add `textSelectionTheme` with `selectionColor: Colors.teal.withValues(alpha: 0.28)`, `selectionHandleColor: Colors.teal`, and `cursorColor: Colors.teal` to `theme` in `StudioApp.build`.
2. In `lib/main.dart`, add the same `textSelectionTheme` configuration to `darkTheme` in `StudioApp.build`.

## Check it

`dart analyze` exits clean.
`grep -c "textSelectionTheme" lib/main.dart` -> 2
`grep -c "selectionHandleColor" lib/main.dart` -> 2

## Don't touch

- `lib/native/engine.dart`, `lib/lens_profile.dart`, and `lib/raw_formats.dart` (native engine and helper files are out of scope).
- No new dependencies unless declared in the header.
- No refactors, renames, or cleanups beyond the fix.

## STOP if

- The code at any location in "Where" doesn't match the quoted excerpt (the codebase moved on since this plan was written).
- The fix seems to require touching something in "Don't touch".
- A check fails twice.

## When you're done

Selecting and editing text in lens profile and focal ratio fields now uses consistent teal selection highlights, cursor color, and selection handles in both light and dark modes. Open `lib/main.dart` to see the theme configuration.
