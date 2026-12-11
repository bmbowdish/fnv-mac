// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// Fallout: New Vegas on Recomp-Framework (win32). Settings for the runtime, then the game.
#include <stdio.h>
#include <time.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>
#include <limits.h>
#include <sys/stat.h>
#include <libgen.h>
#include <mach-o/dyld.h>
#include "rt32.h"
#include <dirent.h>
#ifdef WITH_FME
#include "fme_compat.h"
#include "fme_host.h"
#endif
#include "cpu32.h"

void rt_init(const char *image_path);
void mtlr_init(void);   // Direct3D 9 on Metal: the guest window becomes one MTLBuffer (before rt_init)
void rt_run(void);
int fnv_launcher(void);          // launcher.m: the startup settings window (0: quit)
void fnv_fastload_start(void);   // fastload.c: archives and plugins read ahead in parallel

// The game folder (the one with FalloutNV.exe and Data), from the first of these that has the game in it:
// FNV_GAME_DIR; the folder a dev build's Makefile points at, when GAME_DIR changed since the last run (it then
// replaces the folder chosen before); the folder chosen before (game_dir.txt in the port's settings folder); the
// folder the app or binary is in, or one of its parents; the folder a dev build's Makefile pointed at; and failing all
// of those the player is asked for it (launcher.m), once.
int fnv_ask_game_dir(char *out, size_t n);   // launcher.m: a folder panel; 0 when cancelled
static void mkdirs(const char *path);
static int has_game(const char *dir) {
    char p[PATH_MAX + 32];
    snprintf(p, sizeof p, "%s/FalloutNV.exe", dir);
    return access(p, R_OK) == 0;
}
#ifdef FNV_DEV_GAME_DIR
// The Makefile's GAME_DIR: as given when absolute, else relative to the folder above build/ (the binary's folder).
static int dev_game_dir(char *out) {
    char exe[PATH_MAX], q[PATH_MAX * 2];
    uint32_t n = sizeof exe;
    if (FNV_DEV_GAME_DIR[0] == '/')
        snprintf(q, sizeof q, "%s", FNV_DEV_GAME_DIR);
    else if (_NSGetExecutablePath(exe, &n) == 0)
        snprintf(q, sizeof q, "%s/../%s", dirname(exe), FNV_DEV_GAME_DIR);
    else
        return 0;
    return realpath(q, out) && has_game(out);
}
// GAME_DIR changed since the last run (build_game_dir.txt holds the one seen then): the build's folder becomes the
// folder chosen, so pointing local.mk at another copy of the game and rebuilding is enough to switch to it.
static int dev_game_dir_changed(const char *saved, char *out) {
    char seen_path[PATH_MAX + 32], seen[PATH_MAX] = "";
    snprintf(seen_path, sizeof seen_path, "%s/build_game_dir.txt", rt_data_dir);
    FILE *f = fopen(seen_path, "r");
    if (f) {
        if (fgets(seen, sizeof seen, f)) seen[strcspn(seen, "\r\n")] = 0;
        fclose(f);
    }
    if (strcmp(seen, FNV_DEV_GAME_DIR) == 0 || !dev_game_dir(out)) return 0;
    mkdirs(rt_data_dir);
    if ((f = fopen(saved, "w"))) {
        fprintf(f, "%s\n", out);
        fclose(f);
    }
    if ((f = fopen(seen_path, "w"))) {
        fprintf(f, "%s\n", FNV_DEV_GAME_DIR);
        fclose(f);
    }
    rt_log("[fnv] the build's GAME_DIR changed: game folder is now %s", out);
    return 1;
}
#endif
static void find_game_dir(void) {
    const char *env = getenv("FNV_GAME_DIR");
    char p[PATH_MAX], saved[PATH_MAX + 32];
    if (env && realpath(env, p)) {
        snprintf(rt_game_dir, sizeof rt_game_dir, "%s", p);
        return;
    }
    snprintf(saved, sizeof saved, "%s/game_dir.txt", rt_data_dir);
#ifdef FNV_DEV_GAME_DIR
    if (dev_game_dir_changed(saved, p)) {
        snprintf(rt_game_dir, sizeof rt_game_dir, "%s", p);
        return;
    }
#endif
    FILE *f = fopen(saved, "r");
    if (f) {
        char line[PATH_MAX] = "";
        if (fgets(line, sizeof line, f)) line[strcspn(line, "\r\n")] = 0;
        fclose(f);
        if (line[0] && has_game(line)) {
            snprintf(rt_game_dir, sizeof rt_game_dir, "%s", line);
            return;
        }
    }
    char exe[PATH_MAX];
    uint32_t n = sizeof exe;
    if (_NSGetExecutablePath(exe, &n) == 0 && realpath(exe, p)) {
        char up[PATH_MAX];
        snprintf(up, sizeof up, "%s", p);
        for (int i = 0; i < 6; i++) {   // build/FalloutNV, or X.app/Contents/MacOS/FalloutNV inside the game folder
            char *slash = strrchr(up, '/');
            if (!slash || slash == up) break;
            *slash = 0;
            if (has_game(up)) {
                snprintf(rt_game_dir, sizeof rt_game_dir, "%s", up);
                return;
            }
        }
#ifdef FNV_DEV_GAME_DIR
        if (dev_game_dir(p)) {
            snprintf(rt_game_dir, sizeof rt_game_dir, "%s", p);
            return;
        }
#endif
    }
    if (fnv_ask_game_dir(p, sizeof p) && has_game(p)) {
        snprintf(rt_game_dir, sizeof rt_game_dir, "%s", p);
        mkdirs(rt_data_dir);
        if ((f = fopen(saved, "w"))) {
            fprintf(f, "%s\n", p);
            fclose(f);
        }
        return;
    }
    exit(0);   // the panel was cancelled: nothing to run
}

