# Fix: Show the app version and build number in the app

> Follow the steps in order. Run every check. If anything in "STOP if"
> happens, stop and report instead of improvising.

- **Link**: https://flutterpro.design/details/md/show-app-version
- **Needs new dependency**: package_info_plus (to read `appName`, `version`, and `buildNumber` from platform package metadata)

## Why

When a user reports a bug, the first question is which version they are on, and the app currently has no place to show it. Displaying the app version and build number gives a clear, quiet reference for support and testing.

## Where

```dart
// lib/main.dart:180-185 — current
  @override
  Widget build(BuildContext context){
    final preview=root==null?null:File('$root/preview/preview.png');
    return Scaffold(appBar:AppBar(title:const Text('HDRer Studio')),bottomNavigationBar:NavigationBar(selectedIndex:tab,onDestinationSelected:busy?null:(n)=>setState(()=>tab=n),destinations:const [NavigationDestination(icon:Icon(Icons.add_photo_alternate_outlined),label:'New'),NavigationDestination(icon:Icon(Icons.tune),label:'Process'),NavigationDestination(icon:Icon(Icons.folder_outlined),label:'Projects')]),body:SafeArea(child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:760),child:ListView(padding:const EdgeInsets.all(20),children:[
      Text(status),if(busy)LinearProgressIndicator(value:progress==0?null:progress),
```

## The fix

Add a `VersionIndicator` widget that loads `PackageInfo.fromPlatform()` and renders `"${info.appName} ${info.version} (${info.buildNumber})"` with tabular figures in a subdued caption style at the bottom of the studio list (including on the `Projects` tab). Imitate `lib/main.dart`.

```dart
// target
class VersionIndicator extends StatefulWidget {
  const VersionIndicator({super.key});

  @override
  State<VersionIndicator> createState() => _VersionIndicatorState();
}

class _VersionIndicatorState extends State<VersionIndicator> {
  String? _label;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final info = await PackageInfo.fromPlatform();
    if (!mounted) return;
    setState(() {
      _label = '${info.appName} ${info.version} (${info.buildNumber})';
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_label == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Text(
        _label!,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
```

## Steps

1. Add `package_info_plus: ^8.3.0` under `dependencies` in `pubspec.yaml`.
2. In `lib/main.dart`, import `package:package_info_plus/package_info_plus.dart` and add `VersionIndicator` as shown in "The fix".
3. In `_StudioState.build` in `lib/main.dart`, append `const VersionIndicator()` as the trailing child of the `ListView`.

## Check it

`dart analyze` exits clean.
`grep -c "VersionIndicator" lib/main.dart` -> 3
`grep -c "buildNumber" lib/main.dart` -> 1

## Don't touch

- `lib/native/engine.dart`, `lib/lens_profile.dart`, and `lib/raw_formats.dart` (native engine and helper files are out of scope).
- No new dependencies unless declared in the header.
- No refactors, renames, or cleanups beyond the fix.

## STOP if

- The code at any location in "Where" doesn't match the quoted excerpt (the codebase moved on since this plan was written).
- The fix seems to require touching something in "Don't touch".
- A check fails twice.

## When you're done

Users can now see the app name, version number, and build number displayed quietly at the bottom of the studio view. Open `lib/main.dart` to see `VersionIndicator` and where it is placed.
