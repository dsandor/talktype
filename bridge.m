// bridge.m — macOS glue: menu bar item, overlay pill, global push-to-talk tap, text injection, settings.
// Compiled by cgo automatically (manual retain/release, no ARC).

#import <Cocoa/Cocoa.h>
#import <AVFoundation/AVFoundation.h>
#import <ApplicationServices/ApplicationServices.h>
#include <math.h>
#include <string.h>
#include <unistd.h>
#include "bridge.h"
#include "_cgo_export.h"

// Marks events we synthesize so our own tap ignores them.
#define TT_MAGIC 0x7474797065LL

// ---------------------------------------------------------------- menu bar

@interface TTDelegate : NSObject <NSWindowDelegate>
- (void)quit:(id)sender;
- (void)showSettings:(id)sender;
- (void)permMic:(id)sender;
- (void)permListen:(id)sender;
- (void)permAX:(id)sender;
- (void)saveSettings:(id)sender;
- (void)refreshPerms;
- (void)pillTick;
@end

static NSStatusItem *gItem = nil;
static NSMenuItem *gStateItem = nil;
static TTDelegate *gDelegate = nil;

// ---------------------------------------------------------------- settings UI

static NSWindow *gSettingsWin = nil;
static NSTextField *gMicStatus = nil;
static NSTextField *gListenStatus = nil;
static NSTextField *gAXStatus = nil;
static NSButton *gMicBtn = nil;
static NSButton *gListenBtn = nil;
static NSButton *gAXBtn = nil;
static NSTextField *gPermNote = nil;
static NSPopUpButton *gHotkeyPop = nil;
static NSPopUpButton *gOutputPop = nil;
static NSButton *gSoundsChk = nil;
static NSButton *gTrailingChk = nil;
static NSPopUpButton *gModelPop = nil;
static NSPopUpButton *gThreadsPop = nil;
static NSButton *gOverlayChk = nil;
static NSTimer *gPermTimer = nil;

static NSImage *symbol(NSString *name) {
    NSImage *img = [NSImage imageWithSystemSymbolName:name accessibilityDescription:@"TalkType"];
    [img setTemplate:YES];
    return img;
}

static NSTextField *makeLabel(NSString *text, BOOL bold) {
    NSTextField *tf = [[NSTextField alloc] initWithFrame:NSZeroRect];
    [tf setStringValue:text];
    [tf setBezeled:NO];
    [tf setDrawsBackground:NO];
    [tf setEditable:NO];
    [tf setSelectable:NO];
    if (bold) {
        [tf setFont:[NSFont boldSystemFontOfSize:13]];
    } else {
        [tf setFont:[NSFont systemFontOfSize:13]];
    }
    return tf;
}

static NSTextField *makeStatusLabel(void) {
    NSTextField *tf = makeLabel(@"—", NO);
    [tf setFont:[NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular]];
    return tf;
}

static void setStatusStyle(NSTextField *tf, BOOL ok, NSString *text) {
    [tf setStringValue:text];
    [tf setTextColor:ok ? [NSColor systemGreenColor] : [NSColor systemOrangeColor]];
}

static void refreshPermissionUI(void) {
    if (!gSettingsWin) return;

    int mic = tt_mic_status();
    BOOL micOK = mic == TT_MIC_AUTHORIZED;
    NSString *micText = @"Not determined";
    if (mic == TT_MIC_AUTHORIZED) micText = @"Granted ✓";
    else if (mic == TT_MIC_DENIED) micText = @"Denied";
    else if (mic == TT_MIC_RESTRICTED) micText = @"Restricted";
    setStatusStyle(gMicStatus, micOK, micText);
    [gMicBtn setTitle:micOK ? @"Open Settings" : (mic == TT_MIC_NOT_DETERMINED ? @"Request…" : @"Open Settings")];

    BOOL listenOK = tt_listen_trusted(0) != 0;
    setStatusStyle(gListenStatus, listenOK, listenOK ? @"Granted ✓" : @"Not granted");
    [gListenBtn setTitle:listenOK ? @"Open Settings" : @"Grant…"];

    BOOL axOK = tt_ax_trusted(0) != 0;
    setStatusStyle(gAXStatus, axOK, axOK ? @"Granted ✓" : @"Not granted");
    [gAXBtn setTitle:axOK ? @"Open Settings" : @"Grant…"];

    if (micOK && listenOK && axOK) {
        [gPermNote setStringValue:@"All permissions look good. Hold your hotkey to dictate."];
        [gPermNote setTextColor:[NSColor secondaryLabelColor]];
    } else {
        [gPermNote setStringValue:@"System Settings → Privacy: turn on Input Monitoring and Device Control and Data Access for TalkType, then quit TalkType from the menu bar and reopen it."];
        [gPermNote setTextColor:[NSColor systemOrangeColor]];
    }
}