// called by rt_fatal before it aborts
void rt_game_on_fatal(void) {
    fflush(stderr);
}

// FNV's launcher writes My Games\FalloutNV\Fallout.ini with the display settings picked; the game itself only copies
// Fallout_default.ini, which has no [Display] iSize W/H, and then asks for a mode the adapter doesn't list ("Your
// display doesn't support the selected resolution"). The port skips the launcher, so this does its part: Fallout.ini
// (from Fallout_default.ini when missing) and FalloutPrefs.ini, the launcher's file the display settings are read
// from, get iSize W/H if they have none, windowed 1280x720 to start (FNV_WIDTH /
// FNV_HEIGHT / FNV_FULLSCREEN=1), and sD3DDevice (below). Settings already there are kept.
// The adapter the game compares with sD3DDevice (TESRenderer's ProcessCustomINI, 0x4da570): a different name means
// "new hardware" to FNV, which then starts FalloutNVLauncher.exe and quits. Keep in step with the Metal renderer's
// GetAdapterIdentifier (Recomp-Framework win32/runtime/d3d9_metal.cpp).
#define FNV_D3D_DEVICE "AMD Radeon RX 6700 XT"
static void mkdirs(const char *path) {
    char p[PATH_MAX];
    snprintf(p, sizeof p, "%s", path);
    for (char *s = p + 1; *s; s++)
        if (*s == '/') {
            *s = 0;
            mkdir(p, 0755);
            *s = '/';
        }
    mkdir(p, 0755);
}
static char *slurp(const char *path, long *n) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    *n = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *b = malloc(*n + 1);
    if (fread(b, 1, *n, f) != (size_t)*n) *n = 0;
    b[*n] = 0;
    fclose(f);
    return b;
}
static void ensure_display(const char *name, const char *def) {
    char dir[PATH_MAX], ini[PATH_MAX + 32];
    snprintf(dir, sizeof dir, "%s/My Games/FalloutNV", rt_data_dir);
    snprintf(ini, sizeof ini, "%s/%s", dir, name);
    long n = 0;
    char *src = slurp(ini, &n);
    int existed = src != NULL;
    if (!src && def) src = slurp(def, &n);
    if (!src) {
        src = strdup("[Display]\r\n");
        n = (long)strlen(src);
    }
    int has_size = strstr(src, "iSize W=") && strstr(src, "iSize H="), has_dev = strstr(src, "sD3DDevice=") != NULL;
    if (has_size && has_dev) {
        free(src);
        return;
    }
    char *disp = strstr(src, "[Display]");
    if (!disp) {
        rt_log("[fnv] %s has no [Display] section: left as is", ini);
        free(src);
        return;
    }
    int w = getenv("FNV_WIDTH") ? atoi(getenv("FNV_WIDTH")) : 1280,
        h = getenv("FNV_HEIGHT") ? atoi(getenv("FNV_HEIGHT")) : 720;
    int full = getenv("FNV_FULLSCREEN") && atoi(getenv("FNV_FULLSCREEN"));
    char *eol = strchr(disp, '\n');
    size_t head = eol ? (size_t)(eol + 1 - src) : (size_t)n;
    mkdirs(dir);
    char tmp[PATH_MAX + 40];
    snprintf(tmp, sizeof tmp, "%s.new", ini);
    FILE *out = fopen(tmp, "wb");
    if (!out) {
        rt_log("[fnv] can't write %s", tmp);
        free(src);
        return;
    }
    fwrite(src, 1, head, out);
    if (!has_size) fprintf(out, "iSize W=%d\r\niSize H=%d\r\n", w, h);
    if (!has_dev) fprintf(out, "sD3DDevice=\"%s\"\r\n", FNV_D3D_DEVICE);
    for (char *p = src + head; *p;) {   // the rest, with bFull Screen set
        char *e = strchr(p, '\n');
        size_t len = e ? (size_t)(e + 1 - p) : strlen(p);
        if (!has_size && !strncmp(p, "bFull Screen=", 13))
            fprintf(out, "bFull Screen=%d\r\n", full);
        else
            fwrite(p, 1, len, out);
        p += len;
    }
    fclose(out);
    free(src);
    rename(tmp, ini);
    rt_log("[fnv] %s %s:%s%s", existed ? "updated" : "wrote", ini, has_size ? "" : " iSize",
           has_dev ? "" : " sD3DDevice");
}
// the display settings the game uses are FalloutPrefs.ini's (the launcher's file); Fallout.ini gets them too
void fnv_display_ini(void);   // also launcher.m, after the settings folder changes
void fnv_display_ini(void) {
    char def[PATH_MAX + 32];
    snprintf(def, sizeof def, "%s/Fallout_default.ini", rt_game_dir);
    ensure_display("Fallout.ini", def);
    ensure_display("FalloutPrefs.ini", NULL);
}

