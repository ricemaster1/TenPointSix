#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdio.h>
#import <time.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "infowindow.h"
#import "scopebar.h"

// TenPointSix: SL's search scope bar. The chosen scope sits in SL's grey pill (VM pixels) in white Lucida Bold 12 over a dark
// shadow, the others in #2d2d2d over a white emboss; after a | come SL's Contents / File Name (Sequoia's nib dropped them, its
// -fieldChanged:nameOnly: ignores the flag): File Name searches names only.

static void sb_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld scopebar: %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}
static BOOL sb_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static NSView *sb_slice(NSView *v) { for (NSView *s = v; s; s = s.superview) if (sb_is(s, "TSearchScopeSlice")) return s; return nil; }
static id sb_ivar(id o, const char *name) { Ivar iv = class_getInstanceVariable(object_getClass(o), name); return iv ? object_getIvar(o, iv) : nil; }
static char kOursKey;
static BOOL sb_scope_button(NSButtonCell *c, NSView *v) {
    NSButton *b = [v isKindOfClass:NSButton.class] ? (NSButton *)v : nil;
    return b && c.bezelStyle == NSBezelStyleRecessed && (objc_getAssociatedObject(c, &kOursKey) || sb_slice(b));   // ours: before they're in the slice too
}
static BOOL sb_round_button(NSButtonCell *c, NSView *v) {         // Save and + (Sequoia's round-rect buttons)
    return [v isKindOfClass:NSButton.class] && c.bezelStyle == NSBezelStyleRoundRect && sb_slice(v);
}
static void sb_three(NSImage *img, NSRect r) {
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [img drawInRect:NSMakeRect(NSMinX(r), NSMinY(r), 8, 17) fromRect:NSMakeRect(0, 0, 8, 17) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    [img drawInRect:NSMakeRect(NSMinX(r) + 8, NSMinY(r), NSWidth(r) - 16, 17) fromRect:NSMakeRect(8, 0, 1, 17) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    [img drawInRect:NSMakeRect(NSMaxX(r) - 8, NSMinY(r), 8, 17) fromRect:NSMakeRect(9, 0, 8, 17) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
}
static NSFont *sb_font(void) { return [NSFont fontWithName:@"LucidaGrande-Bold" size:12]; }
static NSColor *sb_grey(int g) { return [NSColor colorWithSRGBRed:g / 255.0 green:g / 255.0 blue:g / 255.0 alpha:1]; }
static NSShadow *sb_shadow(BOOL white, CGFloat a) {
    NSShadow *s = [NSShadow new];
    s.shadowOffset = NSMakeSize(0, -1); s.shadowBlurRadius = 0;
    s.shadowColor = [NSColor colorWithWhite:white ? 1 : 0 alpha:a];
    return s;
}

// SL's scope button: the pill (17 rows: 16 + its emboss) across the frame when chosen, the title centred, baseline 12 under the pill's top
static BOOL sb_draw(NSButtonCell *c, NSRect f, NSView *v) {
    if (sb_round_button(c, v)) {                              // SL's white pill: Save in Lucida 12, or its ⊕ / ⊖
        BOOL flip = v.isFlipped;
        CGFloat top = floor((NSHeight(f) - 17) / 2);
        NSString *t = c.title;
        BOOL minus = [t isEqualToString:@"-"] || [t isEqualToString:@"\u2212"] || [c.image.name isEqualToString:NSImageNameRemoveTemplate];
        if (t.length && !minus) {
            sb_three([TPSCarousel pixelArt:@"scope-save"], NSMakeRect(NSMinX(f), flip ? NSMinY(f) + top : NSMaxY(f) - top - 17, NSWidth(f), 17));
            NSFont *font = [NSFont fontWithName:@"LucidaGrande" size:12];
            NSDictionary *a = @{NSFontAttributeName: font, NSForegroundColorAttributeName: c.isEnabled ? NSColor.blackColor : sb_grey(129)};
            CGFloat w = ceil([t sizeWithAttributes:a].width), base = top + 12;
            [t drawAtPoint:NSMakePoint(round(NSMinX(f) + (NSWidth(f) - w) / 2), flip ? NSMinY(f) + base - font.ascender : NSMaxY(f) - base + font.descender) withAttributes:a];
            return YES;
        }
        NSRect r = NSMakeRect(round(NSMidX(f) - 8), flip ? NSMinY(f) + top : NSMaxY(f) - top - 17, 16, 17);
        if (!minus) {
            [[TPSCarousel pixelArt:@"scope-plus"] drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:c.isEnabled ? 1 : 0.5 respectFlipped:YES
                                                       hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
            return YES;
        }
        sb_three([TPSCarousel pixelArt:@"scope-save"], r);
        [sb_grey(134) setFill];
        NSRectFill(NSMakeRect(NSMinX(r) + 4, NSMinY(r) + 7, 8, 2));      // SL's − : the + art's bar
        return YES;
    }
    if (!sb_scope_button(c, v)) return NO;
    BOOL on = c.state == NSControlStateValueOn, flip = v.isFlipped;
    CGFloat top = floor((NSHeight(f) - 17) / 2);                  // the pill's top from the frame's top
    NSRect pill = NSMakeRect(NSMinX(f), flip ? NSMinY(f) + top : NSMaxY(f) - top - 17, NSWidth(f), 17);
    if (on) sb_three([TPSCarousel pixelArt:@"scope-selected"], pill);
    NSFont *font = sb_font();
    NSString *t = c.title;
    if (!font || !t.length) return YES;
    NSDictionary *a = @{NSFontAttributeName: font, NSForegroundColorAttributeName: on ? NSColor.whiteColor : sb_grey(45), NSShadowAttributeName: sb_shadow(!on, on ? 0.4 : 0.5)};
    CGFloat w = ceil([t sizeWithAttributes:a].width), base = top + 12;
    NSPoint p = NSMakePoint(round(NSMinX(f) + (NSWidth(f) - w) / 2), flip ? NSMinY(f) + base - font.ascender : NSMaxY(f) - base + font.descender);
    [t drawAtPoint:p withAttributes:a];
    return YES;
}

@interface TPS_NSButtonCell_scope : NSButtonCell @end
@implementation TPS_NSButtonCell_scope
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return sb_scope_button(self, v) || sb_round_button(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return sb_scope_button(self, v) || sb_round_button(self, v) ? NO : ZKOrig(BOOL, v); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v { if (!sb_draw(self, f, v)) ZKOrig(void, f, v); }
- (void)drawBezelWithFrame:(NSRect)f inView:(NSView *)v {          // bordered buttons draw bezel + interior separately: all of it here
    if (sb_round_button(self, v) || sb_scope_button(self, v)) { sb_draw(self, v.bounds, v); return; }
    ZKOrig(void, f, v);
}
- (void)drawInteriorWithFrame:(NSRect)f inView:(NSView *)v { if (!sb_round_button(self, v) && !sb_scope_button(self, v)) ZKOrig(void, f, v); }
@end

@interface TPSScopeSeparator : NSView @end                     // SL's | between the places and Contents / File Name
@implementation TPSScopeSeparator
- (NSSize)intrinsicContentSize { return NSMakeSize(1, 17); }
- (void)drawRect:(NSRect)r { [sb_grey(146) setFill]; NSRectFill(self.bounds); }
@end

// Contents / File Name: the choice lives on the search controller; File Name re-queries with a names-only search
static char kNameOnlyKey, kFieldsKey;
static id sb_controller(NSView *slice) {
    id d = [slice respondsToSelector:@selector(delegate)] ? ((id (*)(id, SEL))objc_msgSend)(slice, @selector(delegate)) : nil;
    SEL up = NSSelectorFromString(@"updateQueryFromUIAndClearContent:"), sd = NSSelectorFromString(@"scopeSliceDelegate");
    for (int i = 0; i < 3 && d; i++) {
        if ([d respondsToSelector:up]) return d;
        d = [d respondsToSelector:sd] ? ((id (*)(id, SEL))objc_msgSend)(d, sd) : nil;
    }
    return nil;
}
@interface TPSScopeFieldTarget : NSObject @property (weak) NSView *slice; @property (weak) NSButton *contents, *name; @end
@implementation TPSScopeFieldTarget
- (void)pick:(NSButton *)b {
    BOOL nameOnly = b == self.name;
    self.contents.state = nameOnly ? NSControlStateValueOff : NSControlStateValueOn;
    self.name.state = nameOnly ? NSControlStateValueOn : NSControlStateValueOff;
    id c = sb_controller(self.slice);
    if (!c) { sb_log(@"no search controller for the slice"); return; }
    objc_setAssociatedObject(c, &kNameOnlyKey, @(nameOnly), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(c, NSSelectorFromString(@"updateQueryFromUIAndClearContent:"), YES);
}
@end
@interface TPSScopeFieldButton : NSButton @end               // AppKit doesn't route a programmatic recessed button's drawing through its cell
@implementation TPSScopeFieldButton
- (BOOL)wantsUpdateLayer { return NO; }
- (void)drawRect:(NSRect)r { [self.cell drawWithFrame:self.bounds inView:self]; }
@end
static Class sb_drawing_class(Class base) {                     // base + TPSScopeFieldButton's drawRect / wantsUpdateLayer
    NSString *name = [@"TPSScope_" stringByAppendingString:NSStringFromClass(base)];
    Class c = NSClassFromString(name);
    if (c) return c;
    c = objc_allocateClassPair(base, name.UTF8String, 0);
    if (!c) return nil;
    for (NSString *sel in @[@"drawRect:", @"wantsUpdateLayer"]) {
        Method m = class_getInstanceMethod(TPSScopeFieldButton.class, NSSelectorFromString(sel));
        class_addMethod(c, method_getName(m), method_getImplementation(m), method_getTypeEncoding(m));
    }
    objc_registerClassPair(c);
    return c;
}
static NSButton *sb_field_button(NSString *title, CGFloat width, TPSScopeFieldTarget *t) {
    NSButton *b = [[TPSScopeFieldButton alloc] initWithFrame:NSMakeRect(0, 0, width, 17)];
    objc_setAssociatedObject(b.cell, &kOursKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);    // drawn by the cell from the start (no AppKit subviews)
    b.title = title; b.target = t; b.action = @selector(pick:);
    b.bezelStyle = NSBezelStyleRecessed;
    [b setButtonType:NSButtonTypePushOnPushOff];
    b.font = sb_font();
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b.widthAnchor constraintEqualToConstant:width].active = YES;     // SL's nib: 70 / 75
    [b.heightAnchor constraintEqualToConstant:17].active = YES;
    return b;
}
static void sb_style(NSView *slice) {
    NSTextField *label = sb_ivar(slice, "_searchTextField");
    NSFont *bold = sb_font();
    if ([label isKindOfClass:NSTextField.class] && bold && ![label.font isEqual:bold]) {     // "Search:": SL's grey Lucida Bold, embossed
        label.font = bold; label.textColor = sb_grey(111); label.shadow = sb_shadow(YES, 0.5);
    }
    for (NSString *n in @[@"_saveButton", @"_plusMinusButton"]) {     // Save / +: drawn by their cells (a subclass of their own class)
        NSButton *b = sb_ivar(slice, n.UTF8String);
        if (![b isKindOfClass:NSButton.class] || [NSStringFromClass(object_getClass(b)) hasPrefix:@"TPSScope_"]) continue;
        SEL up = NSSelectorFromString(@"_updateSubviewsInView:includeTitleTextField:");
        if (b.subviews.count && [b.cell respondsToSelector:up]) ((void (*)(id, SEL, id, BOOL))objc_msgSend)(b.cell, up, b, YES);
        Class c = sb_drawing_class(object_getClass(b));
        if (c) { object_setClass(b, c); b.needsDisplay = YES; }
    }
    NSStackView *stack = sb_ivar(slice, "_stackView");
    NSView *group = sb_ivar(slice, "_axScopeRadioGroupView");
    if (![stack isKindOfClass:NSStackView.class] || !group || ![stack.arrangedSubviews containsObject:group]) return;
    TPSScopeFieldTarget *t = objc_getAssociatedObject(slice, &kFieldsKey);
    if (!t) {
        t = [TPSScopeFieldTarget new];
        t.slice = slice;
        t.contents = sb_field_button(@"Contents", 70, t);
        t.name = sb_field_button(@"File Name", 75, t);
        id c = sb_controller(slice);
        BOOL nameOnly = c && [objc_getAssociatedObject(c, &kNameOnlyKey) boolValue];
        t.contents.state = nameOnly ? NSControlStateValueOff : NSControlStateValueOn;
        t.name.state = nameOnly ? NSControlStateValueOn : NSControlStateValueOff;
        objc_setAssociatedObject(slice, &kFieldsKey, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        static BOOL dumped;
        if (!dumped) { dumped = YES; NSWindow *w = slice.window; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (w) tps_dump_window(w); }); }
    }
    if ([stack.arrangedSubviews containsObject:t.contents]) return;
    TPSScopeSeparator *sep = [[TPSScopeSeparator alloc] initWithFrame:NSMakeRect(0, 0, 1, 17)];
    NSUInteger i = [stack.arrangedSubviews indexOfObject:group] + 1;
    [stack insertArrangedSubview:sep atIndex:i];
    [stack insertArrangedSubview:t.contents atIndex:i + 1];
    [stack insertArrangedSubview:t.name atIndex:i + 2];
    [stack setCustomSpacing:13 afterView:group];                    // SL: the places, 13, |, 10, Contents, 8, File Name
    [stack setCustomSpacing:10 afterView:sep];
    [stack setCustomSpacing:8 afterView:t.contents];
}

@interface TPS_TSearchScopeSlice : NSView @end
@implementation TPS_TSearchScopeSlice
- (void)layout { ZKOrig(void); sb_style(self); }
@end

static NSString *sb_escape(NSString *s) {
    return [[[s stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""]
            stringByReplacingOccurrencesOfString:@"*" withString:@"\\*"];
}
@interface TPS_TSearchSliceController : NSViewController @end
@implementation TPS_TSearchSliceController
- (id)queryStringForSearchField {
    id q = ZKOrig(id);
    if (![objc_getAssociatedObject(self, &kNameOnlyKey) boolValue]) return q;
    NSSearchField *f = [self respondsToSelector:@selector(currentSearchField)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(currentSearchField)) : nil;
    SEL sg = NSSelectorFromString(@"suggestions");
    if ([f respondsToSelector:sg] && [((id (*)(id, SEL))objc_msgSend)(f, sg) count]) return q;      // tokens say what they match
    NSString *text = [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return text.length ? [NSString stringWithFormat:@"(kMDItemDisplayName == \"*%@*\"cd)", sb_escape(text)] : q;
}
@end

void scopebar_install(void) {
    BOOL cell = ZKSwizzle(TPS_NSButtonCell_scope, NSButtonCell);
    BOOL slice = objc_getClass("TSearchScopeSlice") && ZKSwizzle(TPS_TSearchScopeSlice, TSearchScopeSlice);
    BOOL ctrl = objc_getClass("TSearchSliceController") && ZKSwizzle(TPS_TSearchSliceController, TSearchSliceController);
    sb_log([NSString stringWithFormat:@"install: cell %@ slice %@ controller %@", cell ? @"OK" : @"FAILED", slice ? @"OK" : @"FAILED", ctrl ? @"OK" : @"FAILED"]);
}