static NSView *permRow(NSString *title, NSTextField **statusOut, NSButton **btnOut, SEL action, CGFloat y, CGFloat width) {
    NSView *row = [[NSView alloc] initWithFrame:NSMakeRect(0, y, width, 28)];

    NSTextField *name = makeLabel(title, NO);
    [name setFrame:NSMakeRect(0, 4, 168, 20)];
    [row addSubview:name];
    [name release];

    NSTextField *st = makeStatusLabel();
    [st setFrame:NSMakeRect(172, 4, 110, 20)];
    [row addSubview:st];
    *statusOut = st;

    NSButton *btn = [[NSButton alloc] initWithFrame:NSMakeRect(width - 120, 0, 120, 28)];
    [btn setBezelStyle:NSBezelStyleRounded];
    [btn setTitle:@"Grant…"];
    [btn setTarget:gDelegate];
    [btn setAction:action];
    [row addSubview:btn];
    *btnOut = btn;

    return row;
}

static void ensureSettingsWindow(void) {
    if (gSettingsWin) return;

    const CGFloat W = 420;
    const CGFloat H = 560;
    NSRect rect = NSMakeRect(0, 0, W, H);
    gSettingsWin = [[NSWindow alloc] initWithContentRect:rect
                                               styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
                                                 backing:NSBackingStoreBuffered
                                                   defer:NO];
    [gSettingsWin setTitle:@"TalkType Settings"];
    [gSettingsWin setReleasedWhenClosed:NO];
    [gSettingsWin setDelegate:gDelegate];
    [gSettingsWin center];

    NSView *content = [gSettingsWin contentView];
    CGFloat pad = 20;
    CGFloat y = H - pad - 20;
    CGFloat innerW = W - pad * 2;

    NSTextField *permTitle = makeLabel(@"Permissions", YES);
    [permTitle setFrame:NSMakeRect(pad, y, innerW, 20)];
    [content addSubview:permTitle];
    [permTitle release];
    y -= 36;

    NSView *micRow = permRow(@"Microphone", &gMicStatus, &gMicBtn, @selector(permMic:), y, innerW);
    [micRow setFrameOrigin:NSMakePoint(pad, y)];
    [content addSubview:micRow];
    [micRow release];
    y -= 34;

    NSView *listenRow = permRow(@"Input Monitoring", &gListenStatus, &gListenBtn, @selector(permListen:), y, innerW);
    [listenRow setFrameOrigin:NSMakePoint(pad, y)];
    [content addSubview:listenRow];
    [listenRow release];
    y -= 34;

    // System Settings → Privacy calls this "Device Control and Data Access"
    // (the top-level Accessibility pane is VoiceOver etc., not this).
    NSView *axRow = permRow(@"Device Control", &gAXStatus, &gAXBtn, @selector(permAX:), y, innerW);
    [axRow setFrameOrigin:NSMakePoint(pad, y)];
    [content addSubview:axRow];
    [axRow release];
    y -= 28;

    gPermNote = makeLabel(@"", NO);
    [gPermNote setFrame:NSMakeRect(pad, y - 36, innerW, 44)];
    [gPermNote setFont:[NSFont systemFontOfSize:11]];
    [[gPermNote cell] setWraps:YES];
    [content addSubview:gPermNote];
    y -= 56;

    NSBox *sep = [[NSBox alloc] initWithFrame:NSMakeRect(pad, y, innerW, 1)];
    [sep setBoxType:NSBoxSeparator];
    [content addSubview:sep];
    [sep release];
    y -= 28;

    NSTextField *hkTitle = makeLabel(@"Hotkey", YES);
    [hkTitle setFrame:NSMakeRect(pad, y, 80, 20)];
    [content addSubview:hkTitle];
    [hkTitle release];

    gHotkeyPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(pad + 90, y - 4, 200, 26) pullsDown:NO];
    NSArray *hotkeys = @[
        @"right_option", @"left_option", @"right_command",
        @"right_control", @"left_control", @"right_shift", @"fn"
    ];
    for (NSString *h in hotkeys) {
        NSString *label = [[h stringByReplacingOccurrencesOfString:@"_" withString:@" "] capitalizedString];
        if ([h isEqualToString:@"fn"]) label = @"fn / Globe";
        [gHotkeyPop addItemWithTitle:label];
        [[gHotkeyPop lastItem] setRepresentedObject:h];
    }
    [content addSubview:gHotkeyPop];
    y -= 36;

    NSTextField *outTitle = makeLabel(@"Output", YES);
    [outTitle setFrame:NSMakeRect(pad, y, 80, 20)];
    [content addSubview:outTitle];
    [outTitle release];

    gOutputPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(pad + 90, y - 4, 200, 26) pullsDown:NO];
    [gOutputPop addItemWithTitle:@"Paste (⌘V)"];
    [[gOutputPop lastItem] setRepresentedObject:@"paste"];
    [gOutputPop addItemWithTitle:@"Type (keystrokes)"];
    [[gOutputPop lastItem] setRepresentedObject:@"type"];
    [content addSubview:gOutputPop];
    y -= 36;

    NSTextField *modelTitle = makeLabel(@"Model", YES);
    [modelTitle setFrame:NSMakeRect(pad, y, 80, 20)];
    [content addSubview:modelTitle];
    [modelTitle release];

    // Keep ids in sync with the models list in models.go.
    gModelPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(pad + 90, y - 4, 280, 26) pullsDown:NO];
    [gModelPop addItemWithTitle:@"Parakeet v2 · English"];
    [[gModelPop lastItem] setRepresentedObject:@"parakeet-v2"];
    [gModelPop addItemWithTitle:@"Parakeet v3 · 25 languages"];
    [[gModelPop lastItem] setRepresentedObject:@"parakeet-v3"];
    [gModelPop addItemWithTitle:@"Whisper turbo · 99 languages"];
    [[gModelPop lastItem] setRepresentedObject:@"whisper-turbo"];
    [content addSubview:gModelPop];
    y -= 30;

    NSTextField *modelNote = makeLabel(@"A model that isn't on this Mac yet downloads when you save (several hundred MB). Progress shows in the menu bar.", NO);
    [modelNote setFrame:NSMakeRect(pad + 92, y - 14, innerW - 92, 30)];
    [modelNote setFont:[NSFont systemFontOfSize:11]];
    [modelNote setTextColor:[NSColor secondaryLabelColor]];
    [[modelNote cell] setWraps:YES];
    [content addSubview:modelNote];
    [modelNote release];
    y -= 46;

    NSTextField *thTitle = makeLabel(@"Threads", YES);
    [thTitle setFrame:NSMakeRect(pad, y, 80, 20)];
    [content addSubview:thTitle];
    [thTitle release];

    gThreadsPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(pad + 90, y - 4, 80, 26) pullsDown:NO];
    for (NSString *n in @[@"1", @"2", @"4", @"6", @"8"]) {
        [gThreadsPop addItemWithTitle:n];
    }
    [content addSubview:gThreadsPop];
    y -= 36;

    gSoundsChk = [[NSButton alloc] initWithFrame:NSMakeRect(pad, y, innerW, 24)];
    [gSoundsChk setButtonType:NSButtonTypeSwitch];
    [gSoundsChk setTitle:@"Play sounds when recording starts and stops"];
    [content addSubview:gSoundsChk];
    y -= 28;

    gTrailingChk = [[NSButton alloc] initWithFrame:NSMakeRect(pad, y, innerW, 24)];
    [gTrailingChk setButtonType:NSButtonTypeSwitch];
    [gTrailingChk setTitle:@"Add trailing space after each dictation"];
    [content addSubview:gTrailingChk];
    y -= 28;

    gOverlayChk = [[NSButton alloc] initWithFrame:NSMakeRect(pad, y, innerW, 24)];
    [gOverlayChk setButtonType:NSButtonTypeSwitch];
    [gOverlayChk setTitle:@"Show floating indicator while listening"];
    [content addSubview:gOverlayChk];
    y -= 40;

    NSButton *save = [[NSButton alloc] initWithFrame:NSMakeRect(W - pad - 100, pad - 4, 100, 32)];
    [save setBezelStyle:NSBezelStyleRounded];
    [save setTitle:@"Save"];
    [save setKeyEquivalent:@"\r"];
    [save setTarget:gDelegate];
    [save setAction:@selector(saveSettings:)];
    [content addSubview:save];
    [save release];
}