// The scene's size for render scale (Recomp-Framework d3d9_metal.cpp, rt_game_scene_size): the game renders its 3D
// scene at iSize W x iSize H from FalloutPrefs.ini, also when its fullscreen back buffer has the display's shape
// (1280x720 letterboxed into 1280x800 on a 16:10 screen). Read when the Direct3D device is set up.
int rt_game_scene_size(uint32_t *w, uint32_t *h) {
    char ini[PATH_MAX + 48];
    snprintf(ini, sizeof ini, "%s/My Games/FalloutNV/FalloutPrefs.ini", rt_data_dir);
    long n = 0;
    char *src = slurp(ini, &n);
    if (!src) return 0;
    const char *pw = strstr(src, "iSize W="), *ph = strstr(src, "iSize H=");
    long vw = pw ? strtol(pw + 8, NULL, 10) : 0, vh = ph ? strtol(ph + 8, NULL, 10) : 0;
    free(src);
    if (vw <= 0 || vh <= 0 || vw > (long)UINT32_MAX || vh > (long)UINT32_MAX) return 0;   // the renderer checks it against the back buffer
    *w = (uint32_t)vw;
    *h = (uint32_t)vh;
    return 1;
}

// Havok above 60 fps. bhkWorld::SetDeltaTime steps the physics world in steps of fMaxTime:HAVOK (1/60 s) times the
// time multiplier, up to 3 a frame; a shorter frame is simulated as one step of its own length, or (under half a
// step) carried over to the next frame. Above 60 fps that stutters between frames with and without a step, and the
// short, uneven steps upset ragdolls, doors, ropes and anything else Havok moves. The fix the PC mods ship (New Vegas
// Tick Fix and others): fMaxTime follows the frame time, so each frame is one step of that frame's length; below
// 60 fps it stays 1/60. Called on entry (hooks.txt): [esp] the return address, [esp+4] afDeltaTime.
#define FNV_HAVOK_MAX_TIME 0x01267b38   // SettingFloat fMaxTime:HAVOK (0x01267b34), its value
#define FNV_TIME_MULT 0x011ac3a0        // BSTimer: the time multiplier (slow motion, VATS)
void fnv_load_timer_frame(void);
void fnv_havok_frame(CPU *c) {
    fnv_load_timer_frame();
    static int on = -1;
    if (on < 0) {
        const char *e = getenv("FNV_FPS_FIX");
        on = !e || *e != '0';
    }
    if (!on) return;
    float dt = rdf(c->esp + 4), mult = rdf(FNV_TIME_MULT);
    if (!(dt > 0.0f) || !(mult > 0.0f)) return;
    float frame = dt / mult;                            // real seconds this frame
    if (frame > 1.0f / 60.0f) frame = 1.0f / 60.0f;     // 60 fps or slower: the game's own 1/60
    if (frame < 1.0f / 500.0f) frame = 1.0f / 500.0f;   // no vanishingly small steps
    wrf(FNV_HAVOK_MAX_TIME, frame);
    static unsigned n;
    static double game_s, t0;
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    double now = ts.tv_sec + ts.tv_nsec / 1e9;
    if (!t0) t0 = now;
    game_s += dt / mult;
    if (++n % 600 == 0) {
        rt_log(
            "[fnv] havok step %.2f ms; last 600 frames: game time %.2f s, real %.2f s (%.0f fps), time multiplier %.2f",
            frame * 1000, game_s, now - t0, 600 / (now - t0), rdf(FNV_TIME_MULT));
        game_s = 0;
        t0 = now;
    }
}

