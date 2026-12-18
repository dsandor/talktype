// bridge.h — C interface to the macOS pieces (menu bar, hotkey tap, typing).
#ifndef TALKTYPE_BRIDGE_H
#define TALKTYPE_BRIDGE_H

#include <stdint.h>

// Status values for the menu bar icon.
#define TT_IDLE 0
#define TT_RECORDING 1
#define TT_BUSY 2
#define TT_LOCKED 3
#define TT_ERROR 4

// Microphone authorization (matches AVAuthorizationStatus).
#define TT_MIC_NOT_DETERMINED 0
#define TT_MIC_RESTRICTED 1
#define TT_MIC_DENIED 2
#define TT_MIC_AUTHORIZED 3

void tt_app_init(void);                       // NSApplication + menu bar item (main thread)
void tt_app_run(void);                        // blocks forever (main thread)
void tt_set_status(int state, const char *label);
void tt_play_sound(const char *name);

int  tt_ax_trusted(int prompt);               // Accessibility (needed to type/paste)
int  tt_listen_trusted(int prompt);           // Input Monitoring (needed to see the hotkey)
void tt_request_mic(void);                    // triggers the microphone prompt early
int  tt_mic_status(void);                     // TT_MIC_* 
void tt_open_privacy_settings(const char *pane); // "Accessibility" | "ListenEvent" | "Microphone"

int  tt_start_hotkey_tap(int keycode, uint64_t flagMask); // 0 on success
void tt_set_hotkey(int keycode, uint64_t flagMask);       // update key while tap is running

void tt_type_text(const char *utf8);          // synthesize unicode keystrokes
void tt_paste_text(const char *utf8, int restoreMs); // clipboard + Cmd+V, then restore

// Settings window: Go calls tt_settings_show with current values; Save calls back into Go.
void tt_settings_show(const char *hotkey, const char *output, const char *model, int threads,
                      int sounds, int trailing, int overlay);

// Floating indicator near the top of the screen: live level bars while listening,
// status text while transcribing / downloading. Driven by tt_set_status.
void tt_set_overlay_enabled(int on);

#endif