// ---------------------------------------------------------------- overlay pill
// A small floating capsule under the menu bar: live level bars while listening
// (red = push-to-talk, orange = hands-free), status text while busy.

#define TT_BARS 28
#define TT_PILL_BARS 0
#define TT_PILL_BARS_LOCKED 1
#define TT_PILL_TEXT 2

@interface TTPillView : NSView {
@public
    float levels[TT_BARS];
    int mode;
    NSString *text;
}
@end

static NSDictionary *pillTextAttrs(void) {
    return @{
        NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.88 alpha:1.0],
    };
}

@implementation TTPillView
- (BOOL)isOpaque { return NO; }
- (void)dealloc {
    [text release];
    [super dealloc];
}
- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = [self bounds];
    CGFloat radius = b.size.height / 2;
    [[NSColor colorWithCalibratedWhite:0.06 alpha:0.92] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:radius yRadius:radius] fill];

    if (mode == TT_PILL_TEXT) {
        NSString *s = text ? text : @"";
        NSDictionary *attrs = pillTextAttrs();
        NSSize sz = [s sizeWithAttributes:attrs];
        [s drawAtPoint:NSMakePoint(NSMidX(b) - sz.width / 2, NSMidY(b) - sz.height / 2) withAttributes:attrs];
        return;
    }

    [(mode == TT_PILL_BARS_LOCKED ? [NSColor systemOrangeColor] : [NSColor systemRedColor]) setFill];
    const CGFloat bw = 3, gap = 3;
    CGFloat total = TT_BARS * bw + (TT_BARS - 1) * gap;
    CGFloat x = NSMidX(b) - total / 2;
    CGFloat maxH = b.size.height - 14;
    for (int i = 0; i < TT_BARS; i++) {
        CGFloat h = 3 + (maxH - 3) * levels[i];
        NSRect r = NSMakeRect(x + i * (bw + gap), NSMidY(b) - h / 2, bw, h);
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:1.5 yRadius:1.5] fill];
    }
}
@end