// The game clock above 100 fps. BSTimer::Update (0xaa4ee0) measures frames in whole milliseconds and never lets one
// be shorter than 10 ms: it sleeps the rest and counts 10. Those sleeps don't hold the frame rate at 100 (here frames
// ran at 8 ms and were counted as 10), so game time ran up to a quarter faster than real time: lips ahead of the
// voice, everything else hurried too. The replacement measures each timer's frame with a precise clock and counts
// it as it was (2 ms to 166 ms; faster than 500 fps it sleeps the difference). FNV_FPS_FIX=0: the game's own code.
// thiscall: ecx the timer, [esp+4] aiTime (ms), ret 4.
#define FNV_TIMER_MAX 16
void N_fnv_timer_update(CPU *c) {
    static int on = -1;
    if (on < 0) {
        const char *e = getenv("FNV_FPS_FIX");
        on = !e || *e != '0';
    }
    static struct {
        uint32_t self;
        double last;
    } seen[FNV_TIMER_MAX];
    uint32_t t = c->ecx, ai = rd32(c->esp + 4);
    wr32(c->esp + 4, rd32(c->esp));
    c->esp += 4;   // ret 4: the return address over the argument
    uint32_t scale_time = ai - rd32(t + 0x18), last_ms = rd32(t + 0x14);
    if (rd8(t + 0x00)) {
        wrf(t + 0x0c, 0.0f);
        return;
    }   // disabled
    float delta, clamp = rdf(t + 0x04);
    if (clamp != 0.0f) {   // fixed step (the game's own, as in the original)
        float rem = rdf(t + 0x08) + clamp;
        uint32_t ticks = (uint32_t)rem;
        wrf(t + 0x08, rem - (float)ticks);
        scale_time = last_ms + ticks;
        delta = clamp * 0.001f;
    } else if (!on) {   // the original: whole milliseconds, at least 10
        uint32_t d = scale_time - last_ms;
        wr8(t + 0x1d, d == 0);
        if (!d)
            d = 1;
        else if (d > 166)
            d = 166;
        if (d < 10) {
            usleep((10 - d) * 1000);
            d = 10;
        }
        delta = d * 0.001f;
    } else {
        struct timespec ts;
        clock_gettime(CLOCK_MONOTONIC, &ts);
        double now = ts.tv_sec + ts.tv_nsec / 1e9, *last = NULL;
        for (int i = 0; i < FNV_TIMER_MAX; i++)
            if (seen[i].self == t || !seen[i].self) {
                if (!seen[i].self) {
                    seen[i].self = t;
                    seen[i].last = 0;
                }
                last = &seen[i].last;
                break;
            }
        double d = last && *last ? now - *last : (scale_time - last_ms) * 0.001;
        wr8(t + 0x1d, scale_time == last_ms);
        if (d < 0.002) {   // over 500 fps: wait out the rest, and count the time that really passed
            usleep((useconds_t)((0.002 - d) * 1e6));
            clock_gettime(CLOCK_MONOTONIC, &ts);
            double was = now;
            now = ts.tv_sec + ts.tv_nsec / 1e9;
            d += now - was;
        }
        if (d > 0.166) d = 0.166;
        if (last) *last = now;
        delta = (float)d;
    }
    wr32(t + 0x14, scale_time);
    wrf(t + 0x10, delta);                        // fDeltaUnmodified
    wrf(t + 0x0c, delta * rdf(FNV_TIME_MULT));   // fDelta, scaled by the global time multiplier
}

