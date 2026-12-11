// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// Script control of the keyboard and mouse: NVSE's TapKey, HoldKey and DisableKey, and IsKeyPressed's flags, which
// the script extension (extension/, FNV-Mac-Extension) implements on these functions. It changes what the game reads
// through DirectInput by way of the runtime's input filter (rt_game.dinput_filter, set in game.c).
//
// Keys 0-255 are DIK scan codes, 256-263 mouse buttons 0-7. A held key reads as down; a tap reads as down for the
// next two state reads and queues a press and a release; a disabled key reads as up and its events are dropped.
#include <pthread.h>
#include <stdint.h>
#include "rt32.h"
#include "input_control.h"

#define KEY_DOWN 0x80   // a pressed key or button in DirectInput's state
#define MOUSE_BUTTON0 256
#define TAP_READS 2   // state reads a tapped key stays down for
// rt_keys (cocoa32.m): the user's keys and mouse buttons by Windows virtual-key code
extern uint8_t rt_keys[256];
static const int mouse_button_vk[8] = { 1, 2, 4, 3, 5, 6, 7, 8 };   // VK_LBUTTON, VK_RBUTTON, VK_MBUTTON, ...

static uint8_t held[FNV_INPUT_KEYS];   // KEY_DOWN or 0
static uint8_t taps_left[FNV_INPUT_KEYS];
static uint8_t disabled[FNV_INPUT_KEYS];
// Guards the three arrays. The filter functions run with dinput8's own lock held and take this one inside it; the
// control functions never hold this one while calling into dinput8, so the two can't deadlock.
static pthread_mutex_t control_mutex = PTHREAD_MUTEX_INITIALIZER;

void fnv_input_control(int key, int what, int on) {
    if (key < 0 || key >= FNV_INPUT_KEYS)
        return;
    pthread_mutex_lock(&control_mutex);
    if (what == FNV_INPUT_HOLD)
        held[key] = on ? KEY_DOWN : 0;
    else if (what == FNV_INPUT_TAP)
        taps_left[key] = TAP_READS;
    else
        disabled[key] = on != 0;
    pthread_mutex_unlock(&control_mutex);
    if (what == FNV_INPUT_TAP && key < MOUSE_BUTTON0) {
        // a game that reads buffered events sees the tap as a press and a release
        rt_dinput_queue_key_event((uint8_t)key, 1);
        rt_dinput_queue_key_event((uint8_t)key, 0);
    }
}

int fnv_input_disabled(int key) {
    return key >= 0 && key < FNV_INPUT_KEYS && disabled[key];
}

// flags (NVSE's IsKeyPressed): 1 what the game sees (the user's keys and the scripts' held and tapped ones, less the
// disabled ones), 2 the user's own, 4 the scripts' held and tapped ones; 8 and 16 count a disabled key as it would be
// if it weren't. 0 means 1.
int fnv_input_state(int key, int flags) {
    if (key < 0 || key >= FNV_INPUT_KEYS)
        return 0;
    int user;
    if (key < MOUSE_BUTTON0)
        user = rt_dinput_key_down(key);
    else
        user = rt_keys[mouse_button_vk[key - MOUSE_BUTTON0]] != 0;
    int script = held[key] || taps_left[key];
    int off = disabled[key] && !(flags & 0x18);
    if (!flags)
        flags = 1;
    if ((flags & 1) && (user || script) && !off)
        return 1;
    if ((flags & 2) && user)
        return 1;
    return (flags & 4) && script;
}

// ---- the runtime's input filter ----

static void keyboard_state(uint8_t keys[256]) {
    pthread_mutex_lock(&control_mutex);
    for (int k = 0; k < 256; k++) {
        uint8_t value = keys[k] | held[k];
        if (taps_left[k]) {
            value |= KEY_DOWN;
            taps_left[k]--;
        }
        keys[k] = disabled[k] ? 0 : value;
    }
    pthread_mutex_unlock(&control_mutex);
}

static uint8_t mouse_button(int button, uint8_t state) {
    int key = MOUSE_BUTTON0 + button;
    if (button < 0 || key >= FNV_INPUT_KEYS)
        return state;
    if (disabled[key])
        return 0;
    return state | held[key];
}

static int key_event_visible(uint8_t dik) {
    return !disabled[dik];
}

const RtDinputFilter fnv_input_filter = { keyboard_state, mouse_button, key_event_visible };