static NSPanel *gPill = nil;
static TTPillView *gPillView = nil;
static NSTimer *gPillTimer = nil;
static int gOverlayOn = 1;

static void pillStopTimer(void) {
    if (gPillTimer) {
        [gPillTimer invalidate];
        gPillTimer = nil;
    }
}

static void pillTickImpl(void) {
    if (!gPillView) return;
    float v = sqrtf(fmaxf(goAudioLevel(), 0.0f)) * 1.8f; // speech peaks are small; lift them
    if (v > 1.0f) v = 1.0f;
    memmove(gPillView->levels, gPillView->levels + 1, sizeof(float) * (TT_BARS - 1));
    gPillView->levels[TT_BARS - 1] = v;
    [gPillView setNeedsDisplay:YES];
}

static void ensurePill(void) {
    if (gPill) return;
    NSRect r = NSMakeRect(0, 0, 220, 36);
    gPill = [[NSPanel alloc] initWithContentRect:r
                                       styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                         backing:NSBackingStoreBuffered
                                           defer:NO];
    [gPill setOpaque:NO];
    [gPill setBackgroundColor:[NSColor clearColor]];
    [gPill setHasShadow:YES];
    [gPill setLevel:NSStatusWindowLevel];
    [gPill setIgnoresMouseEvents:YES];
    [gPill setHidesOnDeactivate:NO];
    [gPill setReleasedWhenClosed:NO];
    [gPill setCollectionBehavior:(NSWindowCollectionBehaviorCanJoinAllSpaces |
                                  NSWindowCollectionBehaviorFullScreenAuxiliary |
                                  NSWindowCollectionBehaviorStationary |
                                  NSWindowCollectionBehaviorIgnoresCycle)];
    gPillView = [[TTPillView alloc] initWithFrame:r];
    [gPill setContentView:gPillView];
}

