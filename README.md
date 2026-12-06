# Fallout: New Vegas for Apple Silicon Macs

A native Apple Silicon port of Fallout: New Vegas (PC version 1.4.0.525). `FalloutNV.exe` and the DLLs it ships with
are translated ahead of time to C by [Recomp-Framework](https://github.com/bmbowdish/Recomp-Framework)'s 32-bit
Windows target, compiled for arm64 and linked with a native runtime: Direct3D 9 on Metal, DirectSound and DirectShow
on CoreAudio, DirectInput on Cocoa. No emulator, Rosetta or Wine runs with the game.

- **Work in progress.** The game runs; not everything is finished, and script extender support is partial.
- **You need your own copy of the game.** Nothing of the game is in this repository: no game files, assets or
  executables. The build reads your own `FalloutNV.exe` and `Data` folder, and must not be used to play or share the
  game without a copy of your own.

## What's in it

- **Direct3D 9 on Metal.** Shaders are converted to Metal and cached, with a pipeline archive that cuts stutter
  in new areas.
- **MetalFX upscaling**, spatial or temporal, at four render scales; the HUD stays at full resolution.
  Cmd+Shift+U turns it on and off in game.
- **Game fixes built in:**
  - **High frame rates work.** The original game breaks above 60 fps (physics glitches, the clock drifts). Here the
    game runs at normal speed at any frame rate.
  - **Smoother frame pacing** from a precise timer, without the original's 10 ms floor.
  - **Fewer out-of-memory crashes** from an NVHR-style heap replacement.
  - **Faster loading:** archives and plugins are read in parallel.
- **A settings window**, the Mac counterpart of the Windows launcher's Options, writing the same INI files.
- **Mods:** FNV Mod Manager installs mods and holds the load order, and FNV-Mac-Extension runs many script extender
  (xNVSE, JIP LN, JohnnyGuitar) mods as native code.

## What you need

- An Apple Silicon Mac, macOS 14 or later.
- Your own copy of the game for PC, version 1.4.0.525, from GOG. The Steam release does not work as it is: its
  `FalloutNV.exe` is encrypted by Steam's DRM, and the translator cannot read it.

## Install

**There's no game download.** The app is built on your Mac **from your own copy** of the game; the installer does
it for you.

### The easy way: FNV Mac Installer

An app that does everything below for you and walks you through it. You don't need to know anything about code or
Terminal.

1. Download **FNV.Mac.Installer.zip** from the [latest release](https://github.com/bmbowdish/fnv-mac/releases/latest)
   (under Assets). Safari unzips it for you; if you see a .zip instead of the app, double-click it.
2. Drag **FNV Mac Installer** into your Applications folder, then double-click it.
3. **The first time, your Mac stops it from opening.** That's normal: the installer is free and isn't registered
   with Apple, so macOS can't tell who made it. You only have to let it in once:
   - A message says "FNV Mac Installer" Not Opened. Click **Done**. Don't click Move to Trash.

     <img src="docs/images/gatekeeper-not-opened.png" width="274" alt="The message: FNV Mac Installer Not Opened, with the buttons Move to Trash and Done">

   - Open **System Settings** (the gear icon in the Dock, or Apple menu → System Settings) and click
     **Privacy & Security** in the sidebar.
   - Scroll down to the **Security** section. It says "FNV Mac Installer" was blocked. Click **Open Anyway**.

     <img src="docs/images/privacy-security-open-anyway.png" width="475" alt="System Settings, Privacy and Security: FNV Mac Installer was blocked to protect your Mac, with the Open Anyway button">

   - A message asks if you want to open it. Click **Open Anyway** (the middle button), then type your Mac's password
     (the one you use to log in).

     <img src="docs/images/gatekeeper-open-anyway.png" width="264" alt="The message: Open FNV Mac Installer? with the buttons Move to Trash, Open Anyway and Done">

4. The installer opens. Click **Continue** through its screens, then **Install**. The first install takes a while.
   When it's done, Fallout: New Vegas and FNV Mod Manager are in your Applications folder.

   | | |
   |---|---|
   | <img src="docs/images/installer-1-welcome.png" width="390" alt="The installer's first screen: what you'll need"> | <img src="docs/images/installer-2-requirements.png" width="390" alt="Checking your Mac: every item has a green check"> |
   | **1.** What you'll need. | **2.** It checks your Mac. If something's missing, it tells you how to get it. |
   | <img src="docs/images/installer-3-game-folder.png" width="390" alt="Where's your game? The game folder, found, with a green check"> | <img src="docs/images/installer-4-options.png" width="390" alt="Ready to install, with two checkboxes, both ticked"> |
   | **3.** It finds your game folder, or you drag it in. A green check means it's the right one. | **4.** Leave both boxes ticked and click **Install**. |
   | <img src="docs/images/installer-5-done.png" width="390" alt="All done! with a Play Fallout: New Vegas button"> | |
   | **5.** All done. Click **Play Fallout: New Vegas**. | |

### By hand

You also need the Xcode command line tools, Python 3 with the packages `capstone` (for the translator) and
`lief` (for `make app`, which takes the app's icon from the game's executable), and `meson`, `ninja` and `cmake`
(for `make boot`, which builds the shader converter's libraries with them): `brew install meson ninja cmake`.

1. Get the game's folder onto the Mac. It is the folder with `FalloutNV.exe` and `Data` in it, from an installed
   GOG copy (installed on a Windows PC and copied over, or unpacked from the GOG installer on the Mac:
   `brew install innoextract`, then `innoextract --exclude-temp -d "Fallout New Vegas" setup_fallout_new_vegas_*.exe`
   in the folder with the installer's `.exe` and `.bin` files). The port only reads it; saves and settings are kept
   elsewhere.
2. Install the Xcode command line tools (`xcode-select --install`).
3. Get the code, and set up a Python virtual environment with the two packages the build needs. Use `pip` in the
   environment, not Homebrew: Homebrew's Python refuses `pip install` outside one, and `brew install capstone`
   installs the disassembler program, not the Python package the translator imports.

   ```
   git clone https://github.com/bmbowdish/fnv-mac && cd fnv-mac
   git submodule update --init framework extension fnv-mac-mod-manager
   git -C framework submodule update --init --recursive third_party/dxvk third_party/dxbc-spirv third_party/spirv-cross
   python3 -m venv .venv
   .venv/bin/pip install capstone lief
   ```

   Then create a file named `local.mk` in this folder that tells the build where the game and that Python are:

   ```
   GAME_DIR = /path/to/Fallout New Vegas
   PYTHON   = .venv/bin/python3
   ```

   and build:

   ```
   make gen
   make boot
   make app
   ```

   `make gen` translates the executable and its DLLs to C, `make boot` builds `build/FalloutNV`, and `make app`
   builds `build/Fallout New Vegas.app`.

   The first build takes a while: the whole game is translated and compiled. If `lief` won't install on your
   Python, leave it out and add `APP_ICON = /path/to/Fallout New Vegas/FalloutNV.ico` to `local.mk` (any picture
   works).
4. Move `build/Fallout New Vegas.app` wherever you like (`Applications`, for one) and open it. The first time, it
   asks for the game folder and remembers it.
5. For mods, build FNV Mod Manager (the `fnv-mac-mod-manager/` submodule) with `fnv-mac-mod-manager/build.sh`. The
   **Mods…** button in the settings window finds it there, or in `Applications` or next to the game's app if you move
   it.

## Playing

Open **Fallout New Vegas** from Applications. A settings window opens first, the Mac counterpart of the Windows
launcher's Options:

- Resolution, windowed or fullscreen, upscaling and VSync. It writes the same INI files the Windows launcher does.
- **Mods…** opens FNV Mod Manager, which installs mods and holds the load order.
- **Metal performance HUD** shows the frame rate, frame time, GPU time and memory on the game window.
- If you've set the window to stay hidden, hold **Option** while the game starts to bring it back.

In game, **Cmd+Shift+U** turns MetalFX upscaling on and off, and **Cmd+Shift+H** shows Metal's performance HUD
(on macOS 27 only with the setting on, and it can't be hidden then).

## Known limitations

- Script extender support is partial: not every xNVSE, JIP LN or JohnnyGuitar command exists yet. FNV Mod Manager's
  Load Order view shows which plugins the extension can run.
- Windows plugin DLLs (`.dll`, `.asi`) are not loaded; the extension supplies their commands instead.
- FOMOD install scripts don't run: FNV Mod Manager offers a mod's option folders as a list instead.
- When two mods ship the same file, the last one installed wins.

**Something not working?** [Open an issue](https://github.com/bmbowdish/fnv-mac/issues) and say what you did and what
happened. If the installer failed, attach its log: `~/Library/Logs/FNV Mac Installer.log`.

## Build notes

- **Updating:**

  ```
  git pull
  git submodule update --init framework extension fnv-mac-mod-manager
  make gen && make boot && make app
  ```

- `GAME_DIR` and `PYTHON` can also be given on the `make` command line.
- **The game folder** is looked for, in order: where `FNV_GAME_DIR` points, the folder chosen before, the folders
  above the program, the build's `GAME_DIR`, and then a folder panel asks. To move to another copy of the game,
  change `GAME_DIR` in `local.mk` and run `make boot` (and `make app`) again: a changed `GAME_DIR` replaces the folder
  chosen before.
- **Settings and saves** go to `userdata` in this folder (`My Games/FalloutNV` inside it, as on Windows) or to
  `~/Library/Application Support/fnv-recomp`. The settings window's "Settings and saves" picks which, and offers to
  copy them over when the other is empty. `FNV_DATA_DIR` picks another folder, and a build run from outside this
  folder always uses Application Support.
- **The third `git` line** in [By hand](#by-hand) fetches three of the framework's own submodules that the Metal
  renderer needs: DXVK, for its copies of the Windows and Direct3D headers, and dxbc-spirv and SPIRV-Cross, which
  together turn the game's Direct3D 9 shaders into Metal shaders. The framework's other submodule (FFmpeg) isn't
  needed, so it's left out.
- Without the `extension/` submodule the port builds with no script extension. The `fnv-mac-mod-manager/` submodule
  is built on its own (its `build.sh`), not by the port's Makefile. The `decomp/` submodule is only needed to remake
  `funcs.txt` (`make funcs`).
- **Launch options** are environment variables, for running the game from Terminal:

  | Variable | Effect |
  |---|---|
  | `FNV_LAUNCHER=0` / `1` | Skip the settings window / always show it |
  | `FNV_GAME_DIR=dir` | The game folder |
  | `FNV_DATA_DIR=dir` | Another folder for settings and saves |
  | `FNV_WIDTH`, `FNV_HEIGHT`, `FNV_FULLSCREEN=1` | Display mode when the settings window is skipped |
  | `FNV_FPS_FIX=0` | Turn off the high frame rate fix (on by default) |
  | `FNV_FAST_LOAD=0` | Turn off parallel loading (on by default) |
  | `FNV_ENABLE_PLUGINS="A.esp,B.esp"` | Enable these plugins for this run only |

  The renderer's own (`RT_...`, such as `RT_RENDER_SCALE` and `RT_METALFX=0`) are in Recomp-Framework's README; the
  extension's (`FME_...`) are in its own.
- **The installer** is built with `installer/build.sh`, which writes `installer/build/FNV Mac Installer.app` and the
  zip to attach to a release. It isn't signed with a Developer ID. Run from inside a checkout, it builds that
  checkout; on its own it downloads the code to `~/fnv-mac`. Its log is in `~/Library/Logs/FNV Mac Installer.log`.

## Parts

This repository holds the port itself. The rest are git submodules, each with its own license:

| Folder | Repository | License | What it is |
|---|---|---|---|
| (this one) | fnv-mac | GPL-3.0-or-later | The game's settings for the runtime, the settings window, game fixes, the build |
| `framework/` | [Recomp-Framework](https://github.com/bmbowdish/Recomp-Framework), branch `main` | MIT | The static recompiler and the runtime |
| `extension/` | [FNV-Mac-Extension](https://github.com/bmbowdish/FNV-Mac-Extension) | GPL-3.0-or-later | Script extender commands as native code (optional) |
| `fnv-mac-mod-manager/` | [fnv-mac-mod-manager](https://github.com/bmbowdish/fnv-mac-mod-manager) | GPL-3.0-or-later | FNV Mod Manager, a separate app: installs mods, holds the load order (optional) |
| `decomp/` | [fnv-decomp-4-mac](https://github.com/bmbowdish/fnv-decomp-4-mac), a fork of [momusdigital/fnv_decomp](https://github.com/momusdigital/fnv_decomp) | CC0 1.0 | The decompilation: the source of the function list (optional) |

## Layout

| Path | What it holds |
|---|---|
| `Makefile`, `game.c`, `launcher.m`, `fastload.c` | The build, the game's settings for the runtime, the settings window, parallel loading |
| `funcs.txt`, `extra_funcs.txt`, `export_funcs.py` | Exact function starts for the translator, from the decompilation's `build/units.json` |
| `hooks.txt`, `patches.txt`, `native.txt` | Code run at given addresses, instructions replaced by C, functions replaced by native ones |

## Credits

See `CREDITS.md`.

## License

The code in this repository is GPL-3.0-or-later, Copyright (C) 2026 Braden Bowdish; the text is in `LICENSE`.
`funcs.txt` is made from the decompilation's function list, which is CC0 1.0. Each submodule keeps its own license,
as in the table above.

None of these licenses grants any right in Fallout: New Vegas, its code, data, assets or trademarks, or in the
libraries linked into it. Those belong to their owners. No game file, and no code generated from the game's
executable, is part of this repository. Nothing here works without the game: you need your own legally obtained
copy.

Fallout, Fallout: New Vegas, Bethesda, Bethesda Softworks and ZeniMax are trademarks or registered trademarks of
ZeniMax Media Inc., a Microsoft company, in the U.S. and/or other countries. The game was developed by Obsidian
Entertainment and published by Bethesda Softworks. GOG is a trademark of GOG sp. z o.o. The libraries linked into
the game belong to their owners: Gamebryo (Gamebase Co., Ltd.), Havok (Microsoft), SpeedTree (Interactive Data
Visualization, Inc., part of Unity) and FaceGen (Singular Inversions Inc.). All other trademarks belong to their
respective holders. This project is not affiliated with or endorsed by any of them.
