// Mouse Scroll CLI
//
// Derived from Scroll Reverser <https://pilotmoon.com/scrollreverser/>.
// Original work copyright 2011 Nicholas Moore.
// Licensed under the Apache License 2.0. See LICENSE and NOTICE.
//
// This file has been modified for a minimal command-line implementation.

#include <ApplicationServices/ApplicationServices.h>
#include <AppKit/AppKit.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

typedef enum {
    ModePlain,
    ModeMouseWindows
} Mode;

typedef enum {
    SourceMouse,
    SourceTrackpad
} ScrollSource;

typedef struct {
    bool reverse_vertical;
    bool reverse_horizontal;
    bool dry_run;
    Mode mode;
    uint64_t last_touch_time;
    NSUInteger touching;
    ScrollSource last_source;
} Options;

#define MILLISECOND ((uint64_t)1000000)

static CFRunLoopRef g_run_loop = NULL;
static CFMachPortRef g_scroll_tap = NULL;
static CFMachPortRef g_gesture_tap = NULL;

static uint64_t nanoseconds_now(void)
{
    static mach_timebase_info_data_t info = {0};
    if (info.denom == 0) {
        mach_timebase_info(&info);
    }

    uint64_t time = mach_absolute_time();
    time *= info.numer;
    time /= info.denom;
    return time;
}

static bool event_is_normal_phase(CGEventRef event)
{
    NSEvent *ns_event = [NSEvent eventWithCGEvent:event];
    return [ns_event momentumPhase] == 0;
}

static void print_usage(FILE *stream)
{
    fprintf(stream,
            "Usage: mouse-scroll-cli [--vertical|--horizontal|--both|--mouse-windows] [--dry-run]\n"
            "\n"
            "A minimal macOS scroll-direction CLI. It runs in the foreground and reverses\n"
            "scroll wheel events until interrupted with Ctrl-C.\n"
            "\n"
            "Options:\n"
            "  --vertical    Reverse vertical scrolling only (default)\n"
            "  --horizontal  Reverse horizontal scrolling only\n"
            "  --both        Reverse vertical and horizontal scrolling\n"
            "  --mouse-windows\n"
            "                Keep trackpad natural scrolling, reverse mouse wheel vertically\n"
            "  --dry-run     Parse options and exit without installing an event tap\n"
            "  --help        Show this help text\n");
}

static int parse_options(int argc, const char *argv[], Options *options)
{
    options->reverse_vertical = true;
    options->reverse_horizontal = false;
    options->dry_run = false;
    options->mode = ModePlain;
    options->last_touch_time = 0;
    options->touching = 0;
    options->last_source = SourceMouse;

    for (int i = 1; i < argc; i++) {
        const char *arg = argv[i];
        if (strcmp(arg, "--help") == 0 || strcmp(arg, "-h") == 0) {
            print_usage(stdout);
            return 1;
        }
        if (strcmp(arg, "--vertical") == 0) {
            options->reverse_vertical = true;
            options->reverse_horizontal = false;
        } else if (strcmp(arg, "--horizontal") == 0) {
            options->reverse_vertical = false;
            options->reverse_horizontal = true;
        } else if (strcmp(arg, "--both") == 0) {
            options->reverse_vertical = true;
            options->reverse_horizontal = true;
            options->mode = ModePlain;
        } else if (strcmp(arg, "--mouse-windows") == 0) {
            options->reverse_vertical = true;
            options->reverse_horizontal = false;
            options->mode = ModeMouseWindows;
        } else if (strcmp(arg, "--dry-run") == 0) {
            options->dry_run = true;
        } else {
            fprintf(stderr, "unknown option: %s\n\n", arg);
            print_usage(stderr);
            return -1;
        }
    }

    return 0;
}

static ScrollSource source_for_scroll_event(CGEventRef event, Options *options)
{
    if (options->mode != ModeMouseWindows) {
        return SourceMouse;
    }

    const bool continuous = !!CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous);
    const uint64_t elapsed = nanoseconds_now() - options->last_touch_time;
    const NSUInteger touching = options->touching;
    options->touching = 0;

    if (!continuous) {
        options->last_source = SourceMouse;
        return SourceMouse;
    }

    if (touching >= 2 && elapsed < (MILLISECOND * 222)) {
        options->last_source = SourceTrackpad;
        return SourceTrackpad;
    }

    if (event_is_normal_phase(event) && elapsed > (MILLISECOND * 333)) {
        options->last_source = SourceMouse;
        return SourceMouse;
    }

    return options->last_source;
}

static CGEventRef scroll_callback(CGEventTapProxy proxy,
                                  CGEventType type,
                                  CGEventRef event,
                                  void *user_info)
{
    (void)proxy;

    Options *options = (Options *)user_info;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (g_scroll_tap) {
            CGEventTapEnable(g_scroll_tap, true);
        }
        if (g_gesture_tap) {
            CGEventTapEnable(g_gesture_tap, true);
        }
        return event;
    }

    if (type == (CGEventType)NSEventTypeGesture) {
        NSEvent *ns_event = [NSEvent eventWithCGEvent:event];
        NSUInteger touching = [[ns_event touchesMatchingPhase:NSTouchPhaseTouching inView:nil] count];
        if (touching >= 2) {
            options->last_touch_time = nanoseconds_now();
            if (touching > options->touching) {
                options->touching = touching;
            }
        }
        return event;
    }

    if (type != kCGEventScrollWheel) {
        return event;
    }

    ScrollSource source = source_for_scroll_event(event, options);
    bool reverse_vertical = options->reverse_vertical;
    bool reverse_horizontal = options->reverse_horizontal;

    if (options->mode == ModeMouseWindows && source == SourceTrackpad) {
        reverse_vertical = false;
        reverse_horizontal = false;
    }

    if (reverse_vertical) {
        int64_t delta = CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1);
        int64_t point_delta = CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1);
        double fixed_delta = CGEventGetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis1);
        CGEventSetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1, -delta);
        CGEventSetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1, -point_delta);
        CGEventSetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis1, -fixed_delta);
    }

    if (reverse_horizontal) {
        int64_t delta = CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2);
        int64_t point_delta = CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2);
        double fixed_delta = CGEventGetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis2);
        CGEventSetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2, -delta);
        CGEventSetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2, -point_delta);
        CGEventSetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis2, -fixed_delta);
    }

    return event;
}

