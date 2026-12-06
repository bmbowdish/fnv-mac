// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// The startup settings window: the Mac's counterpart of FalloutNVLauncher.exe's Options. It writes the same
// settings the Windows launcher does, to the same files (My Games/FalloutNV/FalloutPrefs.ini, display settings to
// Fallout.ini too), so the game reads them as it would on Windows. Quality presets merge the game folder's own
// low/medium/high/VeryHigh.ini into FalloutPrefs.ini, as the Windows launcher does.
// Shown at every start unless "Show at startup" is off; then hold Option while launching. FNV_LAUNCHER=0 skips it,
// FNV_LAUNCHER=1 always shows it.
#import <AppKit/AppKit.h>
#include "rt32.h"
#if RT_METAL_HUD
#include <crt_externs.h>
#include <mach-o/dyld.h>
#endif

void rt_cocoa_screen_pixels_of(const char *name, int *w, int *h);

typedef NSMutableArray<NSString *> Lines;

// Where settings and saves go (game.c's pick_data_dir), kept in the port's preferences domain so the game, a build run
// from Terminal and FNV Mod Manager all read the same choice.
#define DATA_DOMAIN CFSTR("com.bmbowdish.fnv-recomp")
const char *fnv_port_userdata(void), *fnv_app_support_dir(void);
void fnv_display_ini(void);
int fnv_data_choice(void) {
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("FNVDataLocation"), DATA_DOMAIN);
    int r = 0;
    if (v) {
        if (CFGetTypeID(v) == CFStringGetTypeID())
            r = CFStringCompare((CFStringRef)v, CFSTR("appsupport"), 0) == kCFCompareEqualTo ? 2 : 1;
        CFRelease(v);
    }
    return r;
}
static void set_data_choice(BOOL appsupport) {
    CFPreferencesSetAppValue(CFSTR("FNVDataLocation"), appsupport ? CFSTR("appsupport") : CFSTR("userdata"), DATA_DOMAIN);
    CFPreferencesAppSynchronize(DATA_DOMAIN);
}