// Main thread only. Called from tt_set_status with every status change.
static void overlayUpdate(int state, NSString *label) {
    BOOL bars = (state == TT_RECORDING || state == TT_LOCKED);
    if (!gOverlayOn || !(bars || state == TT_BUSY)) {
        pillStopTimer();
        if (gPill) [gPill orderOut:nil];
        return;
    }
    ensurePill();

    CGFloat w = 220, h = 36;
    if (bars) {
        gPillView->mode = (state == TT_LOCKED) ? TT_PILL_BARS_LOCKED : TT_PILL_BARS;
        if (!gPillTimer) {
            memset(gPillView->levels, 0, sizeof(gPillView->levels));
            gPillTimer = [NSTimer timerWithTimeInterval:1.0 / 30.0
                                                 target:gDelegate
                                               selector:@selector(pillTick)
                                               userInfo:nil
                                                repeats:YES];
            [[NSRunLoop mainRunLoop] addTimer:gPillTimer forMode:NSRunLoopCommonModes];
        }
    } else {
        pillStopTimer();
        gPillView->mode = TT_PILL_TEXT;
        [gPillView->text release];
        gPillView->text = [label copy];
        CGFloat tw = ceil([label sizeWithAttributes:pillTextAttrs()].width) + 44;
        if (tw > w) w = tw;
    }

    NSScreen *screen = [NSScreen mainScreen];
    if (!screen) screen = [[NSScreen screens] firstObject];
    NSRect vf = [screen visibleFrame];
    [gPill setFrame:NSMakeRect(NSMidX(vf) - w / 2, NSMaxY(vf) - h - 10, w, h) display:YES];
    [gPillView setNeedsDisplay:YES];
    [gPill orderFrontRegardless];
}

void tt_set_overlay_enabled(int on) {
    dispatch_async(dispatch_get_main_queue(), ^{
        gOverlayOn = on;
        if (!on) {
            pillStopTimer();
            if (gPill) [gPill orderOut:nil];
        }
    });
}

@implementation TTDelegate
- (void)quit:(id)sender { [NSApp terminate:nil]; }
- (void)showSettings:(id)sender { goOpenSettings(); }
- (void)permMic:(id)sender {
    int mic = tt_mic_status();
    if (mic == TT_MIC_NOT_DETERMINED) {
        tt_request_mic();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            refreshPermissionUI();
        });
    } else {
        tt_open_privacy_settings("Microphone");
    }
}
- (void)permListen:(id)sender {
    if (!tt_listen_trusted(0)) {
        if (!tt_listen_trusted(1)) {
            tt_open_privacy_settings("ListenEvent");
        }
    } else {
        tt_open_privacy_settings("ListenEvent");
    }
    refreshPermissionUI();
}
- (void)permAX:(id)sender {
    if (!tt_ax_trusted(0)) {
        tt_ax_trusted(1);
        tt_open_privacy_settings("Accessibility");
    } else {
        tt_open_privacy_settings("Accessibility");
    }
    refreshPermissionUI();
}
- (void)saveSettings:(id)sender {
    NSString *hk = [[gHotkeyPop selectedItem] representedObject];
    NSString *out = [[gOutputPop selectedItem] representedObject];
    if (!hk) hk = @"right_option";
    if (!out) out = @"paste";
    int sounds = [gSoundsChk state] == NSControlStateValueOn ? 1 : 0;
    int trailing = [gTrailingChk state] == NSControlStateValueOn ? 1 : 0;
    int overlay = [gOverlayChk state] == NSControlStateValueOn ? 1 : 0;
    NSString *model = [[gModelPop selectedItem] representedObject];
    if (!model) model = @"custom";
    int threads = [[gThreadsPop titleOfSelectedItem] intValue];
    if (threads < 1) threads = 4;
    goApplySettings((char *)[hk UTF8String], (char *)[out UTF8String], (char *)[model UTF8String],
                    threads, sounds, trailing, overlay);
    [gSettingsWin close];
}
- (void)refreshPerms {
    refreshPermissionUI();
}
- (void)pillTick {
    pillTickImpl();
}
- (void)windowWillClose:(NSNotification *)notification {
    if (gPermTimer) {
        [gPermTimer invalidate];
        gPermTimer = nil;
    }
}
@end