// The camera for temporal upscaling (Recomp-Framework d3d9_metal.cpp, rt_game_view_proj): the scene camera the
// image-space effects read too (DAT_011f9684, ImageSpaceEffectRadialBlur::GetBoundParams), its m_aafWorldToCam
// (NiCamera +0x9c, after the 0x9c-byte NiAVObject): world to clip, row-major, D3D's depth range, as
// NiCamera::WorldToCameraMatrix (0xa70ba0) builds it from the camera's frame and frustum (+0xdc; orthographic +0xf4).
#define FNV_SCENE_CAMERA 0x011f9684
int rt_game_view_proj(float m[16]) {
    uint32_t cam = rd32(FNV_SCENE_CAMERA);
    if (!cam || rd8(cam + 0xdc + 0x18)) return 0;   // none, or orthographic
    for (int i = 0; i < 16; i++)
        m[i] = rdf(cam + 0x9c + 4 * i);
    return m[15] != 0.0f || m[12] != 0.0f || m[13] != 0.0f || m[14] != 0.0f;
}

// Heap replacement, as New Vegas Heap Replacer does on Windows: the game's MemoryManager (fixed-size pools and heaps
// reserved at startup, one lock, out-of-memory crashes when a pool fills) is bypassed for the runtime's guest heap
// (mimalloc, per-thread heaps: Recomp-Framework win32/runtime/gheap.c). Every allocation and free goes through these
// five entry points (MemoryPool and MemoryHeap are called only from them), so all of them are replaced together
// (native.txt). The scrap heaps (ScrapHeap::Allocate, per-thread bump allocators) stay the game's own.
// thiscall: ecx the MemoryManager, the arguments, ret n.
static uint32_t heap_args(CPU *c, int n, uint32_t *a) {   // the arguments, popped (the return address moved over them)
    for (int i = 0; i < n; i++)
        a[i] = rd32(c->esp + 4 + 4 * i);
    uint32_t ret = rd32(c->esp);
    c->esp += 4 * n;
    wr32(c->esp, ret);
    return n;
}
void N_fnv_mem_alloc(CPU *c) {   // MemoryManager::Allocate(size) 0xaa3e40
    uint32_t a[1];
    heap_args(c, 1, a);
    c->eax = gmalloc(a[0] ? a[0] : 1);
    if (!c->eax) rt_log("[fnv] out of memory allocating %u bytes", a[0]);
}
void N_fnv_mem_free(CPU *c) {   // MemoryManager::Deallocate(ptr) 0xaa4060
    uint32_t a[1];
    heap_args(c, 1, a);
    gfree(a[0]);
}
void N_fnv_mem_realloc(CPU *c) {   // MemoryManager::Reallocate(ptr, size) 0xaa4150
    uint32_t a[2];
    heap_args(c, 2, a);
    c->eax = grealloc(a[0], a[1]);
}
void N_fnv_mem_realloc_dbg(CPU *c) {   // MemoryManager::Reallocate(ptr, size, file, line, function) 0xaa4200
    uint32_t a[5];
    heap_args(c, 5, a);
    c->eax = grealloc(a[0], a[1]);
}
void N_fnv_mem_size(CPU *c) {   // MemoryManager::Size(ptr) 0xaa44c0
    uint32_t a[1];
    heap_args(c, 1, a);
    c->eax = gmsize(a[0]);
}

