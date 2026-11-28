<div align="center">

# FLEXing

**Open FLEX in any app. Edit what's on screen. Keep it that way.**

[![Release](https://img.shields.io/github/v/release/DrAhmedHesham/FLEXing?style=flat-square&color=4c1)](https://github.com/DrAhmedHesham/FLEXing/releases/latest)
![iOS](https://img.shields.io/badge/iOS-15%2B-black?style=flat-square&logo=apple)
![Rootless](https://img.shields.io/badge/jailbreak-rootless-blue?style=flat-square)
![Tested](https://img.shields.io/badge/tested-iOS%2016.5-success?style=flat-square)
![Theos](https://img.shields.io/badge/built%20with-Theos-orange?style=flat-square)
![License](https://img.shields.io/badge/license-BSD-lightgrey?style=flat-square)

</div>

---

FLEXing loads the [FLEX](https://github.com/FLEXTool/FLEX) explorer into every app on your device and gives you a gesture to bring it up. This fork of [PoomSmart/FLEXing](https://github.com/PoomSmart/FLEXing), originally by Tanner Bennett, is tuned for poking at real apps, React Native ones especially. You can change any text you see without digging through the object explorer, and the change stays after the app restarts.

## Highlights

- **Four-finger hold.** Hold four fingers on the screen for half a second and FLEX opens.
- **Edit button.** Select any text, tap **edit** in the toolbar, type, and hit Set.
- **Tap goes to the text.** In select mode, a tap lands on the text under your finger, not on the invisible containers piled on top of it.
- **Remembered edits.** Pin an edit to a spot or to a string, and it's applied again every time the app launches.
- **React Native aware.** Works on `RCTTextView` (Paper) and `RCTParagraphComponentView` (Fabric), as well as plain UIKit.

## What's different in this fork

Compared to [upstream](https://github.com/PoomSmart/FLEXing), this fork changes how FLEX opens and adds a way to edit text from FLEX:

| | Upstream FLEXing | This fork |
| --- | --- | --- |
| Gesture | 3-finger long press | 4-finger long press |
| Status bar | Long press opens FLEX | Removed, so no accidental opens |
| Editing text | Find the view in the object explorer, then its `text` property | **edit** button in the toolbar, one tap |
| React Native text | Can't be edited (the next render overwrites it) | Edited through an overlay that survives re-renders |
| Selecting a view | Deepest view under the tap, often a transparent container | Top-most view that shows text |
| After relaunch | Every change is lost | Edits can be remembered per spot or per string |
| Toolbar | 5 items | 6 items (adds **edit** after **move**) |

FLEX itself (the `libflex/FLEX` submodule) is untouched. All of the above lives in FLEXing's own hooks, so FLEX can still be updated on its own.

## Install

Grab the latest `.deb` from [**Releases**](https://github.com/DrAhmedHesham/FLEXing/releases/latest) and open it in Sileo or Zebra, or run:

```sh
dpkg -i com.pantsthief.flexing_1.5.2_iphoneos-arm64.deb
```

The package already includes `libFLEX.dylib`, so you don't need anything else. If you have another FLEX activator installed (FLEXall, FLEXible, and so on), remove it first.

## Using it

1. Hold **four fingers** on the screen to open FLEX.
2. Tap **select**, then tap the text you want to change.
3. Tap **edit** and type the new value.
4. Choose how long the edit should last:

| Option | Lasts | Good for |
| --- | --- | --- |
| **Set (until app closes)** | This session | Quick screenshots and layout checks |
| **Remember Here** | Every launch | A spot whose value changes, like a balance |
| **Remember Wherever "…" Appears** | Every launch | Replacing one exact string throughout the app |
| **Restore Original** | | Undoing an edit and deleting its rule |
| **Forget All Remembered Edits** | | Starting fresh in the current app |

The small text under the dialog's title tells you what's active on that view: remembered in this spot, remembered for this text, or edited until the app closes.

> [!NOTE]
> Edits are purely visual. They change what your device draws, not what the app stores or sends.

## Under the hood

<details>
<summary><b>How React Native text is edited</b></summary>

<br>

React Native text views draw from data owned by JS, so setting text on the view gets wiped on the next render. FLEXing wraps the class's `-drawRect:` so the original stops drawing, then places a `UILabel` on top with the first character's attributes (font, colour, kerning, paragraph style).

These views hug their content, and their frame comes from Yoga. So the overlay grows past the view's bounds, in a direction based on where the box sits in its nearest wider ancestor: centred, pinned right or pinned left. A centred balance grows from the middle, and a right-aligned price grows to the left. The font only shrinks if the text would run off screen.

UIKit text (`UILabel`, `UITextField`, `UITextView`, `UIButton`) is simpler: the new string is set directly, using the existing attributes.

</details>

<details>
<summary><b>How remembered edits are matched</b></summary>

<br>

Rules are saved per app in that app's own container at `Library/Preferences/com.pantsthief.flexing.edits.plist` (an `NSUserDefaults` suite). That location needs no extra entitlements, and deleting the app deletes its rules.

- **Spot rules** key a view by its path to the window. Each level is `ClassName[index among same-class siblings]`, or `#testID` when a view has an `accessibilityIdentifier`. UIKit's own layers (`UI*` and `_UI*`) are ignored when comparing, because react-native-screens briefly wraps screens in a `_UIParallaxDimmingView` during launch and the key would never match otherwise.
- **String rules** match the exact text the app tries to show.
- React Native text is evaluated on every draw, and rechecked after `didMoveToWindow`, `layoutSubviews` and `setCenter:`. That's how a spot can start matching once the layout settles, even if the text never redraws.
- `UILabel`s are covered by `setText:`, `setAttributedText:` and `didMoveToWindow` hooks, which do nothing in apps with no rules.

Remembering is offered for React Native text and `UILabel`. Buttons and text fields only get Set.

</details>

<details>
<summary><b>How the toolbar and selection are changed</b></summary>

<br>

- FLEX caps the toolbar at five items: `-[FLEXExplorerToolbar setToolbarItems:]` trims anything past that. FLEX itself isn't modified, so the **edit** button is added from FLEXing by writing the `_toolbarItems` ivar directly and adding the button view by hand.
- By default, FLEX selects the deepest view in the last branch under the tap. On React Native screens that's almost always a transparent full-screen `RCTView`. `-viewForSelectionAtPoint:` is hooked to pick the top-most view that shows text, and button title labels and text-field internals map back to their control. Swiping the description bar still steps through every layer.
- Status bar activation is gone completely. That covers the legacy `UIStatusBarWindow` hook and the iOS 13+ path, where SpringBoard catches the press on `SBMainDisplaySceneLayoutStatusBarView` and forwards it to the app through `UIStatusBarManager`.

</details>

The editing code lives in [`Editing.xm`](Editing.xm). `Tweak.xm` starts it from its `%ctor` once libFLEX is loaded.

## Building from source

You'll need [Theos](https://theos.dev) and an iOS SDK in `$THEOS/sdks`. The Makefile targets rootless, `arm64` and `arm64e`, with iOS 15.0 as the minimum.

```sh
git clone --recursive https://github.com/DrAhmedHesham/FLEXing.git
cd FLEXing
make package FINALPACKAGE=1
```

To install straight to a device over USB:

```sh
iproxy 2222 22 &
make install THEOS_DEVICE_IP=localhost THEOS_DEVICE_PORT=2222 THEOS_DEVICE_USER=root
```

The package installs `FLEXing.dylib` and `libFLEX.dylib` (built from the `libflex/FLEX` submodule) into `/var/jb/Library/MobileSubstrate/DynamicLibraries`. FLEX deliberately isn't loaded in Snapchat, a check carried over from upstream.

## Compatibility

| | |
| --- | --- |
| Jailbreak | Rootless (`/var/jb`) |
| Tested on | iOS 16.5, iPhone 14 Pro Max |
| Minimum | iOS 15.0 |
| Architectures | arm64, arm64e |

## Credits

- [**Tanner Bennett**](https://github.com/NSExceptional), author of FLEXing and FLEX
- [**PoomSmart**](https://github.com/PoomSmart), who maintains the rootless version this fork is based on
- [**DGh0st/FLEXall**](https://github.com/DGh0st/FLEXall), for the original iOS 13 status bar approach

## License

BSD, same as upstream FLEXing and FLEX. See [`Licenses`](Licenses).
