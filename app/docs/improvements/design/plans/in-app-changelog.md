# Fix: Show what changed after an app update

> Follow the steps in order. Run every check. If anything in "STOP if"
> happens, stop and report instead of improvising.

- **Link**: https://flutterpro.design/details/md/in-app-changelog
- **Needs new dependency**: pub_semver, package_info_plus, shared_preferences (to parse semantic versions, read the installed app version, and persist the last seen version locally)

## Why

After an update, users open the app and nothing tells them what is new. The bug you fixed and the feature they asked for go unnoticed. Showing changes on first open after an update lets users see what changed and know they were heard.

## Where

```dart
// lib/main.dart:24-43 — current
class _StudioState extends State<Studio> {
  final groups=<List<String>>[];
  final focal=TextEditingController();
  final lens=TextEditingController();
  bool calibrated=false, processing=false;
  int previewRevision=0;
  int projection=-1, stack=-1, method=1, completed=0, tab=0;
  String? root;
  List<String> projects=[];
  bool busy=false;
  double progress=0;
  String status='Import exposure brackets to start.';
  final stages=['Register photos','Calibrate response','Merge / stitch','Write master','Generate preview'];
  Future<Directory> directory() async {
    final d=Directory('${(await getApplicationDocumentsDirectory()).path}/projects');
    return d.create(recursive:true);
  }
  @override
  void initState(){super.initState(); refresh();}
```

## The fix

Add a versioned changelog map, semantic version comparison for unseen releases since `last_seen_version`, and a first-open-after-update modal dialog that records the current version upon dismissal without showing on fresh installs. Imitate `lib/main.dart`.

```dart
// target
class _StudioChangelog {
  static const Map<String, List<String>> entries = {
    '0.1.0': [
      'Added grouped HDR, rotational panoramas, SDR stacks, and experimental LibRaw import.',
      'Added stage progress, cancellation, project reopening, and confirmed stage resets.',
    ],
  };

  static List<String> unseenChanges({
    required String lastSeen,
    required String current,
  }) {
    final lastSeenVersion = Version.parse(lastSeen);
    final currentVersion = Version.parse(current);
    final unseen = <String>[];
    for (final item in entries.entries) {
      final entryVersion = Version.parse(item.key);
      if (entryVersion > lastSeenVersion && entryVersion <= currentVersion) {
        unseen.addAll(item.value);
      }
    }
    return unseen;
  }
}
```

## Steps

1. Add `package_info_plus: ^8.3.0`, `pub_semver: ^2.1.5`, and `shared_preferences: ^2.5.3` under `dependencies` in `pubspec.yaml`.
2. In `lib/main.dart`, import `package:package_info_plus/package_info_plus.dart`, `package:pub_semver/pub_semver.dart`, and `package:shared_preferences/shared_preferences.dart`, and add `_StudioChangelog.unseenChanges` as shown in "The fix".
3. In `_StudioState.initState()` in `lib/main.dart`, call `_checkChangelogAfterInit()` after `refresh()` to compare `last_seen_version` from `SharedPreferences` against `PackageInfo.fromPlatform().version` (storing `current` on first install without showing a dialog, and showing an `AlertDialog` with unseen bullet items that writes `current` to `last_seen_version` when dismissed).

## Check it

`dart analyze` exits clean.
`grep -c "_StudioChangelog" lib/main.dart` -> 2
`grep -c "last_seen_version" lib/main.dart` -> 3

## Don't touch

- `lib/native/engine.dart`, `lib/lens_profile.dart`, and `lib/raw_formats.dart` (native engine and format/profile helpers are out of scope).
- No new dependencies unless declared in the header.
- No refactors, renames, or cleanups beyond the fix.

## STOP if

- The code at any location in "Where" doesn't match the quoted excerpt (the codebase moved on since this plan was written).
- The fix seems to require touching something in "Don't touch".
- A check fails twice.

## When you're done

When the app updates to a newer version, users see a changelog dialog listing what changed since the version they last opened. Once dismissed, that version is marked seen so it does not repeat. Open `lib/main.dart` to see the changelog check.