void tt_settings_show(const char *hotkey, const char *output, const char *model, int threads,
                      int sounds, int trailing, int overlay) {
    @autoreleasepool {
        // Copy the C strings now: the caller frees them before the block below runs.
        NSString *hk = hotkey ? [NSString stringWithUTF8String:hotkey] : @"right_option";
        NSString *out = output ? [NSString stringWithUTF8String:output] : @"paste";
        NSString *mdl = model ? [NSString stringWithUTF8String:model] : @"parakeet-v2";
        dispatch_async(dispatch_get_main_queue(), ^{
            ensureSettingsWindow();

            // Model: a hand-edited model_dir shows up as an extra "Custom" entry.
            NSInteger customIdx = [gModelPop indexOfItemWithRepresentedObject:@"custom"];
            if (customIdx >= 0) [gModelPop removeItemAtIndex:customIdx];
            NSInteger mdlIdx = [gModelPop indexOfItemWithRepresentedObject:mdl];
            if (mdlIdx < 0) {
                [gModelPop addItemWithTitle:@"Custom (from config.json)"];
                [[gModelPop lastItem] setRepresentedObject:@"custom"];
                mdlIdx = [gModelPop numberOfItems] - 1;
            }
            [gModelPop selectItemAtIndex:mdlIdx];

            NSString *th = [NSString stringWithFormat:@"%d", threads];
            if ([gThreadsPop indexOfItemWithTitle:th] < 0) [gThreadsPop addItemWithTitle:th];
            [gThreadsPop selectItemWithTitle:th];
            [gOverlayChk setState:overlay ? NSControlStateValueOn : NSControlStateValueOff];

            NSInteger hkIdx = 0;
            for (NSInteger i = 0; i < [gHotkeyPop numberOfItems]; i++) {
                if ([[[gHotkeyPop itemAtIndex:i] representedObject] isEqualToString:hk]) {
                    hkIdx = i;
                    break;
                }
            }
            [gHotkeyPop selectItemAtIndex:hkIdx];

            NSInteger outIdx = [out isEqualToString:@"type"] ? 1 : 0;
            [gOutputPop selectItemAtIndex:outIdx];

            [gSoundsChk setState:sounds ? NSControlStateValueOn : NSControlStateValueOff];
            [gTrailingChk setState:trailing ? NSControlStateValueOn : NSControlStateValueOff];

            refreshPermissionUI();

            if (gPermTimer) {
                [gPermTimer invalidate];
                gPermTimer = nil;
            }
            gPermTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                          target:gDelegate
                                                        selector:@selector(refreshPerms)
                                                        userInfo:nil
                                                         repeats:YES];

            [NSApp activateIgnoringOtherApps:YES];
            [gSettingsWin makeKeyAndOrderFront:nil];
        });
    }
}

void tt_app_init(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

        gDelegate = [[TTDelegate alloc] init];
        gItem = [[[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength] retain];
        gItem.button.image = symbol(@"mic");

        NSMenu *menu = [[NSMenu alloc] initWithTitle:@"TalkType"];
        gStateItem = [[NSMenuItem alloc] initWithTitle:@"Starting…" action:nil keyEquivalent:@""];
        [gStateItem setEnabled:NO];
        [menu addItem:gStateItem];
        [menu addItem:[NSMenuItem separatorItem]];

        NSMenuItem *settings = [[[NSMenuItem alloc] initWithTitle:@"Settings…"
                                                           action:@selector(showSettings:)
                                                    keyEquivalent:@","] autorelease];
        settings.target = gDelegate;
        [menu addItem:settings];
        [menu addItem:[NSMenuItem separatorItem]];

        NSMenuItem *quit = [[[NSMenuItem alloc] initWithTitle:@"Quit TalkType"
                                                       action:@selector(quit:)
                                                keyEquivalent:@"q"] autorelease];
        quit.target = gDelegate;
        [menu addItem:quit];
        gItem.menu = menu;
        [menu release];
    }
}