static NSString *prefs_dir(void) {
    return [NSString stringWithFormat:@"%s/My Games/FalloutNV", rt_data_dir];
}
static Lines *ini_load(NSString *path) {
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSWindowsCP1252StringEncoding error:nil];
    if (!s) return nil;
    Lines *l = [[[s stringByReplacingOccurrencesOfString:@"\r"
                                              withString:@""] componentsSeparatedByString:@"\n"] mutableCopy];
    while (l.count && l.lastObject.length == 0)
        [l removeLastObject];
    return l;
}
static void ini_save(Lines *l, NSString *path) {
    NSString *s = [[l componentsJoinedByString:@"\r\n"] stringByAppendingString:@"\r\n"];
    NSError *e = nil;
    if (![s writeToFile:path atomically:YES encoding:NSWindowsCP1252StringEncoding error:&e])
        rt_log("[launcher] can't write %s: %s", path.UTF8String, e.localizedDescription.UTF8String);
}
static NSString *section_of(NSString *line) {   // "[Display]" -> "Display", else nil
    NSString *t = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return t.length > 2 && [t hasPrefix:@"["] && [t hasSuffix:@"]"]
               ? [t substringWithRange:NSMakeRange(1, t.length - 2)]
               : nil;
}
static BOOL is_key(NSString *line, NSString *key) {
    NSRange eq = [line rangeOfString:@"="];
    if (eq.location == NSNotFound) return NO;
    NSString *k =
        [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return [k caseInsensitiveCompare:key] == NSOrderedSame;
}
static NSString *ini_get(Lines *l, NSString *sec, NSString *key) {
    NSString *cur = nil;
    for (NSString *line in l) {
        NSString *s = section_of(line);
        if (s) {
            cur = s;
            continue;
        }
        if (cur && [cur caseInsensitiveCompare:sec] == NSOrderedSame && is_key(line, key))
            return [line substringFromIndex:[line rangeOfString:@"="].location + 1];
    }
    return nil;
}
static void ini_set(Lines *l, NSString *sec, NSString *key, NSString *val) {
    NSString *entry = [NSString stringWithFormat:@"%@=%@", key, val];
    NSInteger start = -1, last = -1;   // the section's header line, its last non-empty line
    for (NSInteger i = 0; i < (NSInteger)l.count; i++) {
        NSString *s = section_of(l[i]);
        if (s) {
            if (start >= 0) break;
            if ([s caseInsensitiveCompare:sec] == NSOrderedSame) start = last = i;
            continue;
        }
        if (start < 0) continue;
        if (is_key(l[i], key)) {
            l[i] = entry;
            return;
        }
        if ([l[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) last = i;
    }
    if (start < 0) {
        if (l.count) [l addObject:@""];
        [l addObject:[NSString stringWithFormat:@"[%@]", sec]];
        [l addObject:entry];
        return;
    }
    [l insertObject:entry atIndex:last + 1];
}
// every key of a preset file into l
static void ini_merge(Lines *l, Lines *preset) {
    NSString *cur = nil;
    for (NSString *line in preset) {
        NSString *s = section_of(line);
        if (s) {
            cur = s;
            continue;
        }
        NSRange eq = [line rangeOfString:@"="];
        if (!cur || eq.location == NSNotFound) continue;
        NSString *k =
            [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (k.length) ini_set(l, cur, k, [line substringFromIndex:eq.location + 1]);
    }
}

static NSArray<NSString *> *presets(void) {
    return @[ @"Low", @"Medium", @"High", @"Ultra" ];
}
static NSString *preset_file(NSString *p) {   // the game folder's preset ini (Ultra is VeryHigh.ini)
    NSString *name = [p isEqual:@"Ultra"] ? @"VeryHigh.ini" : [p.lowercaseString stringByAppendingString:@".ini"];
    NSString *dir = @(rt_game_dir);
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
        if ([f caseInsensitiveCompare:name] == NSOrderedSame) return [dir stringByAppendingPathComponent:f];
    return nil;
}

// a settings folder the player has used: saves, or a load order
static BOOL has_player_data(NSString *dir) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *saves = [dir stringByAppendingPathComponent:@"My Games/FalloutNV/Saves"];
    return [fm contentsOfDirectoryAtPath:saves error:nil].count > 0 ||
           [fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"FalloutNV/plugins.txt"]];
}
// everything in from, over what the game made in to on its own (a default Fallout.ini, caches): to has no saves or
// load order of its own
static void copy_player_data(NSString *from, NSString *to) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDirectoryEnumerator *e = [fm enumeratorAtPath:from];
    int files = 0, failed = 0;
    for (NSString *rel in e) {
        NSString *src = [from stringByAppendingPathComponent:rel], *dst = [to stringByAppendingPathComponent:rel];
        if ([e.fileAttributes[NSFileType] isEqual:NSFileTypeDirectory]) {
            [fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil];
            continue;
        }
        [fm removeItemAtPath:dst error:nil];
        if ([fm copyItemAtPath:src toPath:dst error:nil]) files++;
        else failed++;
    }
    rt_log("[launcher] copied %d files from %s to %s (%d failed)", files, from.UTF8String, to.UTF8String, failed);
}
// At startup: the port's folder is in use but holds no saves or load order, and Application Support does (where they
// were kept before the port's folder could be used). Asked once; the answer is remembered.
static void offer_copy_at_start(void) {
    if (getenv("FNV_DATA_DIR") || !fnv_port_userdata()[0] || strcmp(rt_data_dir, fnv_port_userdata())) return;
    NSString *to = @(rt_data_dir), *from = @(fnv_app_support_dir());
    if (has_player_data(to) || !has_player_data(from)) return;
    CFPropertyListRef asked = CFPreferencesCopyAppValue(CFSTR("FNVDataCopyAsked"), DATA_DOMAIN);
    if (asked) {
        CFRelease(asked);
        return;
    }
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *a = [NSAlert new];
    a.messageText = @"Copy your settings and saves?";
    a.informativeText = [NSString
        stringWithFormat:@"Settings and saves are now kept in %@, which is empty. Your earlier ones are in %@. Copy them "
                         @"over? The originals stay where they are. (Settings and saves, in the launcher, switches "
                         @"between the two.)",
                         to, from];
    [a addButtonWithTitle:@"Copy"];
    [a addButtonWithTitle:@"Start Fresh"];
    NSModalResponse r = [a runModal];
    CFPreferencesSetAppValue(CFSTR("FNVDataCopyAsked"), kCFBooleanTrue, DATA_DOMAIN);
    CFPreferencesAppSynchronize(DATA_DOMAIN);
    if (r == NSAlertFirstButtonReturn) {
        copy_player_data(from, to);
        fnv_display_ini();
    }
}

// The Saves tab: save folders on the left (the port's userdata, Application Support, and folders the player adds,
// kept in the port's preferences as FNVSaveFolders), the saves in the chosen one on the right, newest first, with what
// each one's header says (FNV's .fos:
// "FO3SAVEGAME", header size, version, then fields between '|': the language (64 bytes), screenshot width, height,
// save number, player name, karma title, level, location, play time, each string a 16-bit length then the text; the
// screenshot, RGB, starts 15 + header size bytes in). Copy or move saves to another folder, show them in Finder or
// move them to the Trash, each save with its co-saves (.fme, .nvse, a .bak).
@interface FNVSave : NSObject
@property NSString *path, *stem, *name, *karma, *location, *played;
@property int level, shotW, shotH;
@property NSUInteger shotAt;
@property NSDate *date;
@end
@interface FNVSaves : NSObject <NSTableViewDataSource, NSTableViewDelegate>
@property NSTableView *places, *table;
@property NSImageView *preview;
@property NSTextField *info;
@property NSPopUpButton *sendCopy, *sendMove;
@property NSButton *removePlace;
@property NSArray<NSDictionary<NSString *, NSString *> *> *placeList;   // title, path, added (user folders)
@property NSArray<FNVSave *> *rows;
- (void)reload;
@end

@interface FNVLauncher : NSObject
@property NSWindow *window;
@property NSPopUpButton *quality, *resolution, *mode, *monitor, *upscale, *sample, *data;
@property NSGridRow *monitorRow;   // shown only for fullscreen
@property NSTextField *upInfo;     // the Upscaling tab's summary of what happens to a frame
@property NSButton *vsync, *gamemode, *havok, *hud, *show;
@property Lines *prefs, *ini;
@property NSString *prefsPath, *iniPath;
@property BOOL fresh;   // settings moved to an empty folder: the quality preset is applied again
@property FNVSaves *saves;
@end
@implementation FNVLauncher
// "Settings and saves" changed: the folder is switched now (so "Mods…" opens the manager on it), copying what the old
// one holds when the new one has nothing yet and the player agrees; the originals stay.
- (void)dataChanged:(NSPopUpButton *)p {
    BOOL as = p.indexOfSelectedItem == 1;
    NSString *to = @(as ? fnv_app_support_dir() : fnv_port_userdata()), *from = @(rt_data_dir);
    if (!to.length || [to isEqual:from]) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    if (!has_player_data(to) && has_player_data(from)) {
        NSAlert *a = [NSAlert new];
        a.messageText = @"Copy your settings and saves?";
        a.informativeText = [NSString
            stringWithFormat:@"%@ has no settings or saves yet. Copy them from %@? The originals stay where they are.", to, from];
        [a addButtonWithTitle:@"Copy"];
        [a addButtonWithTitle:@"Start Fresh"];
        [a addButtonWithTitle:@"Cancel"];
        NSModalResponse r = [a runModal];
        if (r == NSAlertThirdButtonReturn) {
            [p selectItemAtIndex:as ? 0 : 1];
            return;
        }
        if (r == NSAlertFirstButtonReturn) {
            copy_player_data(from, to);
        } else
            self.fresh = YES;
    }
    NSString *gd = [to stringByAppendingPathComponent:@"game_dir.txt"];   // the game folder is kept either way
    if (![fm fileExistsAtPath:gd])
        [[NSString stringWithFormat:@"%s\n", rt_game_dir] writeToFile:gd
                                                          atomically:YES
                                                            encoding:NSUTF8StringEncoding
                                                               error:nil];
    // and so is the build's GAME_DIR seen last (game.c), or the new folder would take the build's folder over it
    NSString *bgd = [@(rt_data_dir) stringByAppendingPathComponent:@"build_game_dir.txt"];
    NSString *bgdTo = [to stringByAppendingPathComponent:@"build_game_dir.txt"];
    if ([fm fileExistsAtPath:bgd] && ![fm fileExistsAtPath:bgdTo]) [fm copyItemAtPath:bgd toPath:bgdTo error:nil];
    set_data_choice(as);
    snprintf(rt_data_dir, sizeof rt_data_dir, "%s", to.fileSystemRepresentation);
    fnv_display_ini();
    self.prefsPath = [prefs_dir() stringByAppendingPathComponent:@"FalloutPrefs.ini"];
    self.iniPath = [prefs_dir() stringByAppendingPathComponent:@"Fallout.ini"];
    self.prefs = ini_load(self.prefsPath) ?: [@[ @"[Display]" ] mutableCopy];
    self.ini = ini_load(self.iniPath);
    rt_log("[launcher] settings and saves: %s", rt_data_dir);
    [self.saves reload];
}
// The resolutions offered: common sizes up to the screen's pixels, and the screen's own. Fullscreen on a chosen monitor:
// that monitor's (the framework's RT_F_PANEL_MODE runs fullscreen at its panel's pixels); otherwise the largest screen's.
// The selection is kept when the new list has it, else the screen's own size is picked.
- (void)fillResolutions:(NSString *)want {
    BOOL chosen = self.mode.indexOfSelectedItem == 1 && self.monitor.indexOfSelectedItem > 0;
    int sw = 1920, sh = 1080;
    rt_cocoa_screen_pixels_of(chosen ? self.monitor.titleOfSelectedItem.UTF8String : NULL, &sw, &sh);
    static const int list[][2] = {{1280, 720},  {1280, 800},  {1366, 768},  {1440, 900},
                                  {1600, 900},  {1680, 1050}, {1920, 1080}, {1920, 1200},
                                  {2560, 1440}, {2560, 1600}, {3840, 2160}};
    NSMutableArray<NSString *> *res = [NSMutableArray new];
    for (size_t i = 0; i < sizeof list / sizeof *list; i++)
        if (list[i][0] <= sw && list[i][1] <= sh)
            [res addObject:[NSString stringWithFormat:@"%d × %d", list[i][0], list[i][1]]];
    NSString *native = [NSString stringWithFormat:@"%d × %d", sw, sh];
    if (![res containsObject:native]) [res addObject:native];
    if (!want) want = self.resolution.titleOfSelectedItem;
    [self.resolution removeAllItems];
    [self.resolution addItemsWithTitles:res];
    [self.resolution selectItemWithTitle:want && [res containsObject:want] ? want : native];
    [self fillSamples:0];
}
// The sample resolutions offered for the target resolution: the target itself (no upscaling) and the usual upscaler
// fractions of it, down to the renderer's smallest render scale (0.5). Each item's tag is its percentage. The
// percentage chosen is kept when the target changes; pct 0: the one selected now.
static const int sample_pcts[] = {100, 85, 77, 67, 58, 50};
static NSString *sample_name(int pct) {
    switch (pct) {
    case 100: return @"no upscaling";
    case 77: return @"Ultra Quality";
    case 67: return @"Quality";
    case 58: return @"Balanced";
    case 50: return @"Performance";
    default: return nil;
    }
}
- (void)fillSamples:(int)pct {
    if (!pct) pct = self.sample.selectedItem ? (int)self.sample.selectedTag : 67;
    NSArray<NSString *> *wh = [self.resolution.titleOfSelectedItem componentsSeparatedByString:@" × "];
    int tw = wh.count == 2 ? wh[0].intValue : 1920, th = wh.count == 2 ? wh[1].intValue : 1080;
    [self.sample removeAllItems];
    for (size_t i = 0; i < sizeof sample_pcts / sizeof *sample_pcts; i++) {
        int p = sample_pcts[i];
        NSString *n = sample_name(p);
        NSString *t = [NSString stringWithFormat:@"%ld × %ld   (%d%%%@%@)", lroundf(tw * p / 100.f), lroundf(th * p / 100.f), p,
                                                 n ? @", " : @"", n ?: @""];
        [self.sample addItemWithTitle:t];
        self.sample.lastItem.tag = p;
    }
    if (![self.sample selectItemWithTag:pct]) [self.sample selectItemWithTag:67];
    [self upscaleChanged:nil];
}
- (void)resolutionChanged:(id)sender {
    (void)sender;
    [self fillSamples:0];
}
// what happens to a frame, in a sentence or two: the scene's upscale, then (fullscreen on a screen with more pixels
// than the target) the whole frame's, at present time (the framework's RT_F_METALFX_PRESENT)
- (void)upscaleChanged:(id)sender {
    (void)sender;
    if (!self.upInfo) return;
    NSArray<NSString *> *wh = [self.resolution.titleOfSelectedItem componentsSeparatedByString:@" × "];
    int tw = wh.count == 2 ? wh[0].intValue : 1920, th = wh.count == 2 ? wh[1].intValue : 1080;
    int pct = (int)self.sample.selectedTag;
    NSInteger m = self.upscale.indexOfSelectedItem;   // 0 stretching, 1 spatial, 2 temporal
    self.upscale.enabled = pct < 100;
    NSString *how = @[ @"stretched (bilinear)", @"enlarged with MetalFX Spatial", @"enlarged with MetalFX Temporal" ][(NSUInteger)m];
    NSMutableString *s = [NSMutableString new];
    if (pct < 100)
        [s appendFormat:@"The 3D scene renders at %ld × %ld and is %@ to %d × %d. The HUD and menus are drawn at %d × %d.",
                        lroundf(tw * pct / 100.f), lroundf(th * pct / 100.f), how, tw, th, tw, th];
    else
        [s appendFormat:@"The game renders everything at %d × %d.", tw, th];
    if (self.mode.indexOfSelectedItem == 1) {
        BOOL chosen = self.monitor.indexOfSelectedItem > 0;
        int sw = 0, sh = 0;
        rt_cocoa_screen_pixels_of(chosen ? self.monitor.titleOfSelectedItem.UTF8String : NULL, &sw, &sh);
        double k = MIN((double)sw / tw, (double)sh / th);
        if (k >= 1.05)
            [s appendFormat:@" The screen has %d × %d pixels, so the whole frame is then %@ to %ld × %ld. Pick %d × %d as the "
                            @"target resolution to skip that step.",
                            sw, sh, m == 0 ? @"stretched" : @"enlarged with MetalFX Spatial", lround(floor(tw * k)),
                            lround(floor(th * k)), sw, sh];
    }
    self.upInfo.stringValue = s;
}
- (void)modeChanged:(id)sender {
    (void)sender;
    self.monitorRow.hidden = self.mode.indexOfSelectedItem != 1;
    [self fillResolutions:nil];
}
- (void)monitorChanged:(id)sender {
    (void)sender;
    [self fillResolutions:nil];
}
- (void)play:(id)sender {
    (void)sender;
    // The game is about to read the load order: FNV Mod Manager, if it is open, is closed (it saves every change as
    // it is made, so nothing is lost).
    for (NSRunningApplication *app in
         [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.bmbowdish.fnv-mac-mod-manager"])
        [app forceTerminate];
    [NSApp stopModalWithCode:NSModalResponseOK];
}
- (void)quit:(id)sender {
    (void)sender;
    [NSApp stopModalWithCode:NSModalResponseCancel];
}
- (BOOL)windowShouldClose:(NSWindow *)w {
    (void)w;
    [NSApp stopModalWithCode:NSModalResponseCancel];
    return YES;
}
@end

static NSTextField *label(NSString *s) {
    NSTextField *t = [NSTextField labelWithString:s];
    t.alignment = NSTextAlignmentRight;
    return t;
}
static NSButton *check(NSString *title, BOOL on) {
    NSButton *b = [NSButton checkboxWithTitle:title target:nil action:nil];
    b.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    return b;
}

// ---- Mods live in their own app, FNV Mod Manager (github.com/bmbowdish/fnv-mac-mod-manager): installing mods, the
// load order and which plugins are on. This window only opens it. It is looked for where FNV_MOD_MANAGER says, next
// to this app, in the Applications folders, and in the fnv-mac-mod-manager submodule's build folder, and is told
// where the game, the port's settings and this program are.
@interface FNVModsLink : NSObject
@end
@implementation FNVModsLink
- (void)openManager:(id)s {
    (void)s;
    NSString *name = @"FNV Mod Manager.app", *here = NSBundle.mainBundle.bundlePath;
    NSMutableArray<NSString *> *places = [NSMutableArray new];
    const char *e = getenv("FNV_MOD_MANAGER");
    if (e && *e) [places addObject:@(e)];
    [places addObject:[here.stringByDeletingLastPathComponent stringByAppendingPathComponent:name]];
    [places addObject:[here stringByAppendingPathComponent:name]];
    [places addObject:[@"/Applications" stringByAppendingPathComponent:name]];
    [places addObject:[[NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]
                          stringByAppendingPathComponent:name]];
    for (NSString *up in @[ @"../..", @".." ])   // from build/Fallout New Vegas.app, or from build/ (build/FalloutNV)
        [places addObject:[[[here stringByAppendingPathComponent:up]
                              stringByAppendingPathComponent:@"fnv-mac-mod-manager/build"]
                              stringByAppendingPathComponent:name]
                              .stringByStandardizingPath];
    for (NSString *p in places) {
        if (![NSFileManager.defaultManager fileExistsAtPath:p]) continue;
        NSWorkspaceOpenConfiguration *c = [NSWorkspaceOpenConfiguration configuration];
        c.arguments = @[
            @"--game", @(rt_game_dir), @"--data", @(rt_data_dir), @"--port", NSBundle.mainBundle.executablePath ?: @""
        ];
        c.createsNewApplicationInstance =
            YES;   // so a manager already open for another folder doesn't swallow the arguments
        [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:p]
                                            configuration:c
                                        completionHandler:nil];
        return;
    }
    NSAlert *a = [NSAlert new];
    a.messageText = @"FNV Mod Manager was not found";
    a.informativeText =
        @"It is a separate app. Get it from github.com/bmbowdish/fnv-mac-mod-manager and put it in Applications or next to this app.";
    [a runModal];
}
@end

@interface FNVIni : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property NSArray<NSMutableDictionary *> *all, *shown;   // file, section, key, value, edited
@property NSTableView *table;
@end
@implementation FNVIni
- (instancetype)initWithPrefs:(Lines *)prefs ini:(Lines *)ini {
    if (!(self = [super init])) return nil;
    NSMutableArray *a = [NSMutableArray new];
    NSArray *files = ini ? @[ @"FalloutPrefs.ini", @"Fallout.ini" ] : @[ @"FalloutPrefs.ini" ];
    NSArray *contents = ini ? @[ prefs, ini ] : @[ prefs ];
    for (NSUInteger f = 0; f < files.count; f++) {
        NSString *cur = nil;
        for (NSString *line in contents[f]) {
            NSString *sec = section_of(line);
            if (sec) {
                cur = sec;
                continue;
            }
            NSRange eq = [line rangeOfString:@"="];
            if (!cur || eq.location == NSNotFound || [line hasPrefix:@";"]) continue;
            NSString *k = [[line substringToIndex:eq.location]
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (!k.length) continue;
            [a addObject:[@{
                   @"file" : files[f],
                   @"section" : cur,
                   @"key" : k,
                   @"value" : [line substringFromIndex:eq.location + 1],
                   @"edited" : @NO
               } mutableCopy]];
        }
    }
    _all = a;
    _shown = a;
    return self;
}
- (void)controlTextDidChange:(NSNotification *)n {
    NSString *q = [(NSSearchField *)n.object stringValue];
    _shown =
        q.length
            ? [_all
                  filteredArrayUsingPredicate:[NSPredicate
                                                  predicateWithFormat:@"key CONTAINS[cd] %@ OR section CONTAINS[cd] %@",
                                                                      q, q]]
            : _all;
    [_table reloadData];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t {
    (void)t;
    return (NSInteger)_shown.count;
}
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    (void)t;
    return _shown[(NSUInteger)r][c.identifier];
}
- (void)tableView:(NSTableView *)t setObjectValue:(id)v forTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    (void)t;
    if (![c.identifier isEqual:@"value"]) return;
    NSMutableDictionary *m = _shown[(NSUInteger)r];
    if ([m[@"value"] isEqual:v]) return;
    m[@"value"] = [v description];
    m[@"edited"] = @YES;
}
- (BOOL)tableView:(NSTableView *)t shouldEditTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    (void)t;
    (void)r;
    return [c.identifier isEqual:@"value"];
}
- (NSUInteger)applyToPrefs:(Lines *)prefs ini:(Lines *)ini {
    NSUInteger n = 0;
    for (NSDictionary *m in _all) {
        if (![m[@"edited"] boolValue]) continue;
        Lines *l = [m[@"file"] isEqual:@"Fallout.ini"] ? ini : prefs;
        if (l) {
            ini_set(l, m[@"section"], m[@"key"], m[@"value"]);
            n++;
        }
    }
    return n;
}
@end

static NSScrollView *scrolled(NSTableView *t, CGFloat h) {
    NSScrollView *s = [NSScrollView new];
    s.documentView = t;
    s.hasVerticalScroller = YES;
    s.borderType = NSBezelBorder;
    s.translatesAutoresizingMaskIntoConstraints = NO;
    [s.heightAnchor constraintGreaterThanOrEqualToConstant:h].active = YES;   // at least h; more as the window grows
    [s.widthAnchor constraintGreaterThanOrEqualToConstant:520].active = YES;
    return s;
}
// The window is resizable: v fills its stack view's width (inside the stack's insets), and, with grow, the height the
// other views leave (the stack then fills its height, the views without a size of their own taking the rest)
static void fill(NSView *v, NSStackView *in, BOOL grow) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [v.trailingAnchor constraintEqualToAnchor:in.trailingAnchor constant:-in.edgeInsets.right].active = YES;
    if (grow) {
        in.distribution = NSStackViewDistributionFill;
        [v setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
        [v setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                    forOrientation:NSLayoutConstraintOrientationVertical];
    }
}
static NSTableColumn *column(NSString *ident, NSString *title, CGFloat w, BOOL editable) {
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:ident];
    c.title = title;
    c.width = w;
    c.editable = editable;
    return c;
}

