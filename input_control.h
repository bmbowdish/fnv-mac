// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// Script control of the keyboard and mouse (input_control.c).
#pragma once

#define FNV_INPUT_KEYS 264   // 0-255 DIK scan codes, 256-263 mouse buttons 0-7
enum { FNV_INPUT_HOLD = 0, FNV_INPUT_TAP = 1, FNV_INPUT_DISABLE = 2 };

void fnv_input_control(int key, int what, int on);   // what: FNV_INPUT_*; on: hold/release, disable/enable
int fnv_input_disabled(int key);
int fnv_input_state(int key, int flags);   // IsKeyPressed's flags: 1 the game's view, 2 the user's, 4 the scripts'

