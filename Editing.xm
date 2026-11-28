//
//  Editing.xm
//  FLEXing
//
//  Adds an "edit" button to the FLEX toolbar. With a view selected,
//  tapping it opens a text box pre-filled with that view's text and
//  applies the new text immediately.
//
//  - UIKit text (UILabel, UITextField, UITextView, UIButton) is changed directly.
//  - React Native text draws itself from JS-owned data, so instead its own
//    drawing is suppressed and a matching UILabel is laid on top.
//
//  "Set" lasts until the app is closed. "Remember" saves a rule in the
//  app's own container (Library/Preferences/com.pantsthief.flexing.edits.plist)
//  that is applied again on every launch:
//    - Remember Here: this spot on screen, whatever value the app puts there
//    - Remember Text: wherever this exact text appears in the app
//  Remembering works for React Native text and UILabels.
//

#import "Interfaces.h"
#import <objc/runtime.h>

@interface FLEXExplorerToolbarItem : UIButton
+ (instancetype)itemWithTitle:(NSString *)title image:(UIImage *)image;
@end

@interface FLEXExplorerToolbar : UIView
@property (nonatomic, copy) NSArray<FLEXExplorerToolbarItem *> *toolbarItems;
@property (nonatomic, readonly) FLEXExplorerToolbarItem *moveItem;
@end

@interface FLEXExplorerViewController : UIViewController
@property (nonatomic, readonly) FLEXExplorerToolbar *explorerToolbar;
- (void)updateButtonStates;
@end

@interface FLEXExplorerViewController (FLEXing)
- (void)flexing_editButtonTapped:(id)sender;
- (NSArray<UIView *> *)recursiveSubviewsAtPoint:(CGPoint)point inView:(UIView *)view skipHiddenViews:(BOOL)skipHidden;
@end

static const void *kEditItemKey = &kEditItemKey;           // explorer VC -> edit button
static const void *kOverlayKey = &kOverlayKey;             // RN text view -> overlay label
static const void *kOverlayOwnerKey = &kOverlayOwnerKey;   // overlay label -> RN text view
static const void *kOriginalTextKey = &kOriginalTextKey;   // UIKit view -> original attributed text
static const void *kManualTextKey = &kManualTextKey;       // RN text view -> text from "Set" (this launch only)

#pragma mark - Text discovery

static BOOL FLXIsReactNativeText(UIView *view) {
    NSString *name = NSStringFromClass(view.class);
    return [name hasPrefix:@"RCT"] && ([name containsString:@"Paragraph"] || [name containsString:@"Text"]) &&
        ![name containsString:@"Input"] && ![name containsString:@"TextField"];
}

static BOOL FLXIsUIKitText(UIView *view) {
    return [view isKindOfClass:UILabel.class] || [view isKindOfClass:UITextField.class] ||
        [view isKindOfClass:UITextView.class] || [view isKindOfClass:UIButton.class];
}

/// The current text of a view as an attributed string, or nil if it has none
static NSAttributedString *FLXAttributedTextOf(UIView *view) {
    NSAttributedString *text = nil;

    if ([view isKindOfClass:UILabel.class]) {
        text = ((UILabel *)view).attributedText;
    } else if ([view isKindOfClass:UITextField.class]) {
        text = ((UITextField *)view).attributedText;
    } else if ([view isKindOfClass:UITextView.class]) {
        text = ((UITextView *)view).attributedText;
    } else if ([view isKindOfClass:UIButton.class]) {
        UIButton *button = (UIButton *)view;
        text = button.currentAttributedTitle;
        if (!text.length && button.currentTitle.length) {
            text = [[NSAttributedString alloc] initWithString:button.currentTitle attributes:@{
                NSFontAttributeName: button.titleLabel.font ?: [UIFont systemFontOfSize:17],
                NSForegroundColorAttributeName: button.currentTitleColor ?: UIColor.labelColor,
            }];
        }
    } else if (FLXIsReactNativeText(view)) {
        // Fabric: RCTParagraphComponentView exposes -attributedText
        if ([view respondsToSelector:@selector(attributedText)]) {
            id value = [view performSelector:@selector(attributedText)];
            if ([value isKindOfClass:NSAttributedString.class]) text = value;
        }
        // Paper: RCTTextView keeps an NSTextStorage ivar
        if (!text.length) {
            @try {
                id storage = [view valueForKey:@"_textStorage"];
                if ([storage isKindOfClass:NSAttributedString.class]) text = storage;
            } @catch (NSException *e) { }
        }
        if (!text.length && view.accessibilityLabel.length) {
            text = [[NSAttributedString alloc] initWithString:view.accessibilityLabel];
        }
    }

    return text.length ? text : nil;
}