// returns 0 to quit, 1 to play
// The game folder isn't known yet: the player is asked for it (game.c remembers the answer).
@implementation FNVSave
@end
typedef struct {
    const uint8_t *b;
    NSUInteger n, p;
    BOOL bad;
} SaveCur;
static void save_bar(SaveCur *c) {
    if (c->p < c->n && c->b[c->p] == '|') c->p++;
    else c->bad = YES;
}
static uint32_t save_u32(SaveCur *c) {
    uint32_t v = 0;
    if (c->p + 4 <= c->n) memcpy(&v, c->b + c->p, 4);
    else c->bad = YES;
    c->p += 4;
    save_bar(c);
    return v;
}
static NSString *save_str(SaveCur *c) {
    uint16_t l = 0;
    if (c->p + 2 <= c->n) memcpy(&l, c->b + c->p, 2);
    else c->bad = YES;
    c->p += 2;
    save_bar(c);
    NSString *s = nil;
    if (!c->bad && c->p + l <= c->n)
        s = [[NSString alloc] initWithBytes:c->b + c->p length:l encoding:NSWindowsCP1252StringEncoding];
    else c->bad = YES;
    c->p += l;
    save_bar(c);
    return s ?: @"";
}
static FNVSave *read_save(NSString *path) {
    FNVSave *s = [FNVSave new];
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    NSData *d = [fh readDataOfLength:2048];
    [fh closeFile];
    SaveCur c = {d.bytes, d.length, 11, NO};
    if (d.length < 100 || memcmp(d.bytes, "FO3SAVEGAME", 11)) return s;
    uint32_t hsize;
    memcpy(&hsize, c.b + 11, 4);
    c.p = 19;
    save_bar(&c);
    c.p += 64;   // the language
    save_bar(&c);
    int w = (int)save_u32(&c), h = (int)save_u32(&c);
    save_u32(&c);   // save number
    NSString *name = save_str(&c), *karma = save_str(&c);
    int level = (int)save_u32(&c);
    NSString *loc = save_str(&c), *played = save_str(&c);
    if (c.bad) return s;
    s.name = name, s.karma = karma, s.level = level, s.location = loc;
    NSArray<NSString *> *hms = [played componentsSeparatedByString:@"."];   // "001.24.58"
    s.played = hms.count == 3 ? [NSString stringWithFormat:@"%d:%@:%@", hms[0].intValue, hms[1], hms[2]] : played;
    if (w > 0 && h > 0 && w <= 4096 && h <= 4096) s.shotW = w, s.shotH = h, s.shotAt = 15 + hsize;
    return s;
}
static NSImage *save_picture(FNVSave *s) {
    if (!s.shotW) return nil;
    NSUInteger len = (NSUInteger)s.shotW * s.shotH * 3;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:s.path];
    [fh seekToFileOffset:s.shotAt];
    NSData *d = [fh readDataOfLength:len];
    [fh closeFile];
    if (d.length != len) return nil;
    NSBitmapImageRep *r = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                  pixelsWide:s.shotW
                                                                  pixelsHigh:s.shotH
                                                               bitsPerSample:8
                                                             samplesPerPixel:3
                                                                    hasAlpha:NO
                                                                    isPlanar:NO
                                                              colorSpaceName:NSDeviceRGBColorSpace
                                                                 bytesPerRow:(NSInteger)s.shotW * 3
                                                                bitsPerPixel:24];
    memcpy(r.bitmapData, d.bytes, len);
    NSImage *im = [[NSImage alloc] initWithSize:NSMakeSize(s.shotW, s.shotH)];
    [im addRepresentation:r];
    return im;
}
static NSString *const kSavesSub = @"My Games/FalloutNV/Saves";
// a save's files: <stem>.fos and every <stem>.<anything> beside it (co-saves, backups)
static NSArray<NSString *> *save_files(FNVSave *s) {
    NSString *dir = s.path.stringByDeletingLastPathComponent, *pre = [s.stem stringByAppendingString:@"."];
    NSMutableArray<NSString *> *out = [NSMutableArray new];
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
        if ([f hasPrefix:pre]) [out addObject:[dir stringByAppendingPathComponent:f]];
    return out;
}
static NSArray<NSString *> *added_folders(void) {
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("FNVSaveFolders"), DATA_DOMAIN);
    NSArray *a = v ? (__bridge_transfer NSArray *)v : nil;
    return [a isKindOfClass:NSArray.class] ? a : @[];
}
static void set_added_folders(NSArray<NSString *> *a) {
    CFPreferencesSetAppValue(CFSTR("FNVSaveFolders"), (__bridge CFArrayRef)a, DATA_DOMAIN);
    CFPreferencesAppSynchronize(DATA_DOMAIN);
}
@implementation FNVSaves
- (NSString *)dir {
    NSInteger i = self.places.selectedRow;
    return i >= 0 && (NSUInteger)i < self.placeList.count ? self.placeList[(NSUInteger)i][@"path"] : nil;
}
// the folders; the one the game uses now is marked, and chosen when nothing else was
- (void)reload {
    NSString *keep = [self dir], *game = [@(rt_data_dir) stringByAppendingPathComponent:kSavesSub];
    NSMutableArray *l = [NSMutableArray new];
    if (fnv_port_userdata()[0])
        [l addObject:@{@"title" : @"userdata", @"path" : [@(fnv_port_userdata()) stringByAppendingPathComponent:kSavesSub]}];
    [l addObject:@{@"title" : @"Application Support", @"path" : [@(fnv_app_support_dir()) stringByAppendingPathComponent:kSavesSub]}];
    if (getenv("FNV_DATA_DIR")) [l addObject:@{@"title" : @"FNV_DATA_DIR", @"path" : game}];
    for (NSString *f in added_folders()) [l addObject:@{@"title" : f.lastPathComponent, @"path" : f, @"added" : @"1"}];
    self.placeList = l;
    [self.places reloadData];
    NSUInteger pick = 0;
    for (NSUInteger i = 0; i < l.count; i++)
        if ([l[i][@"path"] isEqual:keep ?: game]) pick = i;
    [self.places selectRowIndexes:[NSIndexSet indexSetWithIndex:pick] byExtendingSelection:NO];
    [self reloadSaves];
}
- (void)reloadSaves {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = [self dir];
    NSMutableArray<FNVSave *> *r = [NSMutableArray new];
    for (NSString *f in dir ? [fm contentsOfDirectoryAtPath:dir error:nil] : @[]) {
        if ([f.pathExtension caseInsensitiveCompare:@"fos"] != NSOrderedSame) continue;
        NSString *p = [dir stringByAppendingPathComponent:f];
        FNVSave *s = read_save(p);
        s.path = p, s.stem = f.stringByDeletingPathExtension;
        s.date = [fm attributesOfItemAtPath:p error:nil].fileModificationDate ?: NSDate.distantPast;
        [r addObject:s];
    }
    [r sortUsingComparator:^NSComparisonResult(FNVSave *a, FNVSave *b) { return [b.date compare:a.date]; }];
    self.rows = r;
    [self.table reloadData];
    // Copy To / Move To: the other folders
    for (NSPopUpButton *b in @[ self.sendCopy, self.sendMove ]) {
        while (b.numberOfItems > 1) [b removeItemAtIndex:1];
        for (NSDictionary *pl in self.placeList) {
            if ([pl[@"path"] isEqual:dir]) continue;
            [b addItemWithTitle:pl[@"title"]];
            b.lastItem.representedObject = pl[@"path"];
            b.lastItem.toolTip = pl[@"path"];
        }
    }
    NSInteger i = self.places.selectedRow;
    self.removePlace.enabled = i >= 0 && (NSUInteger)i < self.placeList.count && self.placeList[(NSUInteger)i][@"added"];
    [self showSelection];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t {
    return (NSInteger)(t == self.places ? self.placeList.count : self.rows.count);
}
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)row {
    if (t == self.places) {
        NSDictionary *pl = self.placeList[(NSUInteger)row];
        BOOL game = [pl[@"path"] isEqual:[@(rt_data_dir) stringByAppendingPathComponent:kSavesSub]];
        return game ? [pl[@"title"] stringByAppendingString:@" (game)"] : pl[@"title"];
    }
    FNVSave *s = self.rows[(NSUInteger)row];
    NSString *k = c.identifier;
    if ([k isEqual:@"name"]) return s.name ?: s.stem;
    if ([k isEqual:@"level"]) return s.level ? @(s.level).stringValue : @"";
    if ([k isEqual:@"location"]) return s.location ?: @"";
    if ([k isEqual:@"played"]) return s.played ?: @"";
    return [NSDateFormatter localizedStringFromDate:s.date
                                          dateStyle:NSDateFormatterShortStyle
                                          timeStyle:NSDateFormatterShortStyle];
}
- (NSString *)tableView:(NSTableView *)t toolTipForCell:(NSCell *)cell rect:(NSRectPointer)rect
            tableColumn:(NSTableColumn *)c row:(NSInteger)row mouseLocation:(NSPoint)m {
    (void)cell, (void)rect, (void)c, (void)m;
    return t == self.places ? self.placeList[(NSUInteger)row][@"path"] : self.rows[(NSUInteger)row].stem;
}
- (NSArray<FNVSave *> *)selected {
    NSMutableArray<FNVSave *> *out = [NSMutableArray new];
    [self.table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        (void)stop;
        if (i < self.rows.count) [out addObject:self.rows[i]];
    }];
    return out;
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    if (n.object == self.places) [self reloadSaves];
    else [self showSelection];
}
- (void)showSelection {
    NSArray<FNVSave *> *sel = [self selected];
    FNVSave *s = sel.count == 1 ? sel[0] : nil;
    self.preview.image = s ? save_picture(s) : nil;
    if (s && s.name)
        self.info.stringValue = [NSString stringWithFormat:@"%@, level %d, %@\n%@, played %@\n%@", s.name, s.level,
                                                           s.karma, s.location, s.played, s.stem];
    else if (s)
        self.info.stringValue = [NSString stringWithFormat:@"%@\n(the header could not be read)", s.stem];
    else
        self.info.stringValue = sel.count ? [NSString stringWithFormat:@"%lu saves selected", (unsigned long)sel.count]
                                          : [NSString stringWithFormat:@"%lu saves", (unsigned long)self.rows.count];
    self.sendCopy.enabled = self.sendMove.enabled = sel.count > 0;
}
- (void)addPlace:(id)sender {
    (void)sender;
    NSOpenPanel *op = [NSOpenPanel openPanel];
    op.canChooseDirectories = YES, op.canChooseFiles = NO, op.canCreateDirectories = YES;
    op.prompt = @"Add";
    op.message = @"A folder to keep saves in. It appears in the list, and saves can be copied or moved to and from it.";
    if ([op runModal] != NSModalResponseOK) return;
    NSString *p = op.URL.path;
    NSMutableArray *a = [added_folders() mutableCopy];
    if (![a containsObject:p]) [a addObject:p];
    set_added_folders(a);
    [self reload];
    for (NSUInteger i = 0; i < self.placeList.count; i++)
        if ([self.placeList[i][@"path"] isEqual:p])
            [self.places selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
}
- (void)removePlace:(id)sender {
    (void)sender;
    NSInteger i = self.places.selectedRow;
    if (i < 0 || (NSUInteger)i >= self.placeList.count || !self.placeList[(NSUInteger)i][@"added"]) return;
    NSMutableArray *a = [added_folders() mutableCopy];
    [a removeObject:self.placeList[(NSUInteger)i][@"path"]];   // only from the list: the folder and its saves stay
    set_added_folders(a);
    [self.places selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [self reload];
}
// copy or move the selected saves, each with its co-saves; a save already in the folder (same .fos name) is left alone
- (void)transfer:(NSPopUpButton *)b move:(BOOL)move {
    NSString *dst = b.selectedItem.representedObject;
    [b selectItemAtIndex:0];
    NSArray<FNVSave *> *sel = [self selected];
    if (!dst || !sel.count) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil];
    int done = 0, there = 0, failed = 0;
    for (FNVSave *s in sel) {
        if ([fm fileExistsAtPath:[dst stringByAppendingPathComponent:s.path.lastPathComponent]]) {
            there++;
            continue;
        }
        BOOL ok = YES;
        for (NSString *f in save_files(s)) {
            NSString *to = [dst stringByAppendingPathComponent:f.lastPathComponent];
            ok &= move ? [fm moveItemAtPath:f toPath:to error:nil] : [fm copyItemAtPath:f toPath:to error:nil];
        }
        if (ok) done++;
        else failed++;
    }
    rt_log("[launcher] %s %d saves to %s (%d already there, %d failed)", move ? "moved" : "copied", done, dst.UTF8String,
           there, failed);
    if (there || failed) {
        NSAlert *a = [NSAlert new];
        a.messageText = [NSString stringWithFormat:@"%@ %d of %lu save%@.", move ? @"Moved" : @"Copied", done,
                                                   (unsigned long)sel.count, sel.count == 1 ? @"" : @"s"];
        NSMutableArray *why = [NSMutableArray new];
        if (there) [why addObject:[NSString stringWithFormat:@"%d already had a save of the same name there and %@ left as %@.",
                                                             there, there == 1 ? @"was" : @"were", there == 1 ? @"it was" : @"they were"]];
        if (failed) [why addObject:[NSString stringWithFormat:@"%d could not be %@ completely.", failed, move ? @"moved" : @"copied"]];
        a.informativeText = [why componentsJoinedByString:@" "];
        [a runModal];
    }
    [self reloadSaves];
}
- (void)doCopy:(NSPopUpButton *)b { [self transfer:b move:NO]; }
- (void)doMove:(NSPopUpButton *)b { [self transfer:b move:YES]; }
- (void)showInFinder:(id)sender {
    (void)sender;
    NSMutableArray<NSURL *> *urls = [NSMutableArray new];
    for (FNVSave *s in [self selected]) [urls addObject:[NSURL fileURLWithPath:s.path]];
    if (urls.count) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:urls];
    else if ([self dir]) {
        [NSFileManager.defaultManager createDirectoryAtPath:[self dir] withIntermediateDirectories:YES attributes:nil error:nil];
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:[self dir]]];
    }
}
- (void)trash:(id)sender {
    (void)sender;
    NSArray<FNVSave *> *sel = [self selected];
    if (!sel.count) return;
    NSAlert *a = [NSAlert new];
    a.messageText = sel.count == 1 ? [NSString stringWithFormat:@"Move “%@” to the Trash?", sel[0].stem]
                                   : [NSString stringWithFormat:@"Move %lu saves to the Trash?", (unsigned long)sel.count];
    a.informativeText = @"Their co-saves go with them. You can put them back from the Trash.";
    [a addButtonWithTitle:@"Move to Trash"];
    [a addButtonWithTitle:@"Cancel"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    for (FNVSave *s in sel)
        for (NSString *f in save_files(s))
            [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:f] resultingItemURL:nil error:nil];
    [self reloadSaves];
}
@end