void tt_app_run(void) { [NSApp run]; }

void tt_set_status(int state, const char *label) {
    @autoreleasepool {
        NSString *text = label ? [NSString stringWithUTF8String:label] : @"";
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *name = @"mic";
            NSColor *tint = nil;
            switch (state) {
                case TT_RECORDING: name = @"mic.fill"; tint = [NSColor systemRedColor]; break;
                case TT_LOCKED:    name = @"mic.fill"; tint = [NSColor systemOrangeColor]; break;
                case TT_BUSY:      name = @"waveform"; break;
                case TT_ERROR:     name = @"mic.slash"; tint = [NSColor systemYellowColor]; break;
            }
            NSImage *img = symbol(name);
            if (tint) [img setTemplate:NO];
            gItem.button.image = img;
            gItem.button.contentTintColor = tint;
            gStateItem.title = text;
            overlayUpdate(state, text);
        });
    }
}

void tt_play_sound(const char *name) {
    @autoreleasepool {
        NSString *n = [NSString stringWithUTF8String:name];
        dispatch_async(dispatch_get_main_queue(), ^{
            NSSound *s = [NSSound soundNamed:n];
            [s stop];
            [s play];
        });
    }
}

// ------------------------------------------------------------- permissions

int tt_ax_trusted(int prompt) {
    @autoreleasepool {
        NSDictionary *opts = @{(__bridge id)kAXTrustedCheckOptionPrompt: @(prompt ? YES : NO)};
        return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts) ? 1 : 0;
    }
}

int tt_listen_trusted(int prompt) {
    if (CGPreflightListenEventAccess()) return 1;
    if (prompt) return CGRequestListenEventAccess() ? 1 : 0;
    return 0;
}

void tt_request_mic(void) {
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] == AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{ refreshPermissionUI(); });
        }];
    }
}

int tt_mic_status(void) {
    AVAuthorizationStatus s = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    switch (s) {
        case AVAuthorizationStatusAuthorized: return TT_MIC_AUTHORIZED;
        case AVAuthorizationStatusDenied: return TT_MIC_DENIED;
        case AVAuthorizationStatusRestricted: return TT_MIC_RESTRICTED;
        default: return TT_MIC_NOT_DETERMINED;
    }
}

void tt_open_privacy_settings(const char *pane) {
    @autoreleasepool {
        // pane: Accessibility | ListenEvent | Microphone
        // Prefer the Ventura+ System Settings URL first: the legacy
        // com.apple.preference.security link often "opens" Settings without
        // jumping to the right pane, which looks like Grant… did nothing.
        NSString *p = pane ? [NSString stringWithUTF8String:pane] : @"Accessibility";
        NSArray *urls = @[
            [NSString stringWithFormat:
                @"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_%@", p],
            [NSString stringWithFormat:
                @"x-apple.systempreferences:com.apple.preference.security?Privacy_%@", p],
        ];
        for (NSString *urlStr in urls) {
            if ([[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:urlStr]]) break;
        }
    }
}

// ------------------------------------------------------------ hotkey tap

static CFMachPortRef gTap = NULL;
static CGKeyCode gKey = 61;          // right option
static CGEventFlags gMask = 0x40;    // NX_DEVICERALTKEYMASK
static int gDown = 0;

static CGEventRef tapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (gTap) CGEventTapEnable(gTap, true);
        return event;
    }
    if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == TT_MAGIC) return event;

    if (type == kCGEventFlagsChanged) {
        CGKeyCode kc = (CGKeyCode)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        if (kc == gKey) {
            int down = (CGEventGetFlags(event) & gMask) != 0;
            if (down != gDown) {
                gDown = down;
                goHotkey(down);
            }
        } else if (gDown) {
            goOtherKey(); // another modifier while holding = probably a shortcut
        }
    } else if (type == kCGEventKeyDown && gDown) {
        goOtherKey();     // e.g. Option+E for an accent: cancel dictation
    }
    return event;
}

