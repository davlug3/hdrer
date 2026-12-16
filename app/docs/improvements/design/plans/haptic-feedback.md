# Fix: Add haptic feedback to key interactions

> Follow the steps in order. Run every check. If anything in "STOP if"
> happens, stop and report instead of improvising.

- **Link**: https://flutterpro.design/details/md/haptic-feedback
- **Needs new dependency**: haptic_feedback (for typed haptic feedback with `Haptics.canVibrate()` and `Haptics.vibrate(...)`)

## Why

The app feels flat when taps and results happen in silence. Subtle haptic feedback on tab switches, toggles, completions, and errors makes key moments feel responsive in the hand.

## Where

```dart
// lib/main.dart:50-55 — current
  Future<void> task(Future<void> Function() action) async {
    if(busy)return;
    setState((){busy=true;progress=0;});
    try{await action();}catch(e){if(mounted)setState(()=>status=e.toString());}
    finally{if(mounted)setState(()=>busy=false);}
  }
```

```dart
// lib/main.dart:183-184 — current
      body:SafeArea(child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:760),child:ListView(padding:const EdgeInsets.all(20),children:[
      Text(status),if(busy)LinearProgressIndicator(value:progress==0?null:progress),
      if(tab==0)...[
        const SizedBox(height:20),
        DropdownButtonFormField<int>(initialValue:stack,decoration:const InputDecoration(labelText:'Workflow'),items:const [DropdownMenuItem(value:-1,child:Text('HDR panorama / brackets')),DropdownMenuItem(value:0,child:Text('SDR average')),DropdownMenuItem(value:1,child:Text('SDR consensus')),DropdownMenuItem(value:2,child:Text('SDR clean plate'))],onChanged:busy?null:(v)=>setState(()=>stack=v!)),
        SwitchListTile(
          title:const Text('Camera RAW (experimental)'),
```

## The fix

Add `HapticsHelper` backed by `haptic_feedback` to guard `Haptics.canVibrate()` once, and trigger `HapticsHelper.light()` on navigation destination changes and switch toggles, `HapticsHelper.success()` on completed tasks, and `HapticsHelper.error()` on caught errors. Imitate `lib/main.dart`.

```dart
// target
class HapticsHelper {
  HapticsHelper._();
  static bool? _canVibrate;

  static Future<void> _vibrate(HapticsType type) async {
    _canVibrate ??= await Haptics.canVibrate();
    if (_canVibrate ?? false) {
      await Haptics.vibrate(type);
    }
  }

  static Future<void> success() => _vibrate(HapticsType.success);
  static Future<void> error() => _vibrate(HapticsType.error);
  static Future<void> light() => _vibrate(HapticsType.light);
}
```

## Steps

1. Add `haptic_feedback: ^0.5.1+1` under `dependencies` in `pubspec.yaml`.
2. In `lib/main.dart`, import `package:haptic_feedback/haptic_feedback.dart` and add `HapticsHelper` as shown in "The fix".
3. In `_StudioState.task` in `lib/main.dart`, call `await HapticsHelper.error()` in the `catch` block and `await HapticsHelper.success()` after `await action()` succeeds.
4. In `_StudioState.build` in `lib/main.dart`, call `HapticsHelper.light()` in `NavigationBar.onDestinationSelected` and in the `SwitchListTile.onChanged` handlers.

## Check it

`dart analyze` exits clean.
`grep -c "HapticsHelper" lib/main.dart` -> 6
`grep -c "HapticsType" lib/main.dart` -> 3

## Don't touch

- `lib/native/engine.dart`, `lib/lens_profile.dart`, and `lib/raw_formats.dart` (native engine and helper files are out of scope).
- No new dependencies unless declared in the header.
- No refactors, renames, or cleanups beyond the fix.

## STOP if

- The code at any location in "Where" doesn't match the quoted excerpt (the codebase moved on since this plan was written).
- The fix seems to require touching something in "Don't touch".
- A check fails twice.

## When you're done

Switching tabs, flipping workflow toggles, completing tasks, and hitting errors now provide subtle haptic feedback when supported by the device. Open `lib/main.dart` to see `HapticsHelper` and its call sites.