static void stop_run_loop(int signal_number)
{
    (void)signal_number;
    if (g_run_loop) {
        CFRunLoopStop(g_run_loop);
    }
}

int main(int argc, const char *argv[])
{
    Options options;
    int parse_result = parse_options(argc, argv, &options);
    if (parse_result > 0) {
        return 0;
    }
    if (parse_result < 0) {
        return 2;
    }

    if (options.mode == ModeMouseWindows) {
        printf("mouse-scroll-cli: mode=mouse-windows trackpad=natural mouse=windows\n");
    } else {
        printf("mouse-scroll-cli: vertical=%s horizontal=%s\n",
               options.reverse_vertical ? "on" : "off",
               options.reverse_horizontal ? "on" : "off");
    }

    if (options.dry_run) {
        return 0;
    }

    const void *keys[] = { kAXTrustedCheckOptionPrompt };
    const void *values[] = { kCFBooleanTrue };
    CFDictionaryRef prompt_options = CFDictionaryCreate(kCFAllocatorDefault,
                                                        keys,
                                                        values,
                                                        1,
                                                        &kCFTypeDictionaryKeyCallBacks,
                                                        &kCFTypeDictionaryValueCallBacks);
    bool trusted = AXIsProcessTrustedWithOptions(prompt_options);
    CFRelease(prompt_options);
    if (!trusted) {
        fprintf(stderr,
                "Accessibility permission is required. Grant permission in System Settings,\n"
                "then run this command again.\n");
        return 3;
    }

    CFMachPortRef scroll_tap = CGEventTapCreate(kCGSessionEventTap,
                                                kCGTailAppendEventTap,
                                                kCGEventTapOptionDefault,
                                                CGEventMaskBit(kCGEventScrollWheel),
                                                scroll_callback,
                                                &options);
    if (!scroll_tap) {
        fprintf(stderr,
                "failed to create event tap. Check Accessibility/Input Monitoring permissions.\n");
        return 4;
    }
    g_scroll_tap = scroll_tap;

    CFMachPortRef gesture_tap = NULL;
    CFRunLoopSourceRef gesture_source = NULL;
    if (options.mode == ModeMouseWindows) {
        gesture_tap = CGEventTapCreate(kCGSessionEventTap,
                                       kCGTailAppendEventTap,
                                       kCGEventTapOptionListenOnly,
                                       NSEventMaskGesture,
                                       scroll_callback,
                                       &options);
        if (!gesture_tap) {
            CFRelease(scroll_tap);
            fprintf(stderr,
                    "failed to create gesture event tap. Check Input Monitoring permissions.\n");
            return 4;
        }
        g_gesture_tap = gesture_tap;
    }

    CFRunLoopSourceRef scroll_source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, scroll_tap, 0);
    if (!scroll_source) {
        if (gesture_tap) {
            CFRelease(gesture_tap);
        }
        CFRelease(scroll_tap);
        fprintf(stderr, "failed to create run loop source.\n");
        return 5;
    }

    if (gesture_tap) {
        gesture_source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, gesture_tap, 0);
        if (!gesture_source) {
            CFRelease(scroll_source);
            CFRelease(gesture_tap);
            CFRelease(scroll_tap);
            fprintf(stderr, "failed to create gesture run loop source.\n");
            return 5;
        }
    }

    signal(SIGINT, stop_run_loop);
    signal(SIGTERM, stop_run_loop);

    g_run_loop = CFRunLoopGetCurrent();
    CFRunLoopAddSource(g_run_loop, scroll_source, kCFRunLoopCommonModes);
    CGEventTapEnable(scroll_tap, true);
    if (gesture_source) {
        CFRunLoopAddSource(g_run_loop, gesture_source, kCFRunLoopCommonModes);
        CGEventTapEnable(gesture_tap, true);
    }
    printf("mouse-scroll-cli: running. Press Ctrl-C to stop.\n");
    CFRunLoopRun();

    if (gesture_source) {
        CFRunLoopRemoveSource(g_run_loop, gesture_source, kCFRunLoopCommonModes);
        CFRelease(gesture_source);
    }
    if (gesture_tap) {
        CFMachPortInvalidate(gesture_tap);
        CFRelease(gesture_tap);
    }
    CFRunLoopRemoveSource(g_run_loop, scroll_source, kCFRunLoopCommonModes);
    CFRelease(scroll_source);
    CFMachPortInvalidate(scroll_tap);
    CFRelease(scroll_tap);
    g_gesture_tap = NULL;
    g_scroll_tap = NULL;
    g_run_loop = NULL;
    printf("mouse-scroll-cli: stopped.\n");
    return 0;
}