int tt_start_hotkey_tap(int keycode, uint64_t flagMask) {
    gKey = (CGKeyCode)keycode;
    gMask = (CGEventFlags)flagMask;
    gDown = 0;
    if (gTap) {
        CGEventTapEnable(gTap, true);
        return 0;
    }
    CGEventMask mask = CGEventMaskBit(kCGEventFlagsChanged) | CGEventMaskBit(kCGEventKeyDown);
    gTap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly,
                            mask, tapCallback, NULL);
    if (!gTap) return -1;
    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, gTap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopCommonModes);
    CFRelease(src);
    CGEventTapEnable(gTap, true);
    return 0;
}

void tt_set_hotkey(int keycode, uint64_t flagMask) {
    gKey = (CGKeyCode)keycode;
    gMask = (CGEventFlags)flagMask;
    gDown = 0;
}

// ------------------------------------------------------------ text output

static void postKey(CGEventSourceRef src, CGKeyCode key, CGEventFlags flags, const UniChar *chars, UniCharCount n) {
    CGEventRef down = CGEventCreateKeyboardEvent(src, key, true);
    CGEventRef up = CGEventCreateKeyboardEvent(src, key, false);
    CGEventSetFlags(down, flags);
    CGEventSetFlags(up, flags);
    if (chars && n > 0) {
        CGEventKeyboardSetUnicodeString(down, n, chars);
        CGEventKeyboardSetUnicodeString(up, n, chars);
    }
    CGEventSetIntegerValueField(down, kCGEventSourceUserData, TT_MAGIC);
    CGEventSetIntegerValueField(up, kCGEventSourceUserData, TT_MAGIC);
    CGEventPost(kCGHIDEventTap, down);
    CGEventPost(kCGHIDEventTap, up);
    CFRelease(down);
    CFRelease(up);
}

void tt_type_text(const char *utf8) {
    @autoreleasepool {
        NSString *s = [NSString stringWithUTF8String:utf8];
        if (!s) return;
        CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStatePrivate);
        NSUInteger len = [s length], i = 0;
        UniChar buf[64];
        while (i < len) {
            // Pack whole grapheme clusters, ~16 UTF-16 units per event.
            NSUInteger count = 0, j = i;
            while (j < len) {
                NSRange r = [s rangeOfComposedCharacterSequenceAtIndex:j];
                if (count > 0 && count + r.length > 16) break;
                NSUInteger take = MIN(r.length, (NSUInteger)64 - count);
                [s getCharacters:buf + count range:NSMakeRange(r.location, take)];
                count += take;
                j = NSMaxRange(r);
                if (count >= 16) break;
            }
            postKey(src, 0, 0, buf, count);
            i = j;
            usleep(4000);
        }
        if (src) CFRelease(src);
    }
}

void tt_paste_text(const char *utf8, int restoreMs) {
    @autoreleasepool {
        NSString *s = [NSString stringWithUTF8String:utf8];
        if (!s) return;
        NSPasteboard *pb = [NSPasteboard generalPasteboard];

        // Save every item/type currently on the clipboard (text, images, files…).
        NSMutableArray *saved = [NSMutableArray array];
        for (NSPasteboardItem *item in [pb pasteboardItems]) {
            NSPasteboardItem *copy = [[[NSPasteboardItem alloc] init] autorelease];
            for (NSString *type in [item types]) {
                NSData *d = [item dataForType:type];
                if (d) [copy setData:d forType:type];
            }
            [saved addObject:copy];
        }

        [pb clearContents];
        [pb setString:s forType:NSPasteboardTypeString];
        usleep(20000);

        CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStatePrivate);
        postKey(src, 9 /* kVK_ANSI_V */, kCGEventFlagMaskCommand, NULL, 0);
        if (src) CFRelease(src);

        if (restoreMs > 0) {
            usleep((useconds_t)restoreMs * 1000);
            [pb clearContents];
            if ([saved count] > 0) [pb writeObjects:saved];
        }
    }
}