/// Find the view whose text should be edited, starting from the selected view
static UIView *FLXTextTargetForView(UIView *view) {
    if (!view) return nil;

    // Re-selecting our own overlay edits the original RN view again
    UIView *owner = objc_getAssociatedObject(view, kOverlayOwnerKey);
    if (owner) return owner;

    // Fabric's inner text view: edit its component view instead
    if (FLXIsReactNativeText(view) && view.superview && FLXIsReactNativeText(view.superview)) {
        return view.superview;
    }

    if ((FLXIsUIKitText(view) || FLXIsReactNativeText(view)) && FLXAttributedTextOf(view)) {
        return view;
    }

    // Otherwise, the first text-bearing descendant (breadth-first, a few levels deep)
    NSMutableArray<UIView *> *queue = view.subviews.mutableCopy;
    NSInteger budget = 300;
    while (queue.count && budget-- > 0) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (candidate.hidden || objc_getAssociatedObject(candidate, kOverlayOwnerKey)) continue;
        if ((FLXIsUIKitText(candidate) || FLXIsReactNativeText(candidate)) && FLXAttributedTextOf(candidate)) {
            return candidate;
        }
        [queue addObjectsFromArray:candidate.subviews];
    }

    return nil;
}

/// If this view shows text itself, the view a tap on it should select; else nil.
/// Maps inner pieces (button title labels, text field internals, Fabric's
/// inner paragraph view) up to the control that owns the text.
static UIView *FLXSelectableTextViewFor(UIView *view) {
    BOOL isText = FLXIsUIKitText(view) || FLXIsReactNativeText(view);
    if (!isText || !FLXAttributedTextOf(view)) return nil;

    UIView *owner = objc_getAssociatedObject(view, kOverlayOwnerKey);
    if (owner) return owner;

    if (FLXIsReactNativeText(view) && FLXIsReactNativeText(view.superview)) {
        return view.superview;
    }

    if ([view isKindOfClass:UILabel.class]) {
        UIView *ancestor = view.superview;
        for (int depth = 0; ancestor && depth < 4; depth++, ancestor = ancestor.superview) {
            if ([ancestor isKindOfClass:UIButton.class] && ((UIButton *)ancestor).titleLabel == view) return ancestor;
            if ([ancestor isKindOfClass:UITextField.class] || [ancestor isKindOfClass:UITextView.class]) return ancestor;
        }
    }

    return view;
}

/// Same text, new string, keeping the styling of the first character
static NSAttributedString *FLXRestyle(NSString *newText, NSAttributedString *old) {
    NSDictionary *attrs = old.length ? [old attributesAtIndex:0 effectiveRange:NULL] : @{};
    return [[NSAttributedString alloc] initWithString:newText attributes:attrs];
}

#pragma mark - Remembered edits

static NSString * const kEditsSuite = @"com.pantsthief.flexing.edits";
static NSMutableDictionary<NSString *, NSString *> *gSpotRules = nil;  // spot key -> text
static NSMutableDictionary<NSString *, NSString *> *gTextRules = nil;  // original text -> text
static NSMutableDictionary<NSString *, NSString *> *gNormalizedSpotRules = nil; // normalized key -> text

static BOOL FLXHasRules(void) {
    return gSpotRules.count || gTextRules.count;
}

static void FLXLoadRules(void) {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kEditsSuite];
    NSDictionary *spot = [defaults dictionaryForKey:@"spot"];
    NSDictionary *text = [defaults dictionaryForKey:@"text"];
    gSpotRules = [spot isKindOfClass:NSDictionary.class] ? spot.mutableCopy : [NSMutableDictionary new];
    gTextRules = [text isKindOfClass:NSDictionary.class] ? text.mutableCopy : [NSMutableDictionary new];
    gNormalizedSpotRules = nil;
}

static void FLXSaveRules(void) {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kEditsSuite];
    [defaults setObject:gSpotRules.copy forKey:@"spot"];
    [defaults setObject:gTextRules.copy forKey:@"text"];
    gNormalizedSpotRules = nil;
}

