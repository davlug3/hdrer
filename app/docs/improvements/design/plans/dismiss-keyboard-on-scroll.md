# Fix: Dismiss the keyboard when scrolling the studio list

> Follow the steps in order. Run every check. If anything in "STOP if"
> happens, stop and report instead of improvising.

- **Link**: https://flutterpro.design/details/md/dismiss-keyboard-on-scroll
- **Needs new dependency**: none

## Why

The user finishes typing and scrolls to see the rest, but the keyboard stays covering half the screen. Scrolling means they are done with the field, so closing it on drag gets the keyboard out of the way.

## Where

```dart
// lib/main.dart:183-185 — current
      body:SafeArea(child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:760),child:ListView(padding:const EdgeInsets.all(20),children:[
      Text(status),if(busy)LinearProgressIndicator(value:progress==0?null:progress),
```

## The fix

Set `keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag` on the `ListView` inside `_StudioState.build` so dragging the list dismisses an open software keyboard. Imitate `lib/main.dart`.

```dart
// target
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(20),
            children: [
              Text(status),
```

## Steps

1. In `lib/main.dart`, add `keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag` to the `ListView` in `_StudioState.build`.

## Check it

`dart analyze` exits clean.
`grep -c "ScrollViewKeyboardDismissBehavior.onDrag" lib/main.dart` -> 1

## Don't touch

- `lib/native/engine.dart`, `lib/lens_profile.dart`, and `lib/raw_formats.dart` (native engine and helper files are out of scope).
- No new dependencies unless declared in the header.
- No refactors, renames, or cleanups beyond the fix.

## STOP if

- The code at any location in "Where" doesn't match the quoted excerpt (the codebase moved on since this plan was written).
- The fix seems to require touching something in "Don't touch".
- A check fails twice.

## When you're done

Dragging the studio list now dismisses the keyboard automatically so users can view the rest of the form or project controls without the keyboard blocking the screen. Open `lib/main.dart` to see `keyboardDismissBehavior` on the `ListView`.
