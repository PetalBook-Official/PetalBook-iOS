# Navigation

[简体中文](shell-navigation.zh-CN.md)

**There is one set of navigation at any time.** In a window narrower than 768 pt it is the system's bar at the bottom;
on a closed iPhone Duo it is the system's bar at the side, under the clock, and the page keeps clear of that strip;
from 768 pt it is the web's own sidebar, and the app adds nothing. The window has one web view, which is replaced only
when an [update of the interface](interface-updates.md) does not start,
so an open page and unsaved text stay when the window changes its size.

Made against Core's branch `ui/bottom-bar` (`1ae9daf7`), unchanged. It is not in Core's `main` yet; with a version
without it, no bar is shown.

## Who does what

| | |
|---|---|
| The web decides | whether the bar shows, which entry is selected, how many are unread, whether something can be made; what each entry opens, and its place |
| The app | draws the system's bar, reports every press, tells the web how much is covered at the bottom and whether the bar is at the side, leaves out the bar on a page that has no room for it, and gives way to the keyboard. At the side the bar covers nothing at the bottom, and gives way only to a keyboard that covers it |
| The keyboard | Before it moves the app sends `keyboard {height, duration, curve, began}`: how much of the web view it will cover, in CSS pixels, 0 when it goes and for one that floats or is only the strip of a keyboard on the desk; milliseconds; the four numbers of a CSS `cubic-bezier`; and when the system announced it, in milliseconds since 1970, as the page hears of it a little later and the keyboard does not wait. Once for each height it comes to rest at, so also for a row of candidates and after a turn. Who starts to listen while it is up hears it at once, with a duration of 0 and no `began`. During a turn the system says for some milliseconds that it is gone: that is not passed on. The keyboard's own curve is a spring; the numbers `0.3, 0.54, 0.09, 0.99` are the nearest to it, at most 2.6 % away (`KeyboardMove.bezier`) |
| The page while the keyboard comes | The system moves the whole page up to show the cursor. Where the page says that it does that itself (`data-page-still` on `<html>`), the app keeps it in its place as long as the keyboard is there: moved and taken back, the buttons at the top were seen to jump by 38 points and to slide back for 0.2 s |
| A swipe back with something open over the page | The web says whether something is open that back closes (`nav.layers`). While it is, the app turns WebKit's own swipes off, forward too (only their recognizers, so that WebKit still pictures the page that is left), and watches the edge that reading starts at itself: a swipe that is let go sends `nav.back` once, with a number that goes up by one each time and when the finger came down, one that is given up sends nothing, and the page does not move under the finger. The web closes the topmost layer, unless the touch that began the swipe closed one already. VoiceOver's scrub and Command-[ send the same. With nothing open, or with an interface that never says it, the swipes are WebKit's, except on a first page (below). That holds at every width of a touch screen |
| Under a page that is swiped back | WebKit's picture of the page before. It has none to show where that page was scrolled to another place than the one on the screen, since the web puts scrolling back itself (`history.scrollRestoration`), where the window had another size then (turned, resized, a Duo opened), or once its pictures take more than 50 MB. It then shows plain white; the app gives that ground the page's own color, so that nothing white comes up in the dark (`SwipeGround`). The same ground covers the picture of an entry that showed a secret once (`private` of `nav.page`), from then on; if it cannot be covered the swipe is given up. While such an entry is on the screen, a plain view also covers the page as the app goes to the background, so that the secret is not in the system's picture of the app |
| A first page | Home, Activity, Me and the settings' own list take no swipe back: the web says so (`first`, in every `nav.page` of such an entry), and the app turns WebKit's swipe from that edge off. What is open over such a page is still closed by a swipe. The arrow of the settings, Command-[ and VoiceOver's scrub go back as before |
| A question the page asks with `alert`, `confirm` or `prompt` | The app shows it in the system's dialog, over whatever is open, with its own words on the buttons and without an address. Only the page itself may ask, no frame and no other origin: they get a cancel. A cancel is also the answer when the dialog goes without a press: the page is replaced, its process ends, what lies under the dialog closes. The page stands still until it is answered, so if the window is turned meanwhile, the page behind is blank until then. A file that has arrived meanwhile is offered afterwards, and several files one after another |
| The bar as a page opens or goes back | The web says how the page moves (`nav.page` with `how`, `began`, `ms`, `curve`), and right after it whether the bar shows. The bar goes or comes sideways with its page, in the same time with the same curve, from where the page is by then: the whole width when its page is on top, else a third, cut off where the other page covers it; 320 ms and `[.32, .72, 0, 1]` where the web does not say them. A bar that changes for another reason comes from below in 320 ms and goes in 250 ms with the curve of a sheet, or moves with the keyboard. At the side of a Duo nothing changes |
| The room of the five entries | All the same, so that New is in the middle of the screen in every language. The system would give a long title more and take it from the others (12 points at 402 wide, iOS 27.2), and nothing of the bar turns that off. So the short titles are filled with hair spaces up to the longest, and a title that is wider than its share is set smaller. VoiceOver reads the plain title. The low bar of a small iPhone on its side, with the titles beside the icons, is left to the system |
| What New offers | The web says what there is, with its texts and icons, each time (`menu.choose`), and hears which one was chosen, or none. The app shows the system's own menu beside the bar, clear of its entries, in the order given; an icon the system does not know is left out. Asked again while it is open, the menu changes and the first question is answered with none. It goes when the bar goes, the window turns or the page is replaced. Where there is no bar, or the system shows no menu within three seconds, the call fails and the web draws its own. **The keyboard of what was chosen:** WebKit brings it up for a field the page opens by itself only when the web view already has the input, which it has not before the first tap on a field. So the app gives it the input before it answers |
| The app's own words | In the web's language, which it says at every load (`language.set`): the entries' names, the buttons of a dialog, the page that could not be loaded. It is kept, so that the next start has it from the first frame. Before the first load, and for a language the app has no words in, the system's order of languages decides |
| The colors | The web says the colors of the palette that is chosen, at every load and as soon as another is chosen, in light and in dark at once (`theme.colors`: Core's `docs/design/apps.md` §7.2). The app takes ten colors in each, every one `#rrggbb`, and refuses anything else without a change. The strip at the top and the ground behind the page are `ground`; the entry that is open in the bar, the app's own buttons and whatever of it spins are `accent`, with `onAccent` on a filled button; a count is `danger` with `onDanger`. The bar's ground is the system's material and is left alone. Which of the two forms is seen is the web's `theme.set`, or the system. A change begins as soon as the web says so and takes 200 ms, easing out like the page's, and no time with Reduce Motion. The last colors are kept, and the next start draws with them from its first frame; before any were ever told the app has those of the default palette. The system's launch screen before that frame is a picture in the app and cannot follow: it and the opening after it have the brand's magenta ([`shell.md`](shell.md), "The opening"). An interface that does not say its colors is followed as before, by the ground of its page |

The names, order and icons of the five entries come from Core's `navEntries.json`, one list for the web and the apps.
Search and New open something over the page and are no place to be at, so the selection stays.

## What differs from `shell.md`

Decided by the project's owner after seeing it on devices; `shell.md` has to follow:

- **No native top bar.** With the web's top bar and the formatting row it made three rows, with the title twice. The
  back button is to come from the web's top bar ([request 25](core-requests.md)). **Until then the only way back on a
  phone is the swipe from the left edge**, or Command-[.
- **No native sidebar on a wide iPad.** The web's sidebar has the spaces, folders and tags; another one is a second set.

One web view per entry was tried and dropped: four took about 530 MB on the simulator, and after a change of account the
other entries still showed the pages of the person before.

## Results

| Check | Result | Device |
|---|---|---|
| The five entries; Home keeps its open page and a second press goes to the first; still at Me after the settings | Works | iPhone 18 Pro Max, iOS 27.2.1; iPhone 17e, 18 Pro and 18 Pro Max simulators, iOS 27.2 |
| The bar gives way to the keyboard, settings, search and quick note, and comes back | Works | The same |
| Landscape: only the web's sidebar | Works | iPad Pro 11-inch, iPadOS 27.2.1 |
| Window becomes narrow (375 pt): the bar appears, the page and the text just typed stay | Works | The same, with Windowed Apps, by turning it. By dragging with the build before the last changes |
| The place in the page after a change of size | **Fails**: back at the top | The same |
| Dark; the bar in Chinese | Works | iPhone 17e simulator, iOS 27.2 |
| New: the system's menu, clear of the bar; closed without a choice; the quick note with its keyboard, also as the first thing after a start | Works, light and dark | iPhone 18 Pro (upright), iPhone SE (upright and on its side), closed iPhone Duo (upright and on its side) and a small window of an iPad Pro 11-inch, simulators, iOS 27.3. A real device: **not tested** |
| Larger text | **No effect**, on the web or the bar | The same |
| iPad: full width in portrait with this build; light; the smallest and largest | **Not tested** | |
| Closed iPhone Duo: the bar at the side, upright and on its side; the page never under the clock or the camera, also while it turns, opens, closes or comes back from the background | Works | iPhone Duo simulator, iOS 27.2 |
| iPhone Duo, a real one | **Not tested** | |
| An iPhone on its side | **Not tested** | |
| The swipe from the left edge with a finger | **Not tested** | |
| The swipe back over what is open, by hand: Search opened from the bar over Me, and a filter over Search | One layer for each swipe, never two. 21 of 24 swipes were taken at the first try; one that was not had a gap of 340 ms in its touches, and the system's recognizer gave up | iPhone 18 Pro simulator, iOS 27.2, with a Core that says `nav.layers` |
| The same by UI test (`BackUITests`): a touch that closes a menu, a given up drag, a finger that rested on text, the keyboard up, after the page's process ended, scrolling at the edge; the page left from Search is pictured under the next swipe | Works. XCTest's finger has no mark that it came from the edge of the screen, without which no edge recognizer begins, so these tests are skipped unless `TEST_RUNNER_PB_EDGE_TOUCH=1` is set before `xcodebuild test`: a Debug build then adds the mark (`DebugEdgeTouch.swift`) | iPhone 18 Pro simulator, iOS 27.3 |
| The same: menu, filter, Search and a dialog on a wide screen; the strip of a closed Duo | Works, with the same mark | iPad Pro 11-inch (M5) and iPhone Duo simulators, iOS 27.3 |
| Each dialog and menu of a page, Search, Home and Me, one after the other | One swipe closes one, and the page stays. The system's own menu of a choice and its calendar close, and the same swipe goes back a page too | iPhone 18 Pro simulator, iOS 27.3, with the same mark |
| A swipe back with nothing open that is slow as the finger leaves | WebKit gives it up below about 2000 points a second, however far it went. Whether a real finger meets this is **not tested** | iPhone 18 Pro simulator, iOS 27.3 |
| All of it with a finger; an open Duo | **Not tested** | |
| A layer opened while WebKit's own swipe is under way | **Not tested** | |
| Right-to-left: the right edge | **Not tested** | |
| VoiceOver's scrub and Command-[ with something open | **Not tested** | |
| Split View (half, third); floating keyboard; hardware keyboard | **Not tested** | |
| VoiceOver reads each button; Reduce Motion | **Not tested** | |

## Known faults

- The scroll position is lost when a window changes its width (request 27).
- The system's text size changes nothing: the web does not follow it (request 29).
- In a window 375 pt wide the label "Notifications" was cut off; the entry is called "Activity" now.
- **The text vanishes when the keyboard opens.** Core's `ui/bottom-bar` is still without `fix/phone-editor`
  ([request 26](core-requests.md)).
- At Me, a window that becomes wide goes to Home (request 27).
- Dark or Light chosen in the web does not reach the bar, as Core does not tell the app yet (request 29). Following the
  system works.
- Most iPhones on their side are wider than 768 pt, so by the rule above they show the web's sidebar, without a bar.
- On an iPad, a swipe with two fingers on a trackpad does not close what is open over the page: the app's own edge swipe
  takes only touches, and WebKit's swipes, which take a trackpad too, are off meanwhile. This is read from the
  recognizers; it is still to be tried on a device with a trackpad.

## Pictures

Recordings on the iPhone: [the entries](navigation/entries.mp4), [the keyboard](navigation/keyboard.mp4) (the empty page is
the known fault with the keyboard). Neither shows going back, and there is no picture yet of an iPad in portrait
or an iPhone on its side.

| Home | A page | Me | Dark, the bar in Chinese |
|---|---|---|---|
| ![Home](navigation/home.png) | ![A page](navigation/page.png) | ![Me](navigation/me.png) | ![Dark](navigation/dark.png) |

| iPad, landscape | iPad, narrow window |
|---|---|
| ![Landscape](navigation/ipad-wide.png) | ![Narrow window](navigation/ipad-narrow.png) |

| New, light | New, dark | Beside the bar of a closed iPhone Duo | A small window of an iPad |
|---|---|---|---|
| ![New, light](navigation/new.png) | ![New, dark](navigation/new-dark.png) | ![New, iPhone Duo](navigation/new-duo.png) | ![New, iPad](navigation/new-ipad.png) |

A small iPhone on its side: ![New, on its side](navigation/new-landscape.png)

### The colors

On the simulators, iOS 27.3, with the interface of Core `9bae1fe5`: `ThemeUITests` chooses Default, Nord and Gruvbox, each in
light and in dark, and starts the app again. [A recording on the iPhone](colors/colors.mp4).

| Light: Default, Nord, Gruvbox | Dark |
|---|---|
| ![Light](colors/iphone-light.jpg) | ![Dark](colors/iphone-dark.jpg) |

| Started again with Gruvbox in dark: the first frame, and the page | iPad: Nord, Gruvbox in dark, and without the dialog |
|---|---|
| ![Started again](colors/iphone-started.jpg) | ![iPad](colors/ipad.jpg) |

From light to dark, frame by frame at 60 a second: the page begins three frames after it has told the app. The grounds
change with it over the 200 ms; the bar's material and the shade at the top are the system's, and are dark at once.

![From light to dark](colors/change.jpg)
