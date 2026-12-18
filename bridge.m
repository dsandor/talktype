// bridge.m — macOS glue: menu bar item, global push-to-talk tap, text injection, settings.
// Compiled by cgo automatically (manual retain/release, no ARC).

#import <Cocoa/Cocoa.h>
#import <AVFoundation/AVFoundation.h>
#import <ApplicationServices/ApplicationServices.h>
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
        [gPermNote setStringValue:@"After granting permissions, quit TalkType from the menu bar and reopen it so they take effect."];
        [gPermNote setTextColor:[NSColor systemOrangeColor]];
    }
}

static NSView *permRow(NSString *title, NSTextField **statusOut, NSButton **btnOut, SEL action, CGFloat y, CGFloat width) {
    NSView *row = [[NSView alloc] initWithFrame:NSMakeRect(0, y, width, 28)];

    NSTextField *name = makeLabel(title, NO);
    [name setFrame:NSMakeRect(0, 4, 140, 20)];
    [row addSubview:name];
    [name release];

    NSTextField *st = makeStatusLabel();
    [st setFrame:NSMakeRect(150, 4, 130, 20)];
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
    const CGFloat H = 420;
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

    NSView *axRow = permRow(@"Accessibility", &gAXStatus, &gAXBtn, @selector(permAX:), y, innerW);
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

    gSoundsChk = [[NSButton alloc] initWithFrame:NSMakeRect(pad, y, innerW, 24)];
    [gSoundsChk setButtonType:NSButtonTypeSwitch];
    [gSoundsChk setTitle:@"Play sounds when recording starts and stops"];
    [content addSubview:gSoundsChk];
    y -= 28;

    gTrailingChk = [[NSButton alloc] initWithFrame:NSMakeRect(pad, y, innerW, 24)];
    [gTrailingChk setButtonType:NSButtonTypeSwitch];
    [gTrailingChk setTitle:@"Add trailing space after each dictation"];
    [content addSubview:gTrailingChk];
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
    goApplySettings((char *)[hk UTF8String], (char *)[out UTF8String], sounds, trailing);
    [gSettingsWin close];
}
- (void)refreshPerms {
    refreshPermissionUI();
}
- (void)windowWillClose:(NSNotification *)notification {
    if (gPermTimer) {
        [gPermTimer invalidate];
        gPermTimer = nil;
    }
}
@end

void tt_settings_show(const char *hotkey, const char *output, int sounds, int trailing) {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            ensureSettingsWindow();

            NSString *hk = hotkey ? [NSString stringWithUTF8String:hotkey] : @"right_option";
            NSString *out = output ? [NSString stringWithUTF8String:output] : @"paste";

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
        NSString *p = pane ? [NSString stringWithUTF8String:pane] : @"Accessibility";
        NSString *urlStr = [NSString stringWithFormat:
            @"x-apple.systempreferences:com.apple.preference.security?Privacy_%@", p];
        NSURL *url = [NSURL URLWithString:urlStr];
        if (![[NSWorkspace sharedWorkspace] openURL:url]) {
            // macOS 13+ fallback deep link style
            NSString *alt = [NSString stringWithFormat:
                @"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_%@", p];
            [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:alt]];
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
