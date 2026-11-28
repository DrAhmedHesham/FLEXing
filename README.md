# FLEXing

FLEXing is a small tweak that loads the [FLEX](https://github.com/FLEXTool/FLEX) explorer into every app and gives you a gesture to open it.

This is my fork of [PoomSmart/FLEXing](https://github.com/PoomSmart/FLEXing) (originally by Tanner Bennett). I use FLEX a lot on React Native apps, and a few things kept getting in the way, so I changed them. Everything below was built and tested on a rootless jailbreak, iOS 16.5, iPhone 14 Pro Max.

## What's different in this fork

### Opening FLEX

- **4-finger long press** (0.5s) instead of 3. Three fingers kept colliding with other gestures.
- **No status bar trigger.** Both the legacy `UIStatusBarWindow` hook and the iOS 13+ path (where SpringBoard catches the long press on `SBMainDisplaySceneLayoutStatusBarView` and forwards it to the app through `UIStatusBarManager`) are gone. I was opening FLEX by accident far too often.

### Edit button

There's a new **edit** button in the FLEX toolbar, right after **move**. Select a view, tap edit, and you get a text box pre-filled with whatever that view is showing. Change it and hit Set, and the screen updates right away. No more digging through the object explorer for a `text` property.

How it applies the change depends on what you selected:

- **UIKit** (`UILabel`, `UITextField`, `UITextView`, `UIButton`): the text is set directly. The new string keeps the attributes of the first character, so font, colour and kerning carry over.
- **React Native** (`RCTTextView` on Paper, `RCTParagraphComponentView` on Fabric): these draw their text from data owned by JS, so setting anything on the view is pointless because the next render wipes it. Instead, FLEXing wraps the class's `-drawRect:` so the original text stops drawing, and lays a `UILabel` on top with the same attributes.

React Native text boxes usually hug their content, and their frame comes from Yoga, which we can't change from native code. So the overlay grows past the view's bounds instead. To pick the direction, it looks at where the box sits inside the nearest wider ancestor: centred, pinned right or pinned left. A centred balance grows from the middle, and a right-aligned price in a list grows to the left, roughly what the app would do itself. It only shrinks the font if the text would run off the screen.

If FLEX selects a container, edit finds the first view inside it that has text. Selecting the overlay later edits the original view again.

The toolbar tops out at 5 items in FLEX (`-[FLEXExplorerToolbar setToolbarItems:]` trims anything past that). FLEX itself isn't modified, so the 6th button is added from FLEXing by writing the `_toolbarItems` ivar directly and adding the button view by hand.

### Tap selects the text

In select mode, FLEX normally picks the deepest view in the last branch under your finger. On React Native screens that's almost always a transparent, full-screen `RCTView` from the navigator or a gesture wrapper, and you'd have to swipe through the stack to reach the label. FLEXing now hooks `-viewForSelectionAtPoint:` to pick the top-most view under the tap that actually shows text. It maps button title labels and text field internals back to their control. Swiping on the description bar still steps through every layer if you want a container.

### Remembered edits

The edit dialog has a few options:

| Option | What it does |
| --- | --- |
| **Set (until app closes)** | Lives in memory only. Gone on relaunch. |
| **Remember Here** | Keeps your text in that spot whatever the app puts there, even when the real value changes. |
| **Remember Wherever "…" Appears** | Swaps that exact string anywhere in the app. Once the real value changes, it stops matching. |
| **Restore Original** | Undoes the edit and deletes any rule that matches this view. |
| **Forget All Remembered Edits (N)** | Clears every rule for the current app. |

Rules are stored per app in the app's own container, at `Library/Preferences/com.pantsthief.flexing.edits.plist` (an `NSUserDefaults` suite). Sandboxed apps can write there without any special entitlements, and deleting the app deletes its rules.

A few implementation details, in case you're poking at the code:

- **Spot keys** are built from the view's path up to the window: `ClassName[index among same-class siblings]` at each level, or `#testID` if a view sets `accessibilityIdentifier`. UIKit's own layers (`UI*` and `_UI*`) are ignored when comparing. During launch, react-native-screens briefly wraps the screen in a `_UIParallaxDimmingView`, and without this the key never matched on relaunch.
- **React Native text** is checked on every draw by the same `-drawRect:` wrapper, so edits stay applied when prices refresh or a screen re-renders. The text views also get rechecked after `didMoveToWindow`, `layoutSubviews` and `setCenter:`, because a spot can start matching after the layout settles without the text redrawing.
- **UILabels** are covered by hooks on `setText:`, `setAttributedText:` and `didMoveToWindow`. All three do nothing unless the current app has at least one rule.

Remembering is offered for React Native text and `UILabel`. Buttons and text fields only get Set.

Everything is cosmetic. It changes what your phone draws, not what the app stores or sends, so the real value is still the real value everywhere else.

The editing code lives in [`Editing.xm`](Editing.xm). It's started from `%ctor` in `Tweak.xm` once libFLEX is loaded.

## Building

You need [Theos](https://theos.dev) and an iOS SDK in `$THEOS/sdks`. The Makefile targets rootless, `arm64` and `arm64e`, with iOS 15.0 as the minimum.

```sh
git clone --recursive https://github.com/DrAhmedHesham/FLEXing.git
cd FLEXing
make package FINALPACKAGE=1
```

The package bundles `FLEXing.dylib` and `libFLEX.dylib` (built from the `libflex/FLEX` submodule) into `/var/jb/Library/MobileSubstrate/DynamicLibraries`.

To install straight to a phone over USB:

```sh
iproxy 2222 22 &
make install THEOS_DEVICE_IP=localhost THEOS_DEVICE_PORT=2222 THEOS_DEVICE_USER=root
```

FLEX doesn't load in Snapchat on purpose. That check is still there from upstream.

## Credits

- [Tanner Bennett](https://github.com/NSExceptional) for FLEXing and FLEX
- [PoomSmart](https://github.com/PoomSmart) for maintaining the rootless version this fork is based on
- [DGh0st/FLEXall](https://github.com/DGh0st/FLEXall) for the original iOS 13 status bar approach (removed here, but credit where it's due)

## License

BSD, same as upstream FLEXing and FLEX.
