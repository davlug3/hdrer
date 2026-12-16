# Fix: Scroll to top when tapping the active bottom navigation tab again

> Follow the steps in order. Run every check. If anything in "STOP if"
> happens, stop and report instead of improvising.

- **Link**: https://flutterpro.design/details/md/bottom-nav-reselect
- **Needs new dependency**: none

## Why

Tapping the bottom navigation bar item you are already on should scroll that page to the top. It is familiar behavior for mobile users and makes returning to the top of long project or form lists effortless.

## Where

```dart
// lib/main.dart:24-36 — current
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
```

```dart
// lib/main.dart:183-184 — current
      bottomNavigationBar:NavigationBar(selectedIndex:tab,onDestinationSelected:busy?null:(n)=>setState(()=>tab=n),destinations:const [NavigationDestination(icon:Icon(Icons.add_photo_alternate_outlined),label:'New'),NavigationDestination(icon:Icon(Icons.tune),label:'Process'),NavigationDestination(icon:Icon(Icons.folder_outlined),label:'Projects')]),
      body:SafeArea(child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:760),child:ListView(padding:const EdgeInsets.all(20),children:[
```

## The fix

Attach a `ScrollController` to the `ListView` in `_StudioState`, dispose it in `dispose()`, and when `NavigationBar.onDestinationSelected` receives the currently selected `tab` index with `controller.hasClients && controller.offset > 0`, animate smoothly to offset `0`. Imitate `lib/main.dart`.

```dart
// target
  final scrollController = ScrollController();

  @override
  void dispose() {
    scrollController.dispose();
    focal.dispose();
    lens.dispose();
    super.dispose();
  }
```

```dart
// target navigation handler
        onDestinationSelected: busy
            ? null
            : (n) {
                if (n == tab) {
                  if (scrollController.hasClients && scrollController.offset > 0) {
                    scrollController.animateTo(
                      0,
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOutCubic,
                    );
                  }
                  return;
                }
                setState(() => tab = n);
              },
```

## Steps

1. In `_StudioState` in `lib/main.dart`, add `final scrollController = ScrollController();` and dispose it in `dispose()`.
2. In `_StudioState.build` in `lib/main.dart`, pass `controller: scrollController` to `ListView`.
3. In `NavigationBar.onDestinationSelected` in `lib/main.dart`, handle reselecting the active tab (`n == tab`) by animating `scrollController` to `0` when scrolled down.

## Check it

`dart analyze` exits clean.
`grep -c "scrollController" lib/main.dart` -> 5

## Don't touch

- `lib/native/engine.dart`, `lib/lens_profile.dart`, and `lib/raw_formats.dart` (native engine and helper files are out of scope).
- No new dependencies unless declared in the header.
- No refactors, renames, or cleanups beyond the fix.

## STOP if

- The code at any location in "Where" doesn't match the quoted excerpt (the codebase moved on since this plan was written).
- The fix seems to require touching something in "Don't touch".
- A check fails twice.

## When you're done

Tapping the already-selected tab in the bottom navigation bar now scrolls the view smoothly back to the top when scrolled down. Open `lib/main.dart` to see the controller and `NavigationBar` handler.