/// A key for where this view sits on screen, stable across launches as long
/// as the screen's layout is the same. Built from each ancestor's class and
/// its index among same-class siblings, or a test ID when the app sets one.
static NSString *FLXSpotKey(UIView *view) {
    NSMutableArray<NSString *> *parts = [NSMutableArray new];
    for (UIView *v = view; v && ![v isKindOfClass:UIWindow.class]; v = v.superview) {
        if (v.accessibilityIdentifier.length) {
            [parts insertObject:[@"#" stringByAppendingString:v.accessibilityIdentifier] atIndex:0];
            break;
        }

        NSUInteger index = 0;
        for (UIView *sibling in v.superview.subviews) {
            if (sibling == v) break;
            if (sibling.class == v.class && !objc_getAssociatedObject(sibling, kOverlayOwnerKey)) index++;
        }
        [parts insertObject:[NSString stringWithFormat:@"%@[%lu]", NSStringFromClass(v.class), (unsigned long)index] atIndex:0];
    }
    return [parts componentsJoinedByString:@"/"];
}

/// The text the app itself wants to show in this view (ignoring our edits)
static NSString *FLXOriginalString(UIView *view) {
    if (FLXIsReactNativeText(view)) return FLXAttributedTextOf(view).string;
    NSAttributedString *original = objc_getAssociatedObject(view, kOriginalTextKey);
    return original ? original.string : FLXAttributedTextOf(view).string;
}

/// A remembered rule's text for this view, if any (spot rules win)
/// Spot keys compared without UIKit container layers (transition, wrapper
/// and navigation views), which come and go while screens are presented.
static NSString *FLXNormalizedSpotKey(NSString *key) {
    NSMutableArray<NSString *> *kept = [NSMutableArray new];
    for (NSString *part in [key componentsSeparatedByString:@"/"]) {
        // UIKit's own views, public (UI...) and private (_UI...)
        if ([part hasPrefix:@"UI"] || [part hasPrefix:@"_UI"]) continue;
        [kept addObject:part];
    }
    return [kept componentsJoinedByString:@"/"];
}


static void FLXRebuildNormalizedSpotRules(void) {
    gNormalizedSpotRules = [NSMutableDictionary new];
    [gSpotRules enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *text, BOOL *stop) {
        gNormalizedSpotRules[FLXNormalizedSpotKey(key)] = text;
    }];
}

/// The spot rule (raw key) matching this view, if any
static NSString *FLXMatchingSpotRuleKey(UIView *view) {
    if (!gSpotRules.count || !view.window) return nil;
    NSString *normalized = FLXNormalizedSpotKey(FLXSpotKey(view));
    for (NSString *key in gSpotRules) {
        if ([FLXNormalizedSpotKey(key) isEqualToString:normalized]) return key;
    }
    return nil;
}

static NSString *FLXRuleTextFor(UIView *view, NSString *original) {
    if (!FLXHasRules()) return nil;
    if (gSpotRules.count && view.window) {
        if (!gNormalizedSpotRules) FLXRebuildNormalizedSpotRules();
        NSString *normalized = FLXNormalizedSpotKey(FLXSpotKey(view));
        NSString *text = gNormalizedSpotRules[normalized];
        if (text) return text;
    }
    return original ? gTextRules[original] : nil;
}

#pragma mark - React Native drawing

static void FLXShowOverlay(UIView *view, NSString *newText, NSAttributedString *old);
static void FLXRemoveOverlay(UIView *view);

/// What a React Native text view should show instead of its own text, or nil
static NSString *FLXReplacementForRNView(UIView *view) {
    NSString *manual = objc_getAssociatedObject(view, kManualTextKey);
    if (manual) return manual;
    return FLXRuleTextFor(view, FLXAttributedTextOf(view).string);
}

static BOOL FLXClassDrawsItself(Class cls) {
    Method mine = class_getInstanceMethod(cls, @selector(drawRect:));
    Method base = class_getInstanceMethod(UIView.class, @selector(drawRect:));
    return mine && method_getImplementation(mine) != method_getImplementation(base);
}