// The scene camera as a frame (rt_game_camera): NiAVObject::m_kWorld at +0x68 (NiMatrix3 rotate, row-major: column 0
// the view direction, 1 up, 2 right, as NiCamera::WorldToCameraMatrix reads them; translate +0x8c) and the NiFrustum
// at +0xdc (left, right, top, bottom, near, far).
int rt_game_camera(double pos[3], float cam[15]) {
    uint32_t c = rd32(FNV_SCENE_CAMERA);
    if (!c || rd8(c + 0xdc + 0x18)) return 0;
    for (int i = 0; i < 3; i++) {
        cam[i] = rdf(c + 0x68 + 4 * (3 * i + 0));       // column 0: dir
        cam[3 + i] = rdf(c + 0x68 + 4 * (3 * i + 1));   // column 1: up
        cam[6 + i] = rdf(c + 0x68 + 4 * (3 * i + 2));   // column 2: right
        pos[i] = rdf(c + 0x8c + 4 * i);
    }
    for (int i = 0; i < 6; i++)
        cam[9 + i] = rdf(c + 0xdc + 4 * i);
    return cam[13] > 0.0f && cam[14] > cam[13];
}

// FNV_ENABLE_PLUGINS="A.esp,B.esp" (testing): those plugins added to plugins.txt (Local AppData\FalloutNV) if missing,
// for this run only: the file goes back as it was once the game has read it (fnv_restore_plugins, from fnv_frame)
static char *plugins_orig, plugins_path[1300];
static long plugins_orig_n = -1;
void fnv_restore_plugins(void) {
    if (plugins_orig_n < 0) return;
    if (plugins_orig) {
        FILE *f = fopen(plugins_path, "wb");
        if (f) {
            fwrite(plugins_orig, 1, (size_t)plugins_orig_n, f);
            fclose(f);
        }
    } else
        unlink(plugins_path);
    plugins_orig_n = -1;
    rt_log("[fnv] plugins.txt restored");
}
static void enable_plugins(void) {
    const char *e = getenv("FNV_ENABLE_PLUGINS");
    if (!e || !*e) return;
    char dir[1200], path[1300];
    snprintf(dir, sizeof dir, "%s/FalloutNV", rt_data_dir);
    mkdirs(dir);
    snprintf(path, sizeof path, "%s/plugins.txt", dir);
    long n = 0;
    char *have = slurp(path, &n);
    snprintf(plugins_path, sizeof plugins_path, "%s", path);
    if (have) {
        plugins_orig = malloc((size_t)n + 1);
        memcpy(plugins_orig, have, (size_t)n);
    }
    plugins_orig_n = have ? n : 0;
    atexit(fnv_restore_plugins);
    char list[1024];
    snprintf(list, sizeof list, "%s", e);
    FILE *f = fopen(path, "ab");
    if (!f) {
        free(have);
        return;
    }
    for (char *save = NULL, *p = strtok_r(list, ",", &save); p; p = strtok_r(NULL, ",", &save)) {
        if (have && strcasestr(have, p)) continue;
        fprintf(f, "%s\r\n", p);
        rt_log("[fnv] plugins.txt: enabled %s", p);
    }
    fclose(f);
    free(have);
}

// Every frame (Main::OnIdle_PollControls, hooks.txt)
void fnv_frame(CPU *c) {
    static unsigned frame;
    if (++frame == 600) fnv_restore_plugins();   // the game has read plugins.txt by now
#ifdef WITH_FME
    fme_frame(c);
#else
    (void)c;
#endif
}
#ifdef WITH_FME
extern double fnv_load_t0;
double fnv_now(void);   // fastload.c
static void load_timer_start(void) {
    fnv_load_t0 = fnv_now();
}
#endif

