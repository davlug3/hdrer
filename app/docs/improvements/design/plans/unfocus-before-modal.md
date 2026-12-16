# Fix: Unfocus active text fields before opening dialogs

> Follow the steps in order. Run every check. If anything in "STOP if"
> happens, stop and report instead of improvising.

- **Link**: https://flutterpro.design/details/md/unfocus-before-modal
- **Needs new dependency**: none

## Why

Opening a modal while a text field is focused can bring the keyboard back when the modal closes, even though the user has moved on. Calling `FocusManager.instance.primaryFocus?.unfocus()` before opening a dialog keeps the keyboard dismissed cleanly.

## Where

```dart
// lib/main.dart:99-101 — current
  Future<void> cleanup(String path) async {
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Delete this project?'),content:const Text('Deletes all project copies and generated outputs. Original imported photos are not modified. Export results first.'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Delete project'))]));
```

```dart
// lib/main.dart:154-156 — current
  Future<void> reset(int stage) async {
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Reset generated stages?'),content:const Text('This removes generated results from this stage onward, but preserves source photos. Export first.'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Reset'))]));
```

## The fix

Call `FocusManager.instance.primaryFocus?.unfocus();` immediately before `showDialog` in both `cleanup` and `reset` inside `_StudioState`. Imitate `lib/main.dart`.

```dart
// target
  Future<void> cleanup(String path) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Delete this project?'),content:const Text('Deletes all project copies and generated outputs. Original imported photos are not modified. Export results first.'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Delete project'))]));
```

```dart
// target
  Future<void> reset(int stage) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Reset generated stages?'),content:const Text('This removes generated results from this stage onward, but preserves source photos. Export first.'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Reset'))]));
```

## Steps

1. In `cleanup` in `lib/main.dart`, call `FocusManager.instance.primaryFocus?.unfocus();` before `showDialog`.
2. In `reset` in `lib/main.dart`, call `FocusManager.instance.primaryFocus?.unfocus();` before `showDialog`.

## Check it

`dart analyze` exits clean.
`grep -c "FocusManager.instance.primaryFocus?.unfocus()" lib/main.dart` -> 2

## Don't touch

- `lib/native/engine.dart`, `lib/lens_profile.dart`, and `lib/raw_formats.dart` (native engine and helper files are out of scope).
- No new dependencies unless declared in the header.
- No refactors, renames, or cleanups beyond the fix.

## STOP if

- The code at any location in "Where" doesn't match the quoted excerpt (the codebase moved on since this plan was written).
- The fix seems to require touching something in "Don't touch".
- A check fails twice.

## When you're done

Opening the delete project or reset stage dialogs now unfocuses any active text field first so the keyboard does not pop back up unexpectedly when the dialog closes. Open `lib/main.dart` to see the `FocusManager` calls before `showDialog`.