/// Wrap -drawRect: of a React Native text class: if the view (or, for
/// Fabric's inner text view, its component view) has a replacement, skip
/// drawing and show the overlay; otherwise draw normally and drop any overlay.
/// Running on every draw is what keeps edits applied when the app updates
/// the value or rebuilds the view.
static void FLXInstallDrawHook(Class cls) {
    static NSMutableSet<NSString *> *done = nil;
    if (!done) done = [NSMutableSet new];
    if (!cls || !FLXClassDrawsItself(cls)) return;
    NSString *name = NSStringFromClass(cls);
    if ([done containsObject:name]) return;
    [done addObject:name];

    SEL sel = @selector(drawRect:);
    Method method = class_getInstanceMethod(cls, sel);
    typedef void (*DrawIMP)(id, SEL, CGRect);
    DrawIMP orig = (DrawIMP)method_getImplementation(method);

    IMP replacement = imp_implementationWithBlock(^(UIView *self_, CGRect rect) {
        UIView *owner = FLXIsReactNativeText(self_.superview) ? self_.superview : self_;
        NSString *text = FLXReplacementForRNView(owner);
        if (text) {
            NSAttributedString *old = FLXAttributedTextOf(owner);
            // Don't add subviews in the middle of drawing
            dispatch_async(dispatch_get_main_queue(), ^{ FLXShowOverlay(owner, text, old); });
            return;
        }

        if (objc_getAssociatedObject(owner, kOverlayKey)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!FLXReplacementForRNView(owner)) FLXRemoveOverlay(owner);
            });
        }
        orig(self_, sel, rect);
    });
    class_replaceMethod(cls, sel, replacement, method_getTypeEncoding(method));
}

/// Redraw if what this view should show no longer matches what it shows.
/// Needed because a spot can start (or stop) matching when the view is
/// moved or the layout around it changes, without the text being redrawn.
static void FLXRecheckRNView(UIView *view) {
    if (!gSpotRules.count || !view.window || objc_getAssociatedObject(view, kManualTextKey)) return;
    UIView *owner = FLXIsReactNativeText(view.superview) ? view.superview : view;
    NSString *wanted = FLXReplacementForRNView(owner);
    UILabel *overlay = objc_getAssociatedObject(owner, kOverlayKey);
    NSString *shown = overlay.superview ? overlay.text : nil;
    if (wanted == shown || [wanted isEqualToString:shown]) return;

    [owner setNeedsDisplay];
    for (UIView *sub in owner.subviews) {
        if (FLXIsReactNativeText(sub)) [sub setNeedsDisplay];
    }
}

/// Call FLXRecheckRNView after the given no-argument-or-struct method runs
static void FLXInstallRecheckHook(Class cls, SEL sel) {
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;

    if (sel == @selector(setCenter:)) {
        typedef void (*CenterIMP)(id, SEL, CGPoint);
        CenterIMP orig = (CenterIMP)method_getImplementation(method);
        class_replaceMethod(cls, sel, imp_implementationWithBlock(^(UIView *self_, CGPoint center) {
            orig(self_, sel, center);
            FLXRecheckRNView(self_);
        }), method_getTypeEncoding(method));
    } else {
        typedef void (*VoidIMP)(id, SEL);
        VoidIMP orig = (VoidIMP)method_getImplementation(method);
        class_replaceMethod(cls, sel, imp_implementationWithBlock(^(UIView *self_) {
            orig(self_, sel);
            FLXRecheckRNView(self_);
        }), method_getTypeEncoding(method));
    }
}

static void FLXInstallKnownDrawHooks(void) {
    static NSMutableSet<NSString *> *rechecked = nil;
    if (!rechecked) rechecked = [NSMutableSet new];

    for (NSString *name in @[@"RCTTextView", @"RCTParagraphComponentView", @"RCTParagraphTextView"]) {
        Class cls = objc_getClass(name.UTF8String);
        FLXInstallDrawHook(cls);
        if (cls && ![rechecked containsObject:name]) {
            [rechecked addObject:name];
            FLXInstallRecheckHook(cls, @selector(didMoveToWindow));
            FLXInstallRecheckHook(cls, @selector(layoutSubviews));
            FLXInstallRecheckHook(cls, @selector(setCenter:));
        }
    }
}

/// Redraw a React Native text view (and its inner text view) so the draw hook re-evaluates it
static void FLXRedrawRNView(UIView *view) {
    FLXInstallDrawHook(view.class);
    [view setNeedsDisplay];
    for (UIView *sub in view.subviews) {
        if (FLXIsReactNativeText(sub)) {
            FLXInstallDrawHook(sub.class);
            [sub setNeedsDisplay];
        }
    }
}

#pragma mark - Applying edits