// Settings, saves and caches. FNV_DATA_DIR when set; otherwise where the launcher's "Settings and saves" choice says
// (fnv_data_choice, launcher.m): "userdata" in the port's own folder (the first folder above the program holding a
// userdata folder or the port's sources), which is also the choice before one is made, or
// ~/Library/Application Support/fnv-recomp. A program outside the port's folder (an app copied to Applications) has
// only the latter.
int fnv_data_choice(void);   // launcher.m: 1 the port's folder, 2 Application Support, 0 not chosen yet
static char port_userdata[PATH_MAX + 32], app_support[PATH_MAX + 64];
const char *fnv_port_userdata(void) { return port_userdata; }   // "" when the program isn't in the port's folder
const char *fnv_app_support_dir(void) { return app_support; }
static void find_port_userdata(void) {
    char exe[PATH_MAX], real[PATH_MAX];
    uint32_t n = sizeof exe;
    if (_NSGetExecutablePath(exe, &n) || !realpath(exe, real)) return;
    char *slash = strrchr(real, '/');
    for (int up = 0; slash && slash != real && up < 6; up++) {
        *slash = 0;   // real is now the folder up levels above the program's
        char t[PATH_MAX + 32], a[PATH_MAX + 32], b[PATH_MAX + 32];
        struct stat st;
        snprintf(t, sizeof t, "%s/userdata", real);
        snprintf(a, sizeof a, "%s/game.c", real);
        snprintf(b, sizeof b, "%s/hooks.txt", real);
        if ((!stat(t, &st) && S_ISDIR(st.st_mode)) || (!access(a, F_OK) && !access(b, F_OK))) {
            snprintf(port_userdata, sizeof port_userdata, "%s", t);
            return;
        }
        slash = strrchr(real, '/');
    }
}
static void pick_data_dir(void) {
    const char *home = getenv("HOME");
    snprintf(app_support, sizeof app_support, "%s/Library/Application Support/fnv-recomp", home ? home : "/tmp");
    find_port_userdata();
    const char *env = getenv("FNV_DATA_DIR");
    if (env && *env)
        snprintf(rt_data_dir, sizeof rt_data_dir, "%s", env);
    else if (port_userdata[0] && fnv_data_choice() != 2) {
        snprintf(rt_data_dir, sizeof rt_data_dir, "%s", port_userdata);
        mkdir(rt_data_dir, 0755);
    } else
        snprintf(rt_data_dir, sizeof rt_data_dir, "%s", app_support);
}

int main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    rt_log_to_file("FalloutNV-recomp");
    rt_game.name = "Fallout: New Vegas";
    rt_game.exe = "FalloutNV.exe";
    rt_game.win_dir = "C:\\Games\\Fallout New Vegas";
    rt_game.docs_dir = "C:\\Users\\Player\\Documents";   // My Games\FalloutNV: Fallout.ini, saves
    rt_game.image = "orig.exe";
    rt_game.steam_app_id = 0;   // GOG build: GalaxyWrp's steam_api exports run offline
    // the framework's win32 behaviours that are opt-in (framework/win32/runtime/rt32.h): this port was built with
    // every one of them on, so it takes them all, but RT_F_METAL_2_FRAMES. That limit counts command buffers, and
    // FNV commits about three a frame (occlusion query batches are submitted early), so with two the CPU waited
    // ~2.5 ms for the GPU in the middle of every frame. Three (the framework's default) still keeps the CPU about a
    // frame ahead at most: 116 -> 148 fps in the Mojave test scene (RT_METAL_TIMING=1). RT_METAL_FRAMES=2 is the old
    // behaviour. Claude Opus 5.5 - 2026-12-06
    rt_game.features = RT_F_THREAD_MSGQ | RT_F_KEEP_CAPTURE | RT_F_MOUSE_GRAB | RT_F_MOUSE_PIXEL_DELTAS |
                       RT_F_WHEEL_NOTCHES | RT_F_NO_DEACTIVATE | RT_F_BRING_FORWARD | RT_F_NO_APP_NAP | RT_F_METAL_HUD |
                       RT_F_SRGB_LAYER | RT_F_METALFX_PRESENT | RT_F_METAL_PIPELINE_ARCHIVE |
                       RT_F_METAL_STATE_CACHE | RT_F_DXVK_DRAWABLE_SIZE | RT_F_PP_FULL | RT_F_COM_DSOUND_DSHOW |
                       RT_F_STEAM_AUTH_TICKET | RT_F_NETWORK | RT_F_CXX_EH | RT_F_WM_CHAR | RT_F_GUEST_MIMALLOC |
                       RT_F_CHDIR_GAME_DIR | RT_F_GUARD_FILE_MODIFY | RT_F_PATH_ABOVE_WINDIR | RT_F_SYSTEM_DLL_HANDLES |
                       RT_F_STRICT_RESERVE | RT_F_INI_UNQUOTE | RT_F_THREAD_QOS | RT_F_CENTER_WINDOW |
                       RT_F_PANEL_MODE;
    // scripts' TapKey, HoldKey and DisableKey (input_control.c)
    extern const RtDinputFilter fnv_input_filter;
    rt_game.dinput_filter = &fnv_input_filter;
    pick_data_dir();
    rt_log("[fnv] settings and saves: %s", rt_data_dir);
    find_game_dir();
    fnv_display_ini();
