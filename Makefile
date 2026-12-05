# Fallout: New Vegas (PC 1.4.0.525) on Recomp-Framework's win32 target.
#   make gen      translate FalloutNV.exe and its DLLs to C (needs Python 3 + capstone)
#   make boot     build build/FalloutNV (macOS, Xcode command line tools)
#   make app      build build/Fallout New Vegas.app
# GAME_DIR is the game folder (FalloutNV.exe, Data\, the DLLs). The exe is read at build time only.
# Set it on the command line or in local.mk (not tracked):   GAME_DIR = /path/to/Fallout New Vegas
FW        = framework
DECOMP    = decomp
-include local.mk
GAME_DIR ?= game
# orig.exe: a link to $(GAME_DIR)/FalloutNV.exe (the framework's rules don't quote paths with spaces)
GAME_EXE  = orig.exe
APP_NAME  = FalloutNV
APP_FILE  = Fallout New Vegas
BUNDLE_ID = com.bmbowdish.fnv-recomp
# the script extension (extension/, its own repository and license) is built in when it is checked out
-include extension/fme.mk
GAME_SRC  = game.c launcher.m fastload.c $(FME_SRC)
NATIVE    = native.txt
PATCHES   = patches.txt
# exact function starts for the translator: the decompilation's function list (decomp/build/units.json) plus
# extra_funcs.txt. funcs.txt is kept in the repository, so the decomp checkout is only needed to remake it.
FUNCS     = funcs.txt
# this port's hooks, then the extension's
HOOKS     = hooks.all.txt
CODE_PATCH = $(FME_CODE_PATCH)
# DLLs the game ships, recompiled with it (dependencies first)
MODULE_DIR = $(GAME_DIR)
MODULES    = libvorbis.dll@0x20000000 libvorbisfile.dll@0x20200000 binkw32.dll@0x20400000
# extra function starts per DLL (module_funcs/<dll>.funcs.txt): jump targets the translator's discovery misses
MODULE_FUNCS_DIR = module_funcs
D3D9_BACKEND = metal
# no WMV video in FNV (its videos are Bink): no Windows Media reader, no FFmpeg
WMV = 0
# the framework's opt-in build and translator behaviours this port uses (framework/win32/win32.mk, sm3msl.mk)
DISCOVER2 = 1
CXX_EH = 1
SHADER_INVARIANCE = 1
SM3_PP_FULL = 1
DEV_INFO_PLIST = 1
METAL_HUD = 1

funcs: $(DECOMP)/build/units.json extra_funcs.txt export_funcs.py
	python3 export_funcs.py $(DECOMP)/build/units.json funcs.txt extra_funcs.txt

include $(FW)/win32/win32.mk

# dev builds find the image one folder up from build/ and the game folder the Makefile points at
# (relative to this folder: the binary resolves it from build/..)
CFLAGS += -DFNV_DEV_GAME_DIR='"$(GAME_DIR)"' $(FME_CFLAGS)
# GAME_DIR as last built: rewritten only when it changes, so game.c (which builds it in, and switches the game
# folder to it on the next run) is recompiled and orig.exe points at the new folder's executable
.PHONY: FORCE
$(BUILD)/game_dir.stamp: FORCE
	@mkdir -p $(BUILD)
	@if [ "$$(cat $@ 2>/dev/null)" != "$(GAME_DIR)" ]; then printf '%s\n' "$(GAME_DIR)" > $@; fi
$(BUILD)/game/game.o: $(BUILD)/game_dir.stamp
orig.exe: $(BUILD)/game_dir.stamp
	@[ "$$(readlink $@ 2>/dev/null)" = "$(GAME_DIR)/FalloutNV.exe" ] || ln -sfh "$(GAME_DIR)/FalloutNV.exe" $@
hooks.all.txt: hooks.txt $(FME_HOOKS)
	cat $^ > $@
gen: orig.exe hooks.all.txt
boot: orig.exe $(if $(FME_SRC),build/fme_sample.dylib)

FRAMEWORKS += -lz