static void FLXShowOverlay(UIView *view, NSString *newText, NSAttributedString *old) {
    if (!view.superview) return;
    UILabel *overlay = objc_getAssociatedObject(view, kOverlayKey);
    if (!overlay) {
        overlay = [[UILabel alloc] initWithFrame:view.bounds];
        overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        overlay.backgroundColor = UIColor.clearColor;
        overlay.userInteractionEnabled = NO;
        objc_setAssociatedObject(overlay, kOverlayOwnerKey, view, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(view, kOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [view addSubview:overlay];
    }

    NSAttributedString *text = FLXRestyle(newText, old);
    BOOL multiline = [old.string containsString:@"\n"] || [newText containsString:@"\n"];
    overlay.numberOfLines = multiline ? 0 : 1;
    overlay.minimumScaleFactor = 0.4;
    overlay.attributedText = text;

    CGRect bounds = view.bounds;
    CGRect frame = bounds;

    if (!multiline) {
        // React Native would grow the text box to fit the new text, but its
        // frame comes from JS layout we can't change. So let the overlay grow
        // past the view's bounds instead, anchored the way the text is aligned.
        NSParagraphStyle *style = old.length ? [old attribute:NSParagraphStyleAttributeName atIndex:0 effectiveRange:NULL] : nil;
        NSTextAlignment alignment = style ? style.alignment : NSTextAlignmentNatural;
        if (alignment == NSTextAlignmentNatural || alignment == NSTextAlignmentJustified) {
            alignment = NSTextAlignmentLeft;
        }

        // In React Native the text box usually hugs its text, so the
        // paragraph alignment says nothing about which way the box would
        // grow. Use where the box sits in the nearest wider ancestor instead:
        // centered, pinned to the right, or pinned to the left.
        CGFloat oldWidth = old.length ? ceil([old boundingRectWithSize:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)
            options:NSStringDrawingUsesLineFragmentOrigin context:nil].size.width) : 0;
        BOOL hugsText = CGRectGetWidth(bounds) - oldWidth < 6;
        if (hugsText) {
            UIView *container = view.superview;
            while (container && CGRectGetWidth(container.bounds) < CGRectGetWidth(bounds) + 4) {
                container = container.superview;
            }
            if (container) {
                CGRect inContainer = [view convertRect:bounds toView:container];
                CGFloat leftGap = CGRectGetMinX(inContainer) - CGRectGetMinX(container.bounds);
                CGFloat rightGap = CGRectGetMaxX(container.bounds) - CGRectGetMaxX(inContainer);
                if (fabs(leftGap - rightGap) < 3) alignment = NSTextAlignmentCenter;
                else if (rightGap < leftGap) alignment = NSTextAlignmentRight;
                else alignment = NSTextAlignmentLeft;
            }
        }

        CGFloat textWidth = ceil([text boundingRectWithSize:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)
            options:NSStringDrawingUsesLineFragmentOrigin context:nil].size.width);
        CGFloat maxWidth = (view.window ? CGRectGetWidth(view.window.bounds) : UIScreen.mainScreen.bounds.size.width) - 16;
        CGFloat width = MAX(MIN(textWidth, maxWidth), CGRectGetWidth(bounds));
        overlay.adjustsFontSizeToFitWidth = textWidth > maxWidth;

        UIViewAutoresizing mask = UIViewAutoresizingFlexibleHeight;
        switch (alignment) {
            case NSTextAlignmentCenter:
                frame.origin.x = CGRectGetMidX(bounds) - width / 2;
                mask |= UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
                break;
            case NSTextAlignmentRight:
                frame.origin.x = CGRectGetMaxX(bounds) - width;
                mask |= UIViewAutoresizingFlexibleLeftMargin;
                break;
            default:
                frame.origin.x = CGRectGetMinX(bounds);
                mask |= UIViewAutoresizingFlexibleRightMargin;
                break;
        }
        frame.size.width = width;

        // Keep it on screen
        if (view.window) {
            CGRect inWindow = [view convertRect:frame toView:nil];
            CGFloat shift = 0;
            if (CGRectGetMinX(inWindow) < 8) shift = 8 - CGRectGetMinX(inWindow);
            else if (CGRectGetMaxX(inWindow) > maxWidth + 8) shift = maxWidth + 8 - CGRectGetMaxX(inWindow);
            frame.origin.x += shift;
        }

        // Center the label's text within its frame like the original alignment
        NSMutableParagraphStyle *aligned = (style ?: NSParagraphStyle.defaultParagraphStyle).mutableCopy;
        aligned.alignment = alignment;
        NSMutableAttributedString *alignedText = text.mutableCopy;
        [alignedText addAttribute:NSParagraphStyleAttributeName value:aligned range:NSMakeRange(0, alignedText.length)];
        overlay.attributedText = alignedText;
        overlay.autoresizingMask = mask;
    } else {
        overlay.adjustsFontSizeToFitWidth = NO;
        overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }

    overlay.frame = frame;
    view.clipsToBounds = NO;
    [view bringSubviewToFront:overlay];
}