#ifdef WITH_FME
    if (getenv("FNV_COMPAT_REPORT")) {
        // What each plugin's scripts need from the script extenders, against what this build has. To the log; or,
        // when the variable holds a path, to that file for the mod manager: a line "@@ <plugin>\t<status>" and then
        // that plugin's report, for every plugin in Data.
        const char *out = getenv("FNV_COMPAT_REPORT");
        FILE *of = *out == '/' ? fopen(out, "w") : NULL;
        char dir[1200], last_run[1200];
        snprintf(dir, sizeof dir, "%s/Data", rt_game_dir);
        snprintf(last_run, sizeof last_run, "%s/fme_missing.tsv", rt_data_dir);
        DIR *d = opendir(dir);
        struct dirent *de;
        while (d && (de = readdir(d))) {
            size_t l = strlen(de->d_name);
            if (l < 5 || (strcasecmp(de->d_name + l - 4, ".esp") && (!of || strcasecmp(de->d_name + l - 4, ".esm"))))
                continue;
            char p[1500];
            snprintf(p, sizeof p, "%s/%s", dir, de->d_name);
            FMECompat *c = calloc(1, sizeof *c);
            int ok = fme_compat_scan(p, c);
            const char *st = ok ? (const char *[]){"Ready", "Ready", "Partial", "Not yet"}[c->status] : "?";
            if (!of) {
                if (ok) rt_log("[compat] %s: %s\n%s", de->d_name, st, c->report);
            } else {
                fprintf(of, "@@ %s\t%s\n%s\n", de->d_name, st, ok ? c->report : "The file could not be read.");
                char last[2048];
                int n = ok ? fme_compat_last_run(last_run, de->d_name, last, sizeof last) : 0;
                if (n)
                    fprintf(of, "Last run, its scripts called %d commands that aren't available yet:\n%s\n", n, last);
            }
            free(c);
        }
        if (d) closedir(d);
        if (of) fclose(of);
        return 0;
    }
#endif
    if (!fnv_launcher()) return 0;
    enable_plugins();
    mtlr_init();
#ifdef WITH_FME
    fme_reserve();   // after mtlr_init: chains its guest-window hook
    fme_on_autoload = load_timer_start;
#endif
    rt_init(NULL);
#ifdef WITH_FME
    fme_init();
#endif
    fnv_fastload_start();
    rt_run();
    return 0;
}

// Quitting: WinMain's loop has ended (0x86b66e) and the shutdown that follows tears the game down in an order that
// can crash (the audio system goes before the world, whose actors still play sounds), and only near its end writes
// the settings: the controls in OSGlobals' destructor (OSInputGlobals 0xa22e10) and FalloutPrefs.ini
// (INIPrefSettingCollection 0x5e01b0). Both are written here first, so a crash later in the shutdown loses nothing;
// the shutdown writes them again, unchanged.
void fnv_save_settings_early(CPU *c) {
    uint32_t ecx = c->ecx, eax = c->eax, edx = c->edx;
    uint32_t input = guest_call(c, 0x7fdf30u, 0, NULL);   // OSInputGlobals
    if (input) {
        c->ecx = input;
        guest_call(c, 0xa22e10u, 0, NULL);
    }
    uint32_t prefs = guest_call(c, 0x4de490u, 0, NULL);   // INIPrefSettingCollection
    if (prefs) {
        // as at 0x86b93b: the argument is the collection's +4 base (F_717e50); it pops 8 bytes
        uint32_t a[2] = { prefs + 4, 0 };
        c->ecx = prefs;
        guest_call(c, 0x5e01b0u, 2, a);
    }
    c->ecx = ecx, c->eax = eax, c->edx = edx;
    rt_log("[fnv] quitting: settings saved before the shutdown");
}