int fnv_ask_game_dir(char *out, size_t n) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp activateIgnoringOtherApps:YES];
        for (;;) {
            NSOpenPanel *p = [NSOpenPanel openPanel];
            p.canChooseDirectories = YES;
            p.canChooseFiles = NO;
            p.allowsMultipleSelection = NO;
            p.message = @"Choose your Fallout: New Vegas folder (the one with FalloutNV.exe and Data).";
            p.prompt = @"Choose";
            if ([p runModal] != NSModalResponseOK || !p.URL) return 0;
            NSString *dir = p.URL.path;
            if ([NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:@"FalloutNV.exe"]]) {
                snprintf(out, n, "%s", dir.fileSystemRepresentation);
                return 1;
            }
            NSAlert *a = [NSAlert new];
            a.messageText = @"That folder has no FalloutNV.exe";
            a.informativeText =
                @"Choose the folder the game is installed in: the one that holds FalloutNV.exe and the Data folder.";
            [a runModal];
        }
    }
}
// The sample resolution as a percentage of the target's. Settings from before the Upscaling tab: upscaling "Off" was
// 100%, otherwise the render scale's name.
static int sample_pct(NSUserDefaults *d) {
    NSInteger p = [d integerForKey:@"FNVSamplePercent"];
    if (p >= 50 && p <= 100) return (int)p;
    if ([[d stringForKey:@"FNVUpscaling"] isEqual:@"Off"]) return 100;
    NSString *sc = [d stringForKey:@"FNVRenderScale"];
    return [sc hasPrefix:@"Ultra"] ? 77 : [sc hasPrefix:@"Balanced"] ? 58 : [sc hasPrefix:@"Performance"] ? 50 : 67;
}
int fnv_launcher(void) {
    @autoreleasepool {
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        [d registerDefaults:@{
            @"FNVShowLauncher" : @YES,
            @"FNVHavokFix" : @YES,
            @"FNVUpscaling" : @"Temporal"
        }];
        offer_copy_at_start();
        const char *env = getenv("FNV_LAUNCHER");
        BOOL show = env ? atoi(env) != 0
                        : [d boolForKey:@"FNVShowLauncher"] || (NSEvent.modifierFlags & NSEventModifierFlagOption);
        NSString *prefsPath = [prefs_dir() stringByAppendingPathComponent:@"FalloutPrefs.ini"];
        NSString *iniPath = [prefs_dir() stringByAppendingPathComponent:@"Fallout.ini"];
        Lines *prefs = ini_load(prefsPath) ?: [@[ @"[Display]" ] mutableCopy];
        Lines *ini = ini_load(iniPath);
        NSString *applied = [d stringForKey:@"FNVPreset"];

        if (show) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
            FNVLauncher *L = [FNVLauncher new];
            L.prefs = prefs, L.ini = ini, L.prefsPath = prefsPath, L.iniPath = iniPath;

            L.data = [NSPopUpButton new];
            [L.data addItemsWithTitles:@[ @"In the port's folder (userdata)", @"Application Support" ]];
            [L.data selectItemAtIndex:fnv_port_userdata()[0] && !strcmp(rt_data_dir, fnv_port_userdata()) ? 0 : 1];
            [L.data itemAtIndex:0].enabled = fnv_port_userdata()[0] != 0;
            L.data.autoenablesItems = NO;
            L.data.toolTip = [NSString stringWithFormat:@"Where Fallout.ini, saves and the mod load order are kept.\n%s\n%s",
                                                        fnv_port_userdata()[0] ? fnv_port_userdata() : "(no port folder)",
                                                        fnv_app_support_dir()];
            L.data.target = L;
            L.data.action = @selector(dataChanged:);
            L.data.enabled = getenv("FNV_DATA_DIR") == NULL;

            L.quality = [NSPopUpButton new];
            [L.quality addItemsWithTitles:presets()];
            [L.quality selectItemWithTitle:applied ?: @"High"];

            int cw = [ini_get(prefs, @"Display", @"iSize W") intValue] ?: 1280,
                ch = [ini_get(prefs, @"Display", @"iSize H") intValue] ?: 720;
            // the Upscaling tab: the target resolution (the game's, the HUD and menus drawn at it), the sample
            // resolution (the 3D scene's, a fraction of the target) and how the scene is enlarged to the target
            L.resolution = [NSPopUpButton new];   // filled once the display mode and monitor are known (fillResolutions)
            L.resolution.target = L;
            L.resolution.action = @selector(resolutionChanged:);
            L.sample = [NSPopUpButton new];       // filled for the target (fillSamples)
            L.sample.target = L;
            L.sample.action = @selector(upscaleChanged:);
            L.upscale = [NSPopUpButton new];
            [L.upscale addItemsWithTitles:@[ @"Stretching", @"MetalFX Spatial", @"MetalFX Temporal" ]];
            NSString *up = [d stringForKey:@"FNVUpscaling"];
            [L.upscale selectItemAtIndex:[up isEqual:@"Stretch"] ? 0 : [up isEqual:@"Spatial"] ? 1 : 2];
            L.upscale.target = L;
            L.upscale.action = @selector(upscaleChanged:);
            L.upInfo = [NSTextField wrappingLabelWithString:@""];
            L.upInfo.font = [NSFont systemFontOfSize:11];
            L.upInfo.textColor = NSColor.secondaryLabelColor;
            L.upInfo.preferredMaxLayoutWidth = 520;
            L.mode = [NSPopUpButton new];
            [L.mode addItemsWithTitles:@[ @"Windowed", @"Fullscreen" ]];
            [L.mode selectItemAtIndex:[ini_get(prefs, @"Display", @"bFull Screen") intValue] ? 1 : 0];
            L.mode.target = L;
            L.mode.action = @selector(modeChanged:);
            // the monitor fullscreen goes to, by its name in macOS's Displays settings (the framework's RT_DISPLAY)
            L.monitor = [NSPopUpButton new];
            [L.monitor addItemWithTitle:@"Automatic (the one in use)"];
            for (NSScreen *sc in NSScreen.screens) [L.monitor addItemWithTitle:sc.localizedName];
            NSString *mon = [d stringForKey:@"FNVDisplay"];
            if (mon.length && [L.monitor itemWithTitle:mon]) [L.monitor selectItemWithTitle:mon];
            L.monitor.toolTip = @"The monitor the game goes fullscreen on. Automatic: the one you're using when it starts.";
            L.monitor.target = L;
            L.monitor.action = @selector(monitorChanged:);
            [L fillResolutions:[NSString stringWithFormat:@"%d × %d", cw, ch]];
            [L fillSamples:sample_pct(d)];

            NSString *pi = ini_get(prefs, @"Display", @"iPresentInterval")
                               ?: (ini ? ini_get(ini, @"Display", @"iPresentInterval") : nil);
            L.vsync = check(@"VSync (frame rate capped at the display's refresh rate)", pi ? [pi intValue] != 0 : YES);
            L.gamemode =
                check(@"Game Mode (macOS full screen; macOS then holds the frame rate at the display's refresh rate)",
                      [d boolForKey:@"FNVGameMode"]);
            L.havok = check(@"High frame rate fixes (game clock and Havok physics above 60 fps)",
                            [d boolForKey:@"FNVHavokFix"]);
#if RT_METAL_HUD
            L.hud = check(@"Metal performance HUD (frame rate, frame time, GPU time and memory on the game window)",
                          [d boolForKey:@"FNVMetalHUD"]);
#endif
            L.show = check(@"Show this window at startup (otherwise hold Option while launching)",
                           [d boolForKey:@"FNVShowLauncher"]);

            NSGridView *grid = [NSGridView gridViewWithViews:@[
                @[ label(@"Quality:"), L.quality ],
                @[ label(@"Display:"), L.mode ],
                @[ label(@"Monitor:"), L.monitor ],
                @[ label(@"Settings and saves:"), L.data ],
            ]];
            // the checkboxes, in this order (the HUD only in builds that have it)
            for (NSButton *b in @[ L.gamemode, L.vsync, L.hud ?: (id)NSNull.null, L.havok, L.show ])
                if (b != (id)NSNull.null) [grid addRowWithViews:@[ NSGridCell.emptyContentView, b ]];
            grid.rowSpacing = 10;
            grid.columnSpacing = 8;
            [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
            [grid rowAtIndex:4].topPadding = 6;   // the checkboxes
            L.monitorRow = [grid rowAtIndex:2];
            L.monitorRow.hidden = L.mode.indexOfSelectedItem != 1;

            NSButton *quit = [NSButton buttonWithTitle:@"Quit" target:L action:@selector(quit:)];
            quit.keyEquivalent = @"\033";
            NSButton *play = [NSButton buttonWithTitle:@"Play" target:L action:@selector(play:)];
            play.keyEquivalent = @"\r";
            __attribute__((objc_precise_lifetime)) FNVModsLink *mods =
                [FNVModsLink new];   // the button does not keep its target
            NSButton *mgrb = [NSButton buttonWithTitle:@"Mods…" target:mods action:@selector(openManager:)];
            mgrb.toolTip = @"Opens FNV Mod Manager: install mods, set the load order, turn plugins on and off.";
            NSStackView *buttons = [NSStackView stackViewWithViews:@[ mgrb, quit, play ]];
            NSTextField *title = [NSTextField labelWithString:@"Fallout: New Vegas"];
            title.font = [NSFont boldSystemFontOfSize:18];
            NSTextField *note = [NSTextField
                labelWithString:
                    @"Quality presets replace your graphics settings with the game's own Low to Ultra (VeryHigh.ini) values."];
            note.font = [NSFont systemFontOfSize:11];
            note.textColor = NSColor.secondaryLabelColor;
            // the settings keep their size at the top of the tab; a larger window adds empty space below them
            for (int o = 0; o < 2; o++)
                [grid setContentHuggingPriority:NSLayoutPriorityRequired - 1 forOrientation:(NSLayoutConstraintOrientation)o];
            NSView *spacer = [NSView new];
            NSStackView *settings = [NSStackView stackViewWithViews:@[ grid, note, spacer ]];
            settings.orientation = NSUserInterfaceLayoutOrientationVertical;
            settings.alignment = NSLayoutAttributeLeading;
            settings.spacing = 14;
            settings.edgeInsets = NSEdgeInsetsMake(14, 12, 12, 12);
            fill(spacer, settings, YES);

            // Upscaling
            NSGridView *ugrid = [NSGridView gridViewWithViews:@[
                @[ label(@"Target resolution:"), L.resolution ],
                @[ label(@"Sample resolution:"), L.sample ],
                @[ label(@"Upscaling method:"), L.upscale ],
            ]];
            ugrid.rowSpacing = 10;
            ugrid.columnSpacing = 8;
            [ugrid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
            for (int o = 0; o < 2; o++)
                [ugrid setContentHuggingPriority:NSLayoutPriorityRequired - 1 forOrientation:(NSLayoutConstraintOrientation)o];
            NSTextField *unote = [NSTextField
                wrappingLabelWithString:@"Target: the resolution the game runs at, and the size of its window. Sample: the "
                                        @"resolution the 3D scene renders at before it's enlarged to the target. A lower sample "
                                        @"resolution is faster. Temporal upscaling is the sharpest."];
            unote.font = [NSFont systemFontOfSize:11];
            unote.textColor = NSColor.secondaryLabelColor;
            unote.preferredMaxLayoutWidth = 520;
            NSView *uspacer = [NSView new];
            NSStackView *upscaling = [NSStackView stackViewWithViews:@[ ugrid, L.upInfo, unote, uspacer ]];
            upscaling.orientation = NSUserInterfaceLayoutOrientationVertical;
            upscaling.alignment = NSLayoutAttributeLeading;
            upscaling.spacing = 14;
            upscaling.edgeInsets = NSEdgeInsetsMake(14, 12, 12, 12);
            fill(uspacer, upscaling, YES);

            // INI
            FNVIni *inis = [[FNVIni alloc] initWithPrefs:prefs ini:ini];
            NSTableView *it = [NSTableView new];
            [it addTableColumn:column(@"file", @"File", 110, NO)];
            [it addTableColumn:column(@"section", @"Section", 100, NO)];
            [it addTableColumn:column(@"key", @"Setting", 190, NO)];
            [it addTableColumn:column(@"value", @"Value", 120, YES)];
            it.dataSource = inis;
            it.delegate = inis;
            it.usesAlternatingRowBackgroundColors = YES;
            inis.table = it;
            NSSearchField *search = [NSSearchField new];
            search.placeholderString = @"Filter settings";
            search.delegate = inis;
            NSTextField *inote = [NSTextField
                labelWithString:@"Double-click a value to change it. Saved to My Games/FalloutNV when you press Play."];
            inote.font = [NSFont systemFontOfSize:11];
            inote.textColor = NSColor.secondaryLabelColor;
            NSScrollView *its = scrolled(it, 260);
            NSStackView *iniView = [NSStackView stackViewWithViews:@[ search, its, inote ]];
            iniView.orientation = NSUserInterfaceLayoutOrientationVertical;
            iniView.alignment = NSLayoutAttributeLeading;
            iniView.edgeInsets = NSEdgeInsetsMake(12, 12, 12, 12);
            fill(search, iniView, NO);
            fill(its, iniView, YES);

            // Saves
            FNVSaves *saves = [FNVSaves new];
            L.saves = saves;
            NSTableView *pt = [NSTableView new];
            [pt addTableColumn:column(@"place", @"Save folders", 150, NO)];
            pt.dataSource = saves;
            pt.delegate = saves;
            saves.places = pt;
            NSScrollView *ps = scrolled(pt, 170);
            for (NSLayoutConstraint *k in ps.constraints)
                if (k.firstAttribute == NSLayoutAttributeWidth) k.active = NO;
            [ps.widthAnchor constraintEqualToConstant:160].active = YES;
            NSButton *addp = [NSButton buttonWithTitle:@"+" target:saves action:@selector(addPlace:)];
            NSButton *remp = [NSButton buttonWithTitle:@"−" target:saves action:@selector(removePlace:)];
            addp.toolTip = @"Add a folder to keep saves in";
            remp.toolTip = @"Remove the folder from this list (its saves stay where they are)";
            saves.removePlace = remp;
            NSStackView *pbuttons = [NSStackView stackViewWithViews:@[ addp, remp ]];
            NSStackView *pside = [NSStackView stackViewWithViews:@[ ps, pbuttons ]];
            pside.orientation = NSUserInterfaceLayoutOrientationVertical;
            pside.alignment = NSLayoutAttributeLeading;
            pside.distribution = NSStackViewDistributionFill;
            [ps setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];

            NSTableView *st = [NSTableView new];
            [st addTableColumn:column(@"name", @"Character", 80, NO)];
            [st addTableColumn:column(@"level", @"Level", 38, NO)];
            [st addTableColumn:column(@"location", @"Location", 120, NO)];
            [st addTableColumn:column(@"played", @"Played", 56, NO)];
            [st addTableColumn:column(@"date", @"Saved", 120, NO)];
            st.allowsMultipleSelection = YES;
            st.usesAlternatingRowBackgroundColors = YES;
            st.dataSource = saves;
            st.delegate = saves;
            saves.table = st;
            NSScrollView *ss = scrolled(st, 170);
            for (NSLayoutConstraint *k in ss.constraints)
                if (k.firstAttribute == NSLayoutAttributeWidth) k.active = NO;
            [ss.widthAnchor constraintGreaterThanOrEqualToConstant:420].active = YES;
            NSStackView *top = [NSStackView stackViewWithViews:@[ pside, ss ]];
            top.alignment = NSLayoutAttributeTop;
            top.distribution = NSStackViewDistributionFill;
            [ss setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
            [pside.bottomAnchor constraintEqualToAnchor:top.bottomAnchor].active = YES;
            [ss.bottomAnchor constraintEqualToAnchor:top.bottomAnchor].active = YES;

            saves.preview = [NSImageView new];
            saves.preview.imageScaling = NSImageScaleProportionallyUpOrDown;
            saves.preview.translatesAutoresizingMaskIntoConstraints = NO;
            [saves.preview.widthAnchor constraintEqualToConstant:224].active = YES;
            [saves.preview.heightAnchor constraintEqualToConstant:126].active = YES;
            saves.info = [NSTextField wrappingLabelWithString:@""];
            saves.info.font = [NSFont systemFontOfSize:12];
            saves.info.textColor = NSColor.secondaryLabelColor;
            saves.sendCopy = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
            [saves.sendCopy addItemWithTitle:@"Copy To"];
            saves.sendCopy.target = saves, saves.sendCopy.action = @selector(doCopy:);
            saves.sendMove = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
            [saves.sendMove addItemWithTitle:@"Move To"];
            saves.sendMove.target = saves, saves.sendMove.action = @selector(doMove:);
            NSStackView *sbuttons = [NSStackView stackViewWithViews:@[
                saves.sendCopy, saves.sendMove,
                [NSButton buttonWithTitle:@"Show in Finder" target:saves action:@selector(showInFinder:)],
                [NSButton buttonWithTitle:@"Move to Trash…" target:saves action:@selector(trash:)],
            ]];
            NSStackView *sside = [NSStackView stackViewWithViews:@[ saves.info, sbuttons ]];
            sside.orientation = NSUserInterfaceLayoutOrientationVertical;
            sside.alignment = NSLayoutAttributeLeading;
            NSStackView *sbottom = [NSStackView stackViewWithViews:@[ saves.preview, sside ]];
            sbottom.alignment = NSLayoutAttributeTop;
            NSTextField *snote = [NSTextField
                labelWithString:@"The game loads saves from the folder marked (game). Copy or move saves there to play them."];
            snote.font = [NSFont systemFontOfSize:11];
            snote.textColor = NSColor.secondaryLabelColor;
            NSStackView *savesView = [NSStackView stackViewWithViews:@[ top, sbottom, snote ]];
            savesView.orientation = NSUserInterfaceLayoutOrientationVertical;
            savesView.alignment = NSLayoutAttributeLeading;
            savesView.edgeInsets = NSEdgeInsetsMake(12, 12, 12, 12);
            fill(top, savesView, YES);
            [saves reload];

            NSTabView *tabs = [NSTabView new];
            NSArray *tabViews = @[ settings, upscaling, savesView, iniView ],
                    *tabNames = @[ @"Settings", @"Upscaling", @"Saves", @"INI" ];
            // Each tab's view sits in a container the tab view sizes, pinned to all its edges, so it follows the window
            // (the tab view sizes only the view it holds, by its frame); the tab view is never smaller than the largest
            // tab's contents
            CGFloat minw = 580, minh = 0;
            for (NSUInteger i = 0; i < tabViews.count; i++) {
                NSStackView *v = tabViews[i];
                NSSize fit = v.fittingSize;
                minw = MAX(minw, fit.width), minh = MAX(minh, fit.height);
                NSView *box = [NSView new];
                box.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
                v.translatesAutoresizingMaskIntoConstraints = NO;
                [box addSubview:v];
                [NSLayoutConstraint activateConstraints:@[
                    [v.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
                    [v.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
                    [v.topAnchor constraintEqualToAnchor:box.topAnchor],
                    [v.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
                ]];
                NSTabViewItem *ti = [NSTabViewItem tabViewItemWithViewController:[NSViewController new]];
                ti.viewController.view = box;
                ti.label = tabNames[i];
                [tabs addTabViewItem:ti];
            }
            tabs.translatesAutoresizingMaskIntoConstraints = NO;
            [tabs.widthAnchor constraintGreaterThanOrEqualToConstant:minw + 20].active = YES;
            [tabs.heightAnchor constraintGreaterThanOrEqualToConstant:minh + 40].active = YES;   // with the tab strip

            NSStackView *stack = [NSStackView stackViewWithViews:@[ title, tabs, buttons ]];
            stack.orientation = NSUserInterfaceLayoutOrientationVertical;
            stack.alignment = NSLayoutAttributeLeading;
            stack.spacing = 14;
            stack.edgeInsets = NSEdgeInsetsMake(20, 24, 20, 24);
            buttons.translatesAutoresizingMaskIntoConstraints = NO;
            [buttons.trailingAnchor constraintEqualToAnchor:stack.trailingAnchor constant:-24].active = YES;
            fill(tabs, stack, YES);

            L.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 480)
                                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                             NSWindowStyleMaskResizable
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
            L.window.title = @"Fallout: New Vegas";
            L.window.contentView = stack;
            L.window.delegate = (id<NSWindowDelegate>)L;
            [stack layoutSubtreeIfNeeded];
            L.window.contentMinSize = stack.fittingSize;   // no smaller than everything at its smallest
            [L.window center];
            L.window.frameAutosaveName = @"FNVLauncher";   // the size and place it was left at, next time
            [L.window makeKeyAndOrderFront:nil];
            [NSApp activateIgnoringOtherApps:YES];
            NSModalResponse r = [NSApp runModalForWindow:L.window];
            [L.window orderOut:nil];
            if (r != NSModalResponseOK) return 0;

            NSString *preset = L.quality.titleOfSelectedItem;
            if (![preset isEqual:applied] || L.fresh) {
                NSString *pf = preset_file(preset);
                Lines *pl = pf ? ini_load(pf) : nil;
                if (pl) {
                    ini_merge(L.prefs, pl);
                    [d setObject:preset forKey:@"FNVPreset"];
                    rt_log("[launcher] quality %s (%s)", preset.UTF8String, pf.lastPathComponent.UTF8String);
                } else
                    rt_log("[launcher] no preset file for %s in the game folder", preset.UTF8String);
            }
            NSUInteger edits = [inis applyToPrefs:L.prefs ini:L.ini];
            if (edits) rt_log("[launcher] %lu INI settings changed", (unsigned long)edits);
            NSArray<NSString *> *wh = [L.resolution.titleOfSelectedItem componentsSeparatedByString:@" × "];
            NSDictionary<NSString *, NSString *> *disp = @{
                @"iSize W" : wh[0],
                @"iSize H" : wh[1],
                @"bFull Screen" : L.mode.indexOfSelectedItem == 1 ? @"1" : @"0",
                @"iPresentInterval" : L.vsync.state == NSControlStateValueOn ? @"1" : @"0",
            };
            for (NSString *k in disp) {
                ini_set(L.prefs, @"Display", k, disp[k]);
                if (L.ini) ini_set(L.ini, @"Display", k, disp[k]);
            }
            ini_save(L.prefs, L.prefsPath);
            if (L.ini) ini_save(L.ini, L.iniPath);
            [d setBool:L.havok.state == NSControlStateValueOn forKey:@"FNVHavokFix"];
            [d setBool:L.gamemode.state == NSControlStateValueOn forKey:@"FNVGameMode"];
            [d setObject:@[ @"Stretch", @"Spatial", @"Temporal" ][(NSUInteger)L.upscale.indexOfSelectedItem]
                  forKey:@"FNVUpscaling"];
            [d setInteger:L.sample.selectedTag forKey:@"FNVSamplePercent"];
            if (L.hud) [d setBool:L.hud.state == NSControlStateValueOn forKey:@"FNVMetalHUD"];
            [d setObject:L.monitor.indexOfSelectedItem > 0 ? L.monitor.titleOfSelectedItem : @"" forKey:@"FNVDisplay"];
            [d setBool:L.show.state == NSControlStateValueOn forKey:@"FNVShowLauncher"];
            rt_log("[launcher] %s x %s, %s, vsync %s", wh[0].UTF8String, wh[1].UTF8String,
                   L.mode.titleOfSelectedItem.UTF8String, disp[@"iPresentInterval"].UTF8String);
        }
        if (![d boolForKey:@"FNVHavokFix"] && !getenv("FNV_FPS_FIX")) setenv("FNV_FPS_FIX", "0", 1);
        // fullscreen's monitor -> RT_DISPLAY (a variable already set wins); windowed, the window opens where the player is
        {
            Lines *p = ini_load([prefs_dir() stringByAppendingPathComponent:@"FalloutPrefs.ini"]);
            NSString *mon = [d stringForKey:@"FNVDisplay"];
            if (p && [ini_get(p, @"Display", @"bFull Screen") intValue] && mon.length && !getenv("RT_DISPLAY")) {
                setenv("RT_DISPLAY", mon.UTF8String, 1);
                rt_log("[launcher] fullscreen on %s", mon.UTF8String);
            }
        }
        // Game Mode off (the default): fullscreen is a window covering the screen, which macOS does not count as a game in
        // full screen, so Game Mode stays off and the frame rate is not held at the display's refresh rate
        if (![d boolForKey:@"FNVGameMode"] && !getenv("RT_BORDERLESS_FULLSCREEN"))
            setenv("RT_BORDERLESS_FULLSCREEN", "1", 1);
        // upscaling -> the renderer's settings (variables already set win: testing)
        if (!getenv("RT_RENDER_SCALE")) {
            NSString *up = [d stringForKey:@"FNVUpscaling"];
            int pct = sample_pct(d);
            char v[16];
            snprintf(v, sizeof v, "%.4f", pct / 100.0);
            setenv("RT_RENDER_SCALE", v, 1);
            if (![up isEqual:@"Temporal"] && !getenv("RT_TAA")) setenv("RT_TAA", "0", 1);
            if ([up isEqual:@"Stretch"]) {   // the scene and the whole frame both stretched, no MetalFX
                if (!getenv("RT_SCENE_FX")) setenv("RT_SCENE_FX", "0", 1);
                if (!getenv("RT_METALFX")) setenv("RT_METALFX", "0", 1);
            }
            rt_log("[launcher] upscaling %s, sample resolution %d%% (render scale %s)", up.UTF8String, pct, v);
        }
#if RT_METAL_HUD
        // Metal performance HUD -> RT_METAL_HUD (a variable already set wins). Metal makes the HUD only in a process
        // started with MTL_HUD_ENABLED=1, which the framework's start-up relaunch (cocoa32.m hud_env) sets everywhere
        // but macOS 27, where it relaunches only when RT_METAL_HUD was set from the start. Without it, the game starts
        // itself again here with both set and this window skipped; the settings above are already saved. The renderer
        // has not started yet (mtlr_init comes after this).
        if ([d boolForKey:@"FNVMetalHUD"] && !getenv("RT_METAL_HUD") && !getenv("RT_NO_METAL_HUD")) {
            setenv("RT_METAL_HUD", "1", 1);
            rt_log("[launcher] Metal HUD on");
            if (!getenv("MTL_HUD_ENABLED")) {
                char path[4096];
                uint32_t n = sizeof path;
                if (_NSGetExecutablePath(path, &n) == 0) {
                    [d synchronize];
                    setenv("MTL_HUD_ENABLED", "1", 1);
                    setenv("FNV_LAUNCHER", "0", 1);
                    rt_log("[launcher] starting again with MTL_HUD_ENABLED=1");
                    execv(path, *_NSGetArgv());   // returns only on failure: carry on without the HUD
                    unsetenv("MTL_HUD_ENABLED");
                    unsetenv("FNV_LAUNCHER");
                }
            }
        }
#endif
        return 1;
    }
}
