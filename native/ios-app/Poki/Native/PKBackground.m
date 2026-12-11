// Background Lab. See PKBackground.h. Everything goes through testmanagerd (the session Poki already
// holds), which is the route that answered on a phone in the earlier probes; nothing here talks to an
// app's accessibility server directly, and nothing synthesizes a touch or a key.
#import "PKBackground.h"
#import "InProcess.h"
#import <objc/message.h>
#import <UIKit/UIKit.h>

@interface PKInProcess (Background)
- (nullable id)backgroundSessionCode:(NSString *_Nullable *_Nullable)code;
- (nullable id)backgroundAccessibility;
- (int)backgroundPIDForBundle:(NSString *)bundle;
- (nullable id)backgroundSnapshotForPID:(int)pid code:(NSString *_Nullable *_Nullable)code;
@end

@interface PKBackgroundElement ()
@property (nonatomic, readwrite) NSInteger index;
@property (nonatomic, readwrite) NSUInteger type;
@property (nonatomic, readwrite) NSUInteger container;
@property (nonatomic, readwrite, copy) NSString *label;
@property (nonatomic, readwrite, copy) NSString *identifier;
@property (nonatomic, readwrite, copy) NSString *value;
@property (nonatomic, readwrite) BOOL selected;
@property (nonatomic, readwrite) BOOL enabled;
@property (nonatomic, readwrite) CGRect frame;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *actions;
@property (nonatomic, strong) id snapshot;
@end
@implementation PKBackgroundElement
@end

@interface PKBackgroundOutcome ()
@property (nonatomic, readwrite) BOOL accepted;
@property (nonatomic, readwrite, copy, nullable) NSString *failure;
@end
@implementation PKBackgroundOutcome
+ (instancetype)accepted { PKBackgroundOutcome *o = [self new]; o.accepted = YES; return o; }
+ (instancetype)refused:(NSString *)why { PKBackgroundOutcome *o = [self new]; o.failure = why; return o; }
@end

static id PKBGSend(id target, NSString *selector) {
    SEL s = NSSelectorFromString(selector);
    return [target respondsToSelector:s] ? ((id (*)(id, SEL))objc_msgSend)(target, s) : nil;
}

/// XCUIElementType numbers whose controls only answer a touch: keyboard, tab bar, menu, menu bar, web view.
static BOOL PKBGIsContainer(NSUInteger type) { return type == 19 || type == 22 || type == 53 || type == 55 || type == 58; }

@implementation PKBackground {
    NSMutableDictionary<NSString *, NSNumber *> *_held;
    NSMutableDictionary<NSString *, NSNumber *> *_known;
}

+ (instancetype)shared {
    static PKBackground *shared; static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [PKBackground new]; shared->_held = [NSMutableDictionary dictionary]; shared->_known = [NSMutableDictionary dictionary]; });
    return shared;
}

+ (BOOL)isUnsupportedCode:(NSString *)code {
    return code && [@[@"no_element_api", @"snapshot_api_unavailable", @"action_api_unavailable"] containsObject:code];
}

- (void)endSession {
    @synchronized (self) { [_held removeAllObjects]; [_known removeAllObjects]; }
}

- (nullable id)daemonProxy {
    id session = [[PKInProcess shared] backgroundSessionCode:NULL];
    return session ? PKBGSend(session, @"daemonProxy") : nil;
}

- (nullable id)axClient {
    return [[PKInProcess shared] backgroundAccessibility];
}

/// Poki's in-process session is not a UI test, so XCUIApplication is off limits. The pid comes from
/// Poki's own reads of the app while it was in front, and is checked against the bundle each time: a
/// relaunched app has a new one.
- (int)knownPid:(NSString *)bundleID {
    int pid;
    @synchronized (self) { pid = _known[bundleID].intValue; }
    if (pid <= 0) pid = [[PKInProcess shared] backgroundPIDForBundle:bundleID];
    if (pid <= 0) return 0;
    id proxy = [self daemonProxy];
    SEL s = NSSelectorFromString(@"_XCT_requestBundleIDForPID:reply:");
    if (![proxy respondsToSelector:s]) return 0;
    __block NSString *found = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    ((void (*)(id, SEL, int, void (^)(NSString *, NSError *)))objc_msgSend)(proxy, s, pid, ^(NSString *bundle, NSError *error) { found = bundle; dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC));
    if (![found isEqualToString:bundleID]) { @synchronized (self) { [_known removeObjectForKey:bundleID]; [_held removeObjectForKey:bundleID]; } return 0; }
    @synchronized (self) { _known[bundleID] = @(pid); }
    return pid;
}

