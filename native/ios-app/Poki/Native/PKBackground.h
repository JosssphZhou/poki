// Background Lab: reads an app that is not in front, and takes a few semantic accessibility actions in
// it, through the testmanagerd session Poki already holds. Gated by an off-by-default setting that the
// caller (BackgroundRoute) checks before every call. Nothing here synthesizes a touch, presses an
// element by position, or falls back to VoiceOver-style activation.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One element of a background app's tree, flattened in depth-first order.
@interface PKBackgroundElement : NSObject
@property (nonatomic, readonly) NSInteger index;
/// XCUIElementType's number.
@property (nonatomic, readonly) NSUInteger type;
/// The nearest tab bar, menu, menu bar, keyboard or web view around the element (its XCUIElementType), or 0.
@property (nonatomic, readonly) NSUInteger container;
@property (nonatomic, readonly, copy) NSString *label;
@property (nonatomic, readonly, copy) NSString *identifier;
@property (nonatomic, readonly, copy) NSString *value;
@property (nonatomic, readonly) BOOL selected;
@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) CGRect frame;
/// Accessibility custom action names (read for the first cells on screen only, where swipe actions live).
@property (nonatomic, readonly, copy) NSArray<NSString *> *actions;
@end

/// How one dispatched action ended. `accepted` is the app's accessibility reply; a refusal means the
/// action did not run, so nothing changed.
@interface PKBackgroundOutcome : NSObject
@property (nonatomic, readonly) BOOL accepted;
@property (nonatomic, readonly, copy, nullable) NSString *failure;
@end

@interface PKBackground : NSObject
+ (instancetype)shared;
/// The automation session on this iPhone lacks an API background steps need (no_element_api,
/// snapshot_api_unavailable, action_api_unavailable): nothing is retried or sent.
+ (BOOL)isUnsupportedCode:(nullable NSString *)code;

/// Reads the app's tree, after keeping it running in the background. Elements are numbered in
/// depth-first order. On failure `code` is not_seen (no running process Poki has read in front this
/// session), session:<code> when the automation session cannot serve it, an unsupported code, or the
/// snapshot's own code.
- (nullable NSArray<PKBackgroundElement *> *)elementsOf:(NSString *)bundleID code:(NSString *_Nullable *_Nullable)code;
/// The element's own accessibility activate, or its named custom action when `action` is set.
- (PKBackgroundOutcome *)activate:(PKBackgroundElement *)element action:(nullable NSString *)action;
/// Sets a text field's value. It does not submit.
- (PKBackgroundOutcome *)setValue:(NSString *)value of:(PKBackgroundElement *)element;
/// Scrolls an element by a page (direction 1 = down, -1 = up).
- (PKBackgroundOutcome *)scroll:(PKBackgroundElement *)element direction:(NSInteger)direction;
/// Accessibility escape on the navigation bar, which goes back one screen.
- (PKBackgroundOutcome *)back:(PKBackgroundElement *)navigationBar;
/// Lets a background app finish a held transition (a push or pop waits for a layout pass).
- (void)layoutPass:(NSString *)bundleID;
/// Forgets every app held and seen: the next step starts from a new look.
- (void)endSession;
@end

NS_ASSUME_NONNULL_END
