# Fix: Don't let the system navigation bar cover the bottom of scrollable lists

> Follow the steps in order. Run every check. If anything in "STOP if"
> happens, stop and report instead of improvising.

- **Link**: https://flutterpro.design/details/md/safe-area-replacement
- **Needs new dependency**: none

## Why

The last item of scrollable lists gets obscured by the system navigation bar. Leave space as tall as that bar at the end of the list so the last item has breathing room against the bar.

## Where

```dart
// lib/main.dart:183-199 — current
      body:SafeArea(child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:760),child:ListView(padding:const EdgeInsets.all(20),children:[
      Text(status),if(busy)LinearProgressIndicator(value:progress==0?null:progress),
      if(tab==0)...[
        const SizedBox(height:20),
        DropdownButtonFormField<int>(initialValue:stack,decoration:const InputDecoration(labelText:'Workflow'),items:const [DropdownMenuItem(value:-1,child:Text('HDR panorama / brackets')),DropdownMenuItem(value:0,child:Text('SDR average')),DropdownMenuItem(value:1,child:Text('SDR consensus')),DropdownMenuItem(value:2,child:Text('SDR clean plate'))],onChanged:busy?null:(v)=>setState(()=>stack=v!)),
        SwitchListTile(
          title:const Text('Camera RAW (experimental)'),
          subtitle:Text(method==2
            ? 'DNG, NEF, ARW, CR2, CR3 and RAF. Supported variants only. Import each angle manually using the same camera, ISO and aperture. Clear all angles to change format.'
            : 'Use LibRaw for full-resolution linear processing.'),
          value:method==2,
          onChanged:busy||groups.isNotEmpty?null:(v)=>setState(()=>method=v?2:1),
        ),
```

## The fix

Remove `SafeArea` around the `ListView` and compute dynamic bottom padding from `MediaQuery.viewPaddingOf(context).bottom` with a minimum of `20` so content scrolls smoothly under the system navigation bar with bottom breathing room. Imitate `lib/main.dart`.

```dart
// target
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              20,
              20,
              20,
              MediaQuery.viewPaddingOf(context).bottom > 20
                  ? MediaQuery.viewPaddingOf(context).bottom
                  : 20,
            ),
            children: [
              Text(status),
```

## Steps

1. In `lib/main.dart`, remove the `SafeArea` wrapper around `Center` in `StudioState.build`.
2. In `lib/main.dart`, update the `ListView` padding so the bottom padding uses `MediaQuery.viewPaddingOf(context).bottom` when larger than `20`, or `20` otherwise.

## Check it

`dart analyze` exits clean.
`grep -c "viewPaddingOf" lib/main.dart` -> 1
`grep -c "SafeArea" lib/main.dart` -> 0

## Don't touch

- `lib/native/engine.dart`, `lib/lens_profile.dart`, and `lib/raw_formats.dart` (native engine and helper files are out of scope).
- No new dependencies unless declared in the header.
- No refactors, renames, or cleanups beyond the fix.

## STOP if

- The code at any location in "Where" doesn't match the quoted excerpt (the codebase moved on since this plan was written).
- The fix seems to require touching something in "Don't touch".
- A check fails twice.

## When you're done

Scrollable lists now slide cleanly to the bottom edge while keeping breathing room above the device navigation bar instead of getting clipped early or overlapped. Open `lib/main.dart` to see the updated `ListView` bottom padding.