static void FLXRemoveOverlay(UIView *view) {
    UILabel *overlay = objc_getAssociatedObject(view, kOverlayKey);
    [overlay removeFromSuperview];
    objc_setAssociatedObject(view, kOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void FLXSetUIKitText(UIView *view, NSAttributedString *text) {
    if ([view isKindOfClass:UILabel.class]) {
        ((UILabel *)view).attributedText = text;
    } else if ([view isKindOfClass:UITextField.class]) {
        ((UITextField *)view).attributedText = text;
    } else if ([view isKindOfClass:UITextView.class]) {
        ((UITextView *)view).attributedText = text;
    } else if ([view isKindOfClass:UIButton.class]) {
        UIButton *button = (UIButton *)view;
        if (button.currentAttributedTitle.length) {
            [button setAttributedTitle:text forState:UIControlStateNormal];
        } else {
            [button setTitle:text.string forState:UIControlStateNormal];
        }
    }
}

static BOOL gApplyingLabelText = NO;

/// Set a UIKit view's text without our UILabel hooks rewriting it
static void FLXSetUIKitTextUnhooked(UIView *view, NSAttributedString *text) {
    gApplyingLabelText = YES;
    FLXSetUIKitText(view, text);
    gApplyingLabelText = NO;
}

static void FLXSetUIKitReplacement(UIView *view, NSString *newText) {
    NSAttributedString *current = FLXAttributedTextOf(view);
    if (!objc_getAssociatedObject(view, kOriginalTextKey) && current) {
        objc_setAssociatedObject(view, kOriginalTextKey, current, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    FLXSetUIKitTextUnhooked(view, FLXRestyle(newText, objc_getAssociatedObject(view, kOriginalTextKey) ?: current));
}

/// Whether this view currently shows edited text
static BOOL FLXHasEdit(UIView *view) {
    return objc_getAssociatedObject(view, kOverlayKey) || objc_getAssociatedObject(view, kOriginalTextKey) ||
        objc_getAssociatedObject(view, kManualTextKey) || FLXRuleTextFor(view, FLXOriginalString(view));
}

/// The text currently on screen (the overlay's text if we already edited it)
static NSAttributedString *FLXVisibleText(UIView *view) {
    UILabel *overlay = objc_getAssociatedObject(view, kOverlayKey);
    return overlay ? overlay.attributedText : FLXAttributedTextOf(view);
}

/// Whether "Remember" is offered for this kind of view
static BOOL FLXCanRemember(UIView *view) {
    return FLXIsReactNativeText(view) || [view isKindOfClass:UILabel.class];
}

/// Re-apply rules to every text view on screen (after rules change)
static void FLXRefreshAllTextViews(void) {
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:window];
        while (queue.count) {
            UIView *view = queue.lastObject;
            [queue removeLastObject];
            if (objc_getAssociatedObject(view, kOverlayOwnerKey)) continue;

            if (FLXIsReactNativeText(view)) {
                FLXRedrawRNView(view);
            } else if ([view isKindOfClass:UILabel.class]) {
                NSString *original = FLXOriginalString(view);
                NSString *rule = FLXRuleTextFor(view, original);
                if (rule) {
                    FLXSetUIKitReplacement(view, rule);
                }
            }
            [queue addObjectsFromArray:view.subviews];
        }
    }
}

/// "Set": show this text until the app is closed
static void FLXApplyText(UIView *view, NSString *newText) {
    if (FLXIsReactNativeText(view)) {
        objc_setAssociatedObject(view, kManualTextKey, newText, OBJC_ASSOCIATION_COPY_NONATOMIC);
        FLXShowOverlay(view, newText, FLXAttributedTextOf(view));
        FLXRedrawRNView(view);
    } else {
        FLXSetUIKitReplacement(view, newText);
    }
}

/// "Remember Here" / "Remember Text": save a rule and apply it now
static void FLXRememberText(UIView *view, NSString *newText, BOOL bySpot) {
    NSString *original = FLXOriginalString(view);
    if (bySpot) {
        NSString *existing = FLXMatchingSpotRuleKey(view);
        if (existing) [gSpotRules removeObjectForKey:existing];
        gSpotRules[FLXSpotKey(view)] = newText;
    } else if (original.length) {
        gTextRules[original] = newText;
    }
    FLXSaveRules();

    objc_setAssociatedObject(view, kManualTextKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    FLXApplyText(view, newText);
    objc_setAssociatedObject(view, kManualTextKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    FLXRefreshAllTextViews();
}

/// "Restore Original": drop this view's edit and any rule that matches it
static void FLXRestoreText(UIView *view) {
    NSString *original = FLXOriginalString(view);
    BOOL changedRules = NO;
    NSString *spotKey = FLXMatchingSpotRuleKey(view);
    if (spotKey) {
        [gSpotRules removeObjectForKey:spotKey];
        changedRules = YES;
    }
    if (original && gTextRules[original]) {
        [gTextRules removeObjectForKey:original];
        changedRules = YES;
    }
    if (changedRules) FLXSaveRules();

    if (FLXIsReactNativeText(view)) {
        objc_setAssociatedObject(view, kManualTextKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        FLXRemoveOverlay(view);
        FLXRedrawRNView(view);
    } else {
        NSAttributedString *originalText = objc_getAssociatedObject(view, kOriginalTextKey);
        if (originalText) FLXSetUIKitTextUnhooked(view, originalText);
        objc_setAssociatedObject(view, kOriginalTextKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
}

static void FLXForgetAllRules(void) {
    [gSpotRules removeAllObjects];
    [gTextRules removeAllObjects];
    FLXSaveRules();

    // Put back the app's own text everywhere a rule was showing
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:window];
        while (queue.count) {
            UIView *view = queue.lastObject;
            [queue removeLastObject];
            if (FLXIsReactNativeText(view) && !objc_getAssociatedObject(view, kManualTextKey)) {
                FLXRemoveOverlay(view);
                FLXRedrawRNView(view);
            }
            [queue addObjectsFromArray:view.subviews];
        }
    }
}

#pragma mark - UILabel hooks (apply remembered edits)

%group FLEXingRules
%hook UILabel

- (void)setText:(NSString *)text {
    if (gApplyingLabelText || !FLXHasRules() || !text || objc_getAssociatedObject(self, kOverlayOwnerKey)) return %orig;

    objc_setAssociatedObject(self, kOriginalTextKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSString *rule = FLXRuleTextFor(self, text);
    if (rule) {
        gApplyingLabelText = YES;
        %orig;
        objc_setAssociatedObject(self, kOriginalTextKey, self.attributedText, OBJC_ASSOCIATION_COPY_NONATOMIC);
        %orig(rule);
        gApplyingLabelText = NO;
        return;
    }
    %orig;
}

- (void)setAttributedText:(NSAttributedString *)text {
    if (gApplyingLabelText || !FLXHasRules() || !text.length || objc_getAssociatedObject(self, kOverlayOwnerKey)) return %orig;

    objc_setAssociatedObject(self, kOriginalTextKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSString *rule = FLXRuleTextFor(self, text.string);
    if (rule) {
        objc_setAssociatedObject(self, kOriginalTextKey, text, OBJC_ASSOCIATION_COPY_NONATOMIC);
        return %orig(FLXRestyle(rule, text));
    }
    %orig;
}

- (void)didMoveToWindow {
    %orig;
    if (gApplyingLabelText || !self.window || !gSpotRules.count || objc_getAssociatedObject(self, kOverlayOwnerKey)) return;

    NSString *rule = FLXRuleTextFor(self, FLXOriginalString(self));
    if (rule && ![self.text isEqualToString:rule]) {
        FLXSetUIKitReplacement(self, rule);
    }
}

%end
%end // FLEXingRules

#pragma mark - Toolbar hooks

static NSString *FLXStatusMessage(UIView *view) {
    NSString *status = nil;
    if (FLXMatchingSpotRuleKey(view)) status = @"Remembered in this spot";
    else if (FLXOriginalString(view) && gTextRules[FLXOriginalString(view)]) status = @"Remembered for this text";
    else if (FLXHasEdit(view)) status = @"Edited until the app closes";
    NSString *name = NSStringFromClass(view.class);
    return status ? [NSString stringWithFormat:@"%@\n%@", name, status] : name;
}

%group FLEXingEdit
%hook FLEXExplorerViewController

- (void)viewDidLoad {
    %orig;

    FLEXExplorerToolbar *toolbar = self.explorerToolbar;
    UIImage *icon = [UIImage systemImageNamed:@"pencil"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightMedium]
    ];
    FLEXExplorerToolbarItem *editItem = [%c(FLEXExplorerToolbarItem) itemWithTitle:@"edit" image:icon];
    [editItem addTarget:self action:@selector(flexing_editButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(self, kEditItemKey, editItem, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Insert "edit" right after "move". FLEX's setter caps the toolbar at
    // 5 items, so set the backing ivar directly and add the view ourselves.
    NSMutableArray *items = toolbar.toolbarItems.mutableCopy;
    NSUInteger moveIndex = [items indexOfObject:toolbar.moveItem];
    [items insertObject:editItem atIndex:(moveIndex == NSNotFound ? items.count : moveIndex + 1)];

    Ivar ivar = class_getInstanceVariable(object_getClass(toolbar), "_toolbarItems");
    if (ivar) {
        object_setIvar(toolbar, ivar, items.copy);
        [toolbar addSubview:editItem];
        [toolbar setNeedsLayout];
        [toolbar layoutIfNeeded];
    }

    [self updateButtonStates];
}

- (void)updateButtonStates {
    %orig;

    FLEXExplorerToolbarItem *editItem = objc_getAssociatedObject(self, kEditItemKey);
    if (editItem) {
        UIView *selected = [self valueForKey:@"selectedView"];
        editItem.enabled = FLXTextTargetForView(selected) != nil;
    }
}

// Tapping in select mode: prefer the top-most view under the finger that
// shows text, instead of FLEX's default of the deepest view in the last
// branch (in React Native apps that is usually a transparent container).
// Swiping on the description bar still steps through every view there.
- (UIView *)viewForSelectionAtPoint:(CGPoint)point {
    UIView *fallback = %orig;
    UIWindow *window = [fallback isKindOfClass:UIWindow.class] ? (UIWindow *)fallback : fallback.window;
    if (!window || ![self respondsToSelector:@selector(recursiveSubviewsAtPoint:inView:skipHiddenViews:)]) {
        return fallback;
    }

    NSArray<UIView *> *candidates = [self recursiveSubviewsAtPoint:point inView:window skipHiddenViews:YES];

    for (UIView *view in candidates.reverseObjectEnumerator) {
        UIView *textView = FLXSelectableTextViewFor(view);
        if (textView) return textView;
    }

    return fallback;
}

%new
- (void)flexing_editButtonTapped:(id)sender {
    UIView *target = FLXTextTargetForView([self valueForKey:@"selectedView"]);
    if (!target) return;

    NSString *current = FLXVisibleText(target).string ?: @"";
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"Edit Text"
        message:FLXStatusMessage(target)
        preferredStyle:UIAlertControllerStyleAlert
    ];

    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = current;
        field.clearButtonMode = UITextFieldViewModeAlways;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];

    __weak UIAlertController *weakAlert = alert;
    __weak typeof(self) weakSelf = self;
    NSString *(^enteredText)(void) = ^{ return weakAlert.textFields.firstObject.text ?: @""; };

    [alert addAction:[UIAlertAction actionWithTitle:@"Set (until app closes)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        FLXApplyText(target, enteredText());
        [weakSelf updateButtonStates];
    }]];

    if (FLXCanRemember(target)) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Remember Here" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            FLXRememberText(target, enteredText(), YES);
            [weakSelf updateButtonStates];
        }]];

        NSString *original = FLXOriginalString(target);
        if (original.length) {
            NSString *shown = original.length > 24 ? [[original substringToIndex:24] stringByAppendingString:@"…"] : original;
            NSString *title = [NSString stringWithFormat:@"Remember Wherever “%@” Appears", shown];
            [alert addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                FLXRememberText(target, enteredText(), NO);
                [weakSelf updateButtonStates];
            }]];
        }
    }

    if (FLXHasEdit(target)) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Restore Original" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            FLXRestoreText(target);
            [weakSelf updateButtonStates];
        }]];
    }

    NSUInteger ruleCount = gSpotRules.count + gTextRules.count;
    if (ruleCount) {
        NSString *title = [NSString stringWithFormat:@"Forget All Remembered Edits (%lu)", (unsigned long)ruleCount];
        [alert addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            FLXForgetAllRules();
            [weakSelf updateButtonStates];
        }]];
    }

    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    [self presentViewController:alert animated:YES completion:^{
        UITextField *field = weakAlert.textFields.firstObject;
        [field selectAll:nil];
    }];
}

%end
%end // FLEXingEdit

void FLEXingInitEditing(void) {
    FLXLoadRules();
    %init(FLEXingEdit);
    %init(FLEXingRules);

    // React Native classes live in the app; install now, and again once the
    // app has finished loading in case they weren't registered yet
    FLXInstallKnownDrawHooks();
    dispatch_async(dispatch_get_main_queue(), ^{ FLXInstallKnownDrawHooks(); });
}