/// Keeps the app running in the background (testmanagerd's assertion) and returns its pid, or 0.
- (int)holdApp:(NSString *)bundleID {
    int pid = [self knownPid:bundleID];
    if (pid <= 0) return 0;
    @synchronized (self) { if (_held[bundleID].intValue == pid) return pid; }
    id proxy = [self daemonProxy];
    SEL s = NSSelectorFromString(@"_XCT_requestBackgroundAssertionForPID:reply:");
    if (![proxy respondsToSelector:s]) return pid;
    __block BOOL granted = NO;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    ((void (*)(id, SEL, int, void (^)(BOOL)))objc_msgSend)(proxy, s, pid, ^(BOOL ok) { granted = ok; dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
    if (granted) { @synchronized (self) { _held[bundleID] = @(pid); } }
    return pid;
}

- (nullable id)rootSnapshot:(NSString *)bundleID code:(NSString **)code {
    NSString *sessionCode = nil;
    if (![[PKInProcess shared] backgroundSessionCode:&sessionCode]) { if (code) *code = [@"session:" stringByAppendingString:sessionCode ?: @"no_session"]; return nil; }
    int pid = [self holdApp:bundleID];
    if (pid <= 0) { if (code) *code = @"not_seen"; return nil; }
    NSString *given = nil;
    id root = [[PKInProcess shared] backgroundSnapshotForPID:pid code:&given];
    // A snapshot that never got an answer once can be the app just moving behind another: one more read.
    if (!root && ![PKBackground isUnsupportedCode:given]) { usleep(500000); given = nil; root = [[PKInProcess shared] backgroundSnapshotForPID:pid code:&given]; }
    if (!root && code) *code = given ?: @"snapshot_failed";
    return root;
}

static void PKBGWalk(id snapshot, NSUInteger container, NSMutableArray<PKBackgroundElement *> *out) {
    PKBackgroundElement *e = [PKBackgroundElement new];
    e.index = (NSInteger)out.count;
    e.type = [[snapshot valueForKey:@"elementType"] unsignedIntegerValue];
    e.container = container;
    id label = [snapshot valueForKey:@"label"], identifier = [snapshot valueForKey:@"identifier"], value = [snapshot valueForKey:@"value"];
    e.label = [label isKindOfClass:NSString.class] ? label : @"";
    e.identifier = [identifier isKindOfClass:NSString.class] ? identifier : @"";
    e.value = [value isKindOfClass:NSString.class] ? value : ([value respondsToSelector:@selector(stringValue)] ? [value stringValue] : @"");
    e.selected = [[snapshot valueForKey:@"isSelected"] boolValue];
    id enabled = [snapshot respondsToSelector:NSSelectorFromString(@"isEnabled")] ? [snapshot valueForKey:@"isEnabled"] : nil;
    e.enabled = enabled ? [enabled boolValue] : YES;
    e.frame = [[snapshot valueForKey:@"frame"] CGRectValue];
    e.actions = @[];
    e.snapshot = snapshot;
    [out addObject:e];
    NSUInteger inner = container ?: (PKBGIsContainer(e.type) ? e.type : 0);
    for (id child in [snapshot valueForKey:@"children"] ?: @[]) PKBGWalk(child, inner, out);
}

- (nullable NSArray<PKBackgroundElement *> *)elementsOf:(NSString *)bundleID code:(NSString **)code {
    id root = [self rootSnapshot:bundleID code:code];
    if (!root) return nil;
    NSMutableArray *out = [NSMutableArray array];
    @try { PKBGWalk(root, 0, out); } @catch (NSException *e) { if (code) *code = @"snapshot_unreadable"; return nil; }
    // Swipe actions and More Info live on cells: one attribute read each, the first cells on screen only.
    NSInteger cells = 0;
    for (PKBackgroundElement *e in out) {
        if (e.type != 75 /* cell */ || e.frame.size.height <= 0 || ++cells > 12) continue;
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *action in [self customActionsOf:e.snapshot]) {
            if ([action isKindOfClass:NSDictionary.class] && [action[@"CustomActionName"] isKindOfClass:NSString.class]) [names addObject:action[@"CustomActionName"]];
        }
        e.actions = names;
    }
    return out;
}

- (NSArray *)customActionsOf:(id)snapshot {
    id ax = [self axClient];
    SEL s = NSSelectorFromString(@"attributesForElement:attributes:error:");
    id element = [snapshot valueForKey:@"accessibilityElement"];
    if (!ax || !element || ![ax respondsToSelector:s]) return @[];
    NSError *error = nil;
    NSDictionary *values = ((id (*)(id, SEL, id, id, NSError **))objc_msgSend)(ax, s, element, @[@"XC_kAXXCAttributeCustomActions"], &error);
    id actions = [values isKindOfClass:NSDictionary.class] ? values[@"XC_kAXXCAttributeCustomActions"] : nil;
    return [actions isKindOfClass:NSArray.class] ? actions : @[];
}

/// One XCUIAccessibilityAction on the element through testmanagerd's AX client. A refusal is the app
/// saying no: the action did not run.
- (PKBackgroundOutcome *)perform:(NSInteger)action on:(id)snapshot value:(nullable id)value {
    id ax = [self axClient];
    id element = [snapshot valueForKey:@"accessibilityElement"];
    SEL s = NSSelectorFromString(@"performAction:onElement:value:error:");
    Class actionClass = NSClassFromString(@"XCUIAccessibilityAction");
    if (!ax || !actionClass || ![ax respondsToSelector:s]) return [PKBackgroundOutcome refused:@"action_api_unavailable"];
    if (!element) return [PKBackgroundOutcome refused:@"no_element"];
    id actionObject = ((id (*)(id, SEL, NSInteger))objc_msgSend)([actionClass alloc], NSSelectorFromString(@"initWithAXAction:"), action);
    NSError *error = nil;
    BOOL ok = ((BOOL (*)(id, SEL, id, id, id, NSError **))objc_msgSend)(ax, s, actionObject, element, value, &error);
    return ok ? [PKBackgroundOutcome accepted] : [PKBackgroundOutcome refused:[NSString stringWithFormat:@"ax_refused_%ld", (long)error.code]];
}

- (PKBackgroundOutcome *)activate:(PKBackgroundElement *)element action:(NSString *)name {
    if (!name) return [self perform:2010 /* activate */ on:element.snapshot value:nil];
    for (NSDictionary *action in [self customActionsOf:element.snapshot]) {
        if (![action isKindOfClass:NSDictionary.class] || ![action[@"CustomActionName"] isEqual:name]) continue;
        return [self perform:2021 /* custom action */ on:element.snapshot value:action];
    }
    return [PKBackgroundOutcome refused:@"no_such_action"];
}

- (PKBackgroundOutcome *)setValue:(NSString *)value of:(PKBackgroundElement *)element {
    id ax = [self axClient];
    id target = [element.snapshot valueForKey:@"accessibilityElement"];
    SEL s = NSSelectorFromString(@"setAttribute:value:element:outError:");
    if (!ax || ![ax respondsToSelector:s]) return [PKBackgroundOutcome refused:@"action_api_unavailable"];
    if (!target) return [PKBackgroundOutcome refused:@"no_element"];
    NSError *error = nil;
    BOOL ok = ((BOOL (*)(id, SEL, id, id, id, NSError **))objc_msgSend)(ax, s, @"XC_kAXXCAttributeValue", value, target, &error);
    return ok ? [PKBackgroundOutcome accepted] : [PKBackgroundOutcome refused:[NSString stringWithFormat:@"ax_refused_%ld", (long)error.code]];
}

- (PKBackgroundOutcome *)scroll:(PKBackgroundElement *)element direction:(NSInteger)direction {
    return [self perform:(direction >= 0 ? 2006 : 2007) /* page down, page up */ on:element.snapshot value:nil];
}

- (PKBackgroundOutcome *)back:(PKBackgroundElement *)navigationBar {
    return [self perform:2013 /* escape */ on:navigationBar.snapshot value:nil];
}

- (void)layoutPass:(NSString *)bundleID {
    id root = [self rootSnapshot:bundleID code:NULL];
    id element = [root valueForKey:@"accessibilityElement"];
    id proxy = [self daemonProxy];
    SEL s = NSSelectorFromString(@"_XCT_fetchParameterizedAttributeForElement:attributes:parameter:reply:");
    if (!element || ![proxy respondsToSelector:s]) return;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    // An accessibility audit's clipping test makes the app lay out, which releases a held push or pop.
    NSDictionary *audit = @{@"AXAuditClippingTest": @{@"AXAuditShouldRunTestOption": @YES}};
    ((void (*)(id, SEL, id, id, id, void (^)(id, NSError *)))objc_msgSend)(proxy, s, element, @95005, audit, ^(id value, NSError *error) { dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
}
@end
