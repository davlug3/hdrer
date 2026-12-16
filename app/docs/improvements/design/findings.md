**1. Show what's new after an update**

after an update, users open the app and nothing tells them what's new. The bug you fixed and the feature they asked for go unnoticed. Show them as a list on first open after an update, and the user who reported that bug or asked for that feature knows you listened.

**Link:** https://flutterpro.design/details/md/in-app-changelog

**2. Don't let the system navigation bar cover the bottom of scrollable lists**

the last item of scrollable lists gets obscured by the system navigation bar. Leave space as tall as that bar at the end of the list so the last item has a breathing room against the bar.

**Link:** https://flutterpro.design/details/md/safe-area-replacement

**3. Match text selection to your app's colors**

`MaterialApp` applies default tinted colors for text selection in inputs. Match them to your brand colors instead.

**Link:** https://flutterpro.design/details/md/selection-color

**4. Add haptic feedback to key moments**

the app feels flat when taps and results happen in silence. A subtle haptic vibration on a tab switch, a successful submit or an error makes the app feel responsive in the hand.

**Link:** https://flutterpro.design/details/md/haptic-feedback

**5. Dismiss the keyboard when the user scrolls**

the user finishes typing and scrolls to see the rest, but the keyboard stays covering half the screen. Scrolling means they're done with the field, so close it for them.

**Link:** https://flutterpro.design/details/md/dismiss-keyboard-on-scroll

**6. Scroll to top when the current bottom nav item is tapped again**

tapping the bottom nav bar item you're already on should scroll that page to the top. It's muscle memory for native app users, so they'll expect it from your apps too.

**Link:** https://flutterpro.design/details/md/bottom-nav-reselect

**7. Show the app version in settings**

when a user reports a bug, the first question is which version they're on, and the app has no place to answer it.

**Link:** https://flutterpro.design/details/md/show-app-version

**8. Unfocus the text field before opening a modal**

opening a modal while a text field is focused brings the keyboard back when the modal closes, even though the user was done typing. Unfocus before opening and it stays away.

**Link:** https://flutterpro.design/details/md/unfocus-before-modal

**9. Show a friendly view when a widget breaks**

when a widget fails to build, users see an empty grey box in release. Show a friendly "Something went wrong" in the app's own colors instead.

**Link:** https://flutterpro.design/details/md/friendly-error-view
