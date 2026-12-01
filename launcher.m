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
#ifdef WITH_FME
#include "fme_compat.h"
#endif

void rt_cocoa_screen_pixels(int *w, int *h);

typedef NSMutableArray<NSString *> Lines;

static NSString *prefs_dir(void) { return [NSString stringWithFormat:@"%s/My Games/FalloutNV", rt_data_dir]; }
static Lines *ini_load(NSString *path) {
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSWindowsCP1252StringEncoding error:nil];
    if (!s) return nil;
    Lines *l = [[[s stringByReplacingOccurrencesOfString:@"\r" withString:@""] componentsSeparatedByString:@"\n"] mutableCopy];
    while (l.count && l.lastObject.length == 0) [l removeLastObject];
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
    return t.length > 2 && [t hasPrefix:@"["] && [t hasSuffix:@"]"] ? [t substringWithRange:NSMakeRange(1, t.length - 2)] : nil;
}
static BOOL is_key(NSString *line, NSString *key) {
    NSRange eq = [line rangeOfString:@"="];
    if (eq.location == NSNotFound) return NO;
    NSString *k = [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return [k caseInsensitiveCompare:key] == NSOrderedSame;
}
static NSString *ini_get(Lines *l, NSString *sec, NSString *key) {
    NSString *cur = nil;
    for (NSString *line in l) {
        NSString *s = section_of(line);
        if (s) { cur = s; continue; }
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
        if (s) { if (start >= 0) break; if ([s caseInsensitiveCompare:sec] == NSOrderedSame) start = last = i; continue; }
        if (start < 0) continue;
        if (is_key(l[i], key)) { l[i] = entry; return; }
        if ([l[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) last = i;
    }
    if (start < 0) { if (l.count) [l addObject:@""]; [l addObject:[NSString stringWithFormat:@"[%@]", sec]]; [l addObject:entry]; return; }
    [l insertObject:entry atIndex:last + 1];
}
// every key of a preset file into l
static void ini_merge(Lines *l, Lines *preset) {
    NSString *cur = nil;
    for (NSString *line in preset) {
        NSString *s = section_of(line);
        if (s) { cur = s; continue; }
        NSRange eq = [line rangeOfString:@"="];
        if (!cur || eq.location == NSNotFound) continue;
        NSString *k = [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (k.length) ini_set(l, cur, k, [line substringFromIndex:eq.location + 1]);
    }
}

static NSArray<NSString *> *presets(void) { return @[@"Low", @"Medium", @"High", @"Ultra"]; }
static NSString *preset_file(NSString *p) {   // the game folder's preset ini (Ultra is VeryHigh.ini)
    NSString *name = [p isEqual:@"Ultra"] ? @"VeryHigh.ini" : [p.lowercaseString stringByAppendingString:@".ini"];
    NSString *dir = @(rt_game_dir);
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
        if ([f caseInsensitiveCompare:name] == NSOrderedSame) return [dir stringByAppendingPathComponent:f];
    return nil;
}

@interface FNVLauncher : NSObject
@property NSWindow *window;
@property NSPopUpButton *quality, *resolution, *mode, *upscale, *scale;
@property NSButton *vsync, *havok, *show;
@end
@implementation FNVLauncher
- (void)play:(id)sender { (void)sender; [NSApp stopModalWithCode:NSModalResponseOK]; }
- (void)quit:(id)sender { (void)sender; [NSApp stopModalWithCode:NSModalResponseCancel]; }
- (BOOL)windowShouldClose:(NSWindow *)w { (void)w; [NSApp stopModalWithCode:NSModalResponseCancel]; return YES; }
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

// ---- Mods: the load order. FNV loads masters (.esm) then plugins (.esp), each group by file date; plugins.txt
// (Local AppData\FalloutNV, here the app's data folder) lists the active ones. Saving writes plugins.txt and gives
// the files ascending dates in the order shown, as the Windows mod managers do.
@interface FNVMods : NSObject <NSTableViewDataSource, NSTableViewDelegate>
@property NSMutableArray<NSMutableDictionary *> *items;   // name, active, master, status, report
@property NSTableView *table;
@property NSTextView *details;
@property BOOL managerOpened;
@end
@implementation FNVMods
+ (NSString *)dataDir { return [@(rt_game_dir) stringByAppendingPathComponent:@"Data"]; }
+ (NSString *)pluginsTxt { return [NSString stringWithFormat:@"%s/FalloutNV/plugins.txt", rt_data_dir]; }
- (instancetype)init {
    if (!(self = [super init])) return nil;
    [self reload];
    // back from the mod manager: what it installed or took out shows in the list
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *n) { (void)n; if (self.managerOpened) { self.managerOpened = NO; [self reload]; [self.table reloadData]; } }];
    return self;
}
// the plugins in Data and which of them plugins.txt turns on
- (void)reload {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = FNVMods.dataDir;
    NSMutableArray *all = [NSMutableArray new];
    for (NSString *f in [fm contentsOfDirectoryAtPath:dir error:nil]) {
        NSString *ext = f.pathExtension.lowercaseString;
        if (![ext isEqual:@"esm"] && ![ext isEqual:@"esp"]) continue;
        NSDate *m = [fm attributesOfItemAtPath:[dir stringByAppendingPathComponent:f] error:nil].fileModificationDate ?: NSDate.distantPast;
        [all addObject:[@{@"name": f, @"master": @([ext isEqual:@"esm"]), @"date": m, @"active": @NO} mutableCopy]];
    }
    [all sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        if ([a[@"master"] boolValue] != [b[@"master"] boolValue]) return [a[@"master"] boolValue] ? NSOrderedAscending : NSOrderedDescending;
        BOOL af = [a[@"name"] caseInsensitiveCompare:@"FalloutNV.esm"] == NSOrderedSame, bf = [b[@"name"] caseInsensitiveCompare:@"FalloutNV.esm"] == NSOrderedSame;
        if (af != bf) return af ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"date"] compare:b[@"date"]];
    }];
    NSString *txt = [NSString stringWithContentsOfFile:FNVMods.pluginsTxt encoding:NSWindowsCP1252StringEncoding error:nil];
    NSMutableSet *on = [NSMutableSet new];
    for (NSString *l in [txt componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *t = [l stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (t.length && ![t hasPrefix:@"#"]) [on addObject:t.lowercaseString];
    }
    NSUInteger nActive = 0;
    for (NSMutableDictionary *m in all) {
        BOOL base = [m[@"name"] caseInsensitiveCompare:@"FalloutNV.esm"] == NSOrderedSame;
        m[@"active"] = @(base || (txt ? [on containsObject:[m[@"name"] lowercaseString]] : [m[@"master"] boolValue]));
        nActive += [m[@"active"] boolValue];
    }
    rt_log("[launcher] plugins.txt %s: %lu names listed, %lu of %lu files active", txt ? "read" : "not found (masters on)",
           (unsigned long)on.count, (unsigned long)nActive, (unsigned long)all.count);
    // compatibility: what each mod's scripts need from the script extenders, against what the port has (fme_compat.c)
    NSSet *official = [NSSet setWithArray:@[@"falloutnv.esm", @"deadmoney.esm", @"honesthearts.esm", @"oldworldblues.esm", @"lonesomeroad.esm",
                                            @"gunrunnersarsenal.esm", @"classicpack.esm", @"mercenarypack.esm", @"tribalpack.esm", @"caravanpack.esm"]];
    NSString *lastRun = [NSString stringWithFormat:@"%s/fme_missing.tsv", rt_data_dir];
    for (NSMutableDictionary *m in all) {
        if ([official containsObject:[m[@"name"] lowercaseString]]) { m[@"status"] = @"Official"; m[@"report"] = @"Part of the game."; continue; }
#ifdef WITH_FME
        FMECompat *c = calloc(1, sizeof *c);
        if (!fme_compat_scan([dir stringByAppendingPathComponent:m[@"name"]].fileSystemRepresentation, c)) { m[@"status"] = @"?"; m[@"report"] = @"The file could not be read."; free(c); continue; }
        m[@"status"] = @[@"Ready", @"Ready", @"Partial", @"Not yet"][(NSUInteger)c->status];
        NSMutableString *rep = [NSMutableString stringWithUTF8String:c->report];
        char last[2048]; int n = fme_compat_last_run(lastRun.fileSystemRepresentation, [m[@"name"] UTF8String], last, sizeof last);
        if (n) [rep appendFormat:@"\nLast run, its scripts called %d commands that aren't available yet:\n%s", n, last];
        m[@"report"] = rep;
        free(c);
#else
        (void)lastRun; m[@"status"] = @"-"; m[@"report"] = @"This build has no script extension, so mods that need a script extender are not checked.";
#endif
    }
    _items = all;
}
// The mod manager is its own app (github.com/bmbowdish/fnv-mac-mod-manager): looked for where FNV_MOD_MANAGER says,
// next to this app, in the Applications folders, and (a dev build) in the project folder beside this one. It is told
// where the game and the port's settings are.
- (void)openManager:(id)s {
    (void)s;
    NSString *name = @"FNV Mod Manager.app", *here = NSBundle.mainBundle.bundlePath;
    NSMutableArray<NSString *> *places = [NSMutableArray new];
    const char *e = getenv("FNV_MOD_MANAGER"); if (e && *e) [places addObject:@(e)];
    [places addObject:[here.stringByDeletingLastPathComponent stringByAppendingPathComponent:name]];
    [places addObject:[here stringByAppendingPathComponent:name]];
    [places addObject:[@"/Applications" stringByAppendingPathComponent:name]];
    [places addObject:[[NSHomeDirectory() stringByAppendingPathComponent:@"Applications"] stringByAppendingPathComponent:name]];
    [places addObject:[[here stringByAppendingPathComponent:@"../../fnv-mac-mod-manager/build"] stringByAppendingPathComponent:name].stringByStandardizingPath];
    for (NSString *p in places) {
        if (![NSFileManager.defaultManager fileExistsAtPath:p]) continue;
        NSWorkspaceOpenConfiguration *c = [NSWorkspaceOpenConfiguration configuration];
        c.arguments = @[@"--game", @(rt_game_dir), @"--data", @(rt_data_dir)];
        c.createsNewApplicationInstance = YES;   // so a manager already open for another folder doesn't swallow the arguments
        self.managerOpened = YES;
        [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:p] configuration:c completionHandler:nil];
        return;
    }
    NSAlert *a = [NSAlert new];
    a.messageText = @"FNV Mod Manager was not found";
    a.informativeText = @"It is a separate app. Get it from github.com/bmbowdish/fnv-mac-mod-manager and put it in Applications or next to this app.";
    [a runModal];
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    (void)n; NSInteger r = _table.selectedRow;
    _details.string = r >= 0 && r < (NSInteger)_items.count ? [NSString stringWithFormat:@"%@\n%@", _items[(NSUInteger)r][@"name"], _items[(NSUInteger)r][@"report"]] : @"Select a mod to see what it needs.";
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { (void)t; return (NSInteger)_items.count; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    (void)t; NSDictionary *m = _items[(NSUInteger)r];
    if ([c.identifier isEqual:@"on"]) return m[@"active"];
    if ([c.identifier isEqual:@"status"]) return m[@"status"];
    if ([c.identifier isEqual:@"idx"]) return [NSString stringWithFormat:@"%02lX", (long)r];
    return m[@"name"];
}
- (void)tableView:(NSTableView *)t setObjectValue:(id)v forTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    (void)t;
    if (![c.identifier isEqual:@"on"]) return;
    NSMutableDictionary *m = _items[(NSUInteger)r];
    if ([m[@"name"] caseInsensitiveCompare:@"FalloutNV.esm"] == NSOrderedSame) return;   // the game itself stays on
    m[@"active"] = @([v boolValue]);
}
- (void)move:(NSInteger)dir {
    NSInteger r = _table.selectedRow, to = r + dir;
    if (r < 0 || to < 0 || to >= (NSInteger)_items.count) return;
    NSMutableDictionary *a = _items[(NSUInteger)r], *b = _items[(NSUInteger)to];
    if ([a[@"master"] boolValue] != [b[@"master"] boolValue]) return;   // masters always load before plugins
    if (to == 0 || r == 0) return;                                          // FalloutNV.esm first
    [_items exchangeObjectAtIndex:(NSUInteger)r withObjectAtIndex:(NSUInteger)to];
    [_table reloadData];
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)to] byExtendingSelection:NO];
}
- (void)setAll:(BOOL)on {
    for (NSMutableDictionary *m in _items) m[@"active"] = @(on || [m[@"name"] caseInsensitiveCompare:@"FalloutNV.esm"] == NSOrderedSame);
    [_table reloadData];
}
- (void)tickAll:(id)s { (void)s; [self setAll:YES]; }
- (void)untickAll:(id)s { (void)s; [self setAll:NO]; }
- (void)up:(id)s { (void)s; [self move:-1]; }
- (void)down:(id)s { (void)s; [self move:1]; }
- (void)save {
    NSMutableArray *lines = [NSMutableArray arrayWithObject:@"# This file is used by Fallout: New Vegas to keep track of your downloaded content."];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDate *base = [NSDate dateWithTimeIntervalSince1970:1224000000];   // Oct 2008, one minute apart in load order
    NSUInteger i = 0, active = 0;
    for (NSDictionary *m in _items) {
        if ([m[@"active"] boolValue]) { [lines addObject:m[@"name"]]; active++; }
        NSString *p = [FNVMods.dataDir stringByAppendingPathComponent:m[@"name"]];
        [fm setAttributes:@{NSFileModificationDate: [base dateByAddingTimeInterval:60.0 * i++]} ofItemAtPath:p error:nil];
    }
    [fm createDirectoryAtPath:FNVMods.pluginsTxt.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *s = [[lines componentsJoinedByString:@"\r\n"] stringByAppendingString:@"\r\n"];
    NSError *e = nil;
    // the list as it was stays next to it (plugins.prev.txt) whenever the new one differs
    NSString *old = [NSString stringWithContentsOfFile:FNVMods.pluginsTxt encoding:NSWindowsCP1252StringEncoding error:nil];
    if (old && ![old isEqualToString:s])
        [old writeToFile:[FNVMods.pluginsTxt.stringByDeletingPathExtension stringByAppendingString:@".prev.txt"] atomically:YES encoding:NSWindowsCP1252StringEncoding error:nil];
    if (![s writeToFile:FNVMods.pluginsTxt atomically:YES encoding:NSWindowsCP1252StringEncoding error:&e])
        rt_log("[launcher] can't write plugins.txt: %s", e.localizedDescription.UTF8String);
    rt_log("[launcher] load order: %lu files, %lu active", (unsigned long)_items.count, (unsigned long)active);
}
@end

// ---- INI: every setting of FalloutPrefs.ini and Fallout.ini, editable (what you'd otherwise edit by hand)
@interface FNVIni : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property NSArray<NSMutableDictionary *> *all, *shown;   // file, section, key, value, edited
@property NSTableView *table;
@end
@implementation FNVIni
- (instancetype)initWithPrefs:(Lines *)prefs ini:(Lines *)ini {
    if (!(self = [super init])) return nil;
    NSMutableArray *a = [NSMutableArray new];
    NSArray *files = ini ? @[@"FalloutPrefs.ini", @"Fallout.ini"] : @[@"FalloutPrefs.ini"];
    NSArray *contents = ini ? @[prefs, ini] : @[prefs];
    for (NSUInteger f = 0; f < files.count; f++) {
        NSString *cur = nil;
        for (NSString *line in contents[f]) {
            NSString *sec = section_of(line);
            if (sec) { cur = sec; continue; }
            NSRange eq = [line rangeOfString:@"="];
            if (!cur || eq.location == NSNotFound || [line hasPrefix:@";"]) continue;
            NSString *k = [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (!k.length) continue;
            [a addObject:[@{@"file": files[f], @"section": cur, @"key": k, @"value": [line substringFromIndex:eq.location + 1], @"edited": @NO} mutableCopy]];
        }
    }
    _all = a; _shown = a;
    return self;
}
- (void)controlTextDidChange:(NSNotification *)n {
    NSString *q = [(NSSearchField *)n.object stringValue];
    _shown = q.length ? [_all filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"key CONTAINS[cd] %@ OR section CONTAINS[cd] %@", q, q]] : _all;
    [_table reloadData];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { (void)t; return (NSInteger)_shown.count; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)r { (void)t; return _shown[(NSUInteger)r][c.identifier]; }
- (void)tableView:(NSTableView *)t setObjectValue:(id)v forTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    (void)t;
    if (![c.identifier isEqual:@"value"]) return;
    NSMutableDictionary *m = _shown[(NSUInteger)r];
    if ([m[@"value"] isEqual:v]) return;
    m[@"value"] = [v description]; m[@"edited"] = @YES;
}
- (BOOL)tableView:(NSTableView *)t shouldEditTableColumn:(NSTableColumn *)c row:(NSInteger)r { (void)t; (void)r; return [c.identifier isEqual:@"value"]; }
- (NSUInteger)applyToPrefs:(Lines *)prefs ini:(Lines *)ini {
    NSUInteger n = 0;
    for (NSDictionary *m in _all) {
        if (![m[@"edited"] boolValue]) continue;
        Lines *l = [m[@"file"] isEqual:@"Fallout.ini"] ? ini : prefs;
        if (l) { ini_set(l, m[@"section"], m[@"key"], m[@"value"]); n++; }
    }
    return n;
}
@end

static NSScrollView *scrolled(NSTableView *t, CGFloat h) {
    NSScrollView *s = [NSScrollView new];
    s.documentView = t; s.hasVerticalScroller = YES; s.borderType = NSBezelBorder;
    s.translatesAutoresizingMaskIntoConstraints = NO;
    [s.heightAnchor constraintEqualToConstant:h].active = YES;
    [s.widthAnchor constraintGreaterThanOrEqualToConstant:520].active = YES;
    return s;
}
static NSTableColumn *column(NSString *ident, NSString *title, CGFloat w, BOOL editable) {
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:ident];
    c.title = title; c.width = w; c.editable = editable;
    return c;
}

// returns 0 to quit, 1 to play
// The game folder isn't known yet: the player is asked for it (game.c remembers the answer).
int fnv_ask_game_dir(char *out, size_t n) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp activateIgnoringOtherApps:YES];
        for (;;) {
            NSOpenPanel *p = [NSOpenPanel openPanel];
            p.canChooseDirectories = YES; p.canChooseFiles = NO; p.allowsMultipleSelection = NO;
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
            a.informativeText = @"Choose the folder the game is installed in: the one that holds FalloutNV.exe and the Data folder.";
            [a runModal];
        }
    }
}
int fnv_launcher(void) {
    @autoreleasepool {
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        [d registerDefaults:@{@"FNVShowLauncher": @YES, @"FNVHavokFix": @YES, @"FNVUpscaling": @"Temporal", @"FNVRenderScale": @"Quality (67%)"}];
        const char *env = getenv("FNV_LAUNCHER");
        BOOL show = env ? atoi(env) != 0
                        : [d boolForKey:@"FNVShowLauncher"] || (NSEvent.modifierFlags & NSEventModifierFlagOption);
        NSString *prefsPath = [prefs_dir() stringByAppendingPathComponent:@"FalloutPrefs.ini"];
        NSString *iniPath = [prefs_dir() stringByAppendingPathComponent:@"Fallout.ini"];
        Lines *prefs = ini_load(prefsPath) ?: [@[@"[Display]"] mutableCopy];
        Lines *ini = ini_load(iniPath);
        NSString *applied = [d stringForKey:@"FNVPreset"];

        if (show) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
            FNVLauncher *L = [FNVLauncher new];

            L.quality = [NSPopUpButton new];
            [L.quality addItemsWithTitles:presets()];
            [L.quality selectItemWithTitle:applied ?: @"High"];

            int sw = 1920, sh = 1080; rt_cocoa_screen_pixels(&sw, &sh);   // real pixels: a Retina display's full resolution
            int cw = [ini_get(prefs, @"Display", @"iSize W") intValue] ?: 1280, ch = [ini_get(prefs, @"Display", @"iSize H") intValue] ?: 720;
            static const int list[][2] = {{1280, 720}, {1280, 800}, {1366, 768}, {1440, 900}, {1600, 900}, {1680, 1050},
                                          {1920, 1080}, {1920, 1200}, {2560, 1440}, {2560, 1600}, {3840, 2160}};
            NSMutableArray<NSString *> *res = [NSMutableArray new];
            for (size_t i = 0; i < sizeof list / sizeof *list; i++)
                if (list[i][0] <= sw && list[i][1] <= sh) [res addObject:[NSString stringWithFormat:@"%d × %d", list[i][0], list[i][1]]];
            NSString *native = [NSString stringWithFormat:@"%d × %d", sw, sh], *curr = [NSString stringWithFormat:@"%d × %d", cw, ch];
            if (![res containsObject:native]) [res addObject:native];
            L.resolution = [NSPopUpButton new];
            [L.resolution addItemsWithTitles:res];
            [L.resolution selectItemWithTitle:[res containsObject:curr] ? curr : native];

            // upscaling: the 3D scene rendered at a fraction of the resolution and enlarged with MetalFX; the HUD and
            // menus stay at full resolution
            L.upscale = [NSPopUpButton new];
            [L.upscale addItemsWithTitles:@[@"Off", @"MetalFX Spatial", @"MetalFX Temporal"]];
            NSString *up = [d stringForKey:@"FNVUpscaling"];
            [L.upscale selectItemAtIndex:[up isEqual:@"Off"] ? 0 : [up isEqual:@"Spatial"] ? 1 : 2];
            L.scale = [NSPopUpButton new];
            [L.scale addItemsWithTitles:@[@"Ultra Quality (77%)", @"Quality (67%)", @"Balanced (58%)", @"Performance (50%)"]];
            [L.scale selectItemWithTitle:[d stringForKey:@"FNVRenderScale"]];
            if (!L.scale.selectedItem) [L.scale selectItemAtIndex:1];
            L.mode = [NSPopUpButton new];
            [L.mode addItemsWithTitles:@[@"Windowed", @"Fullscreen"]];
            [L.mode selectItemAtIndex:[ini_get(prefs, @"Display", @"bFull Screen") intValue] ? 1 : 0];

            NSString *pi = ini_get(prefs, @"Display", @"iPresentInterval") ?: (ini ? ini_get(ini, @"Display", @"iPresentInterval") : nil);
            L.vsync = check(@"VSync (frame rate capped at the display's refresh rate)", pi ? [pi intValue] != 0 : YES);
            L.havok = check(@"High frame rate fixes (game clock and Havok physics above 60 fps)", [d boolForKey:@"FNVHavokFix"]);
            L.show = check(@"Show this window at startup (otherwise hold Option while launching)", [d boolForKey:@"FNVShowLauncher"]);

            NSGridView *grid = [NSGridView gridViewWithViews:@[
                @[label(@"Quality:"), L.quality],
                @[label(@"Resolution:"), L.resolution],
                @[label(@"Display:"), L.mode],
                @[label(@"Upscaling:"), L.upscale],
                @[label(@"Render scale:"), L.scale],
                @[NSGridCell.emptyContentView, L.vsync],
                @[NSGridCell.emptyContentView, L.havok],
                @[NSGridCell.emptyContentView, L.show],
            ]];
            grid.rowSpacing = 10; grid.columnSpacing = 8;
            [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
            [grid rowAtIndex:5].topPadding = 6;

            NSButton *quit = [NSButton buttonWithTitle:@"Quit" target:L action:@selector(quit:)];
            quit.keyEquivalent = @"\033";
            NSButton *play = [NSButton buttonWithTitle:@"Play" target:L action:@selector(play:)];
            play.keyEquivalent = @"\r";
            NSStackView *buttons = [NSStackView stackViewWithViews:@[quit, play]];
            NSTextField *title = [NSTextField labelWithString:@"Fallout: New Vegas"];
            title.font = [NSFont boldSystemFontOfSize:18];
            NSTextField *note = [NSTextField labelWithString:@"Quality presets replace your graphics settings with the game's own Low to Ultra (VeryHigh.ini) values."];
            note.font = [NSFont systemFontOfSize:11]; note.textColor = NSColor.secondaryLabelColor;
            NSStackView *settings = [NSStackView stackViewWithViews:@[grid, note]];
            settings.orientation = NSUserInterfaceLayoutOrientationVertical;
            settings.alignment = NSLayoutAttributeLeading; settings.spacing = 14;
            settings.edgeInsets = NSEdgeInsetsMake(14, 12, 12, 12);

            // Mods
            FNVMods *mods = [FNVMods new];
            NSTableView *mt = [NSTableView new];
            NSTableColumn *on = column(@"on", @"", 24, YES);
            NSButtonCell *cb = [NSButtonCell new]; cb.buttonType = NSButtonTypeSwitch; cb.title = @""; on.dataCell = cb;
            [mt addTableColumn:on];
            [mt addTableColumn:column(@"idx", @"Index", 44, NO)];
            [mt addTableColumn:column(@"name", @"Plugin", 330, NO)];
            [mt addTableColumn:column(@"status", @"Works here", 80, NO)];
            mt.dataSource = mods; mt.delegate = mods; mt.usesAlternatingRowBackgroundColors = YES; mods.table = mt;
            NSTextView *det = [NSTextView new];
            det.editable = NO; det.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
            det.string = @"Select a mod to see what it needs.";
            det.minSize = NSMakeSize(0, 0); det.maxSize = NSMakeSize(1e7, 1e7); det.verticallyResizable = YES;
            det.autoresizingMask = NSViewWidthSizable; det.textContainer.widthTracksTextView = YES;
            NSScrollView *detScroll = [NSScrollView new];
            detScroll.documentView = det; detScroll.hasVerticalScroller = YES; detScroll.borderType = NSBezelBorder;
            detScroll.translatesAutoresizingMaskIntoConstraints = NO;
            [detScroll.heightAnchor constraintEqualToConstant:130].active = YES;
            [detScroll.widthAnchor constraintGreaterThanOrEqualToConstant:520].active = YES;
            det.frame = NSMakeRect(0, 0, 520, 130);
            mods.details = det;
            NSButton *upb = [NSButton buttonWithTitle:@"Move Up" target:mods action:@selector(up:)];
            NSButton *dnb = [NSButton buttonWithTitle:@"Move Down" target:mods action:@selector(down:)];
            NSButton *allb = [NSButton buttonWithTitle:@"Tick All" target:mods action:@selector(tickAll:)];
            NSButton *noneb = [NSButton buttonWithTitle:@"Untick All" target:mods action:@selector(untickAll:)];
            NSButton *mgrb = [NSButton buttonWithTitle:@"Mod Manager…" target:mods action:@selector(openManager:)];
            NSTextField *mnote = [NSTextField labelWithString:@"Masters (.esm) load first, then plugins (.esp), in the order shown. Saved when you press Play. \"Works here\": Ready, Partial or Not yet, from the script-extender commands the mod calls."];
            mnote.font = [NSFont systemFontOfSize:11]; mnote.textColor = NSColor.secondaryLabelColor;
            NSStackView *modsView = [NSStackView stackViewWithViews:@[scrolled(mt, 190), [NSStackView stackViewWithViews:@[upb, dnb, allb, noneb, mgrb]], detScroll, mnote]];
            modsView.orientation = NSUserInterfaceLayoutOrientationVertical; modsView.alignment = NSLayoutAttributeLeading;
            modsView.edgeInsets = NSEdgeInsetsMake(12, 12, 12, 12);

            // INI
            FNVIni *inis = [[FNVIni alloc] initWithPrefs:prefs ini:ini];
            NSTableView *it = [NSTableView new];
            [it addTableColumn:column(@"file", @"File", 110, NO)];
            [it addTableColumn:column(@"section", @"Section", 100, NO)];
            [it addTableColumn:column(@"key", @"Setting", 190, NO)];
            [it addTableColumn:column(@"value", @"Value", 120, YES)];
            it.dataSource = inis; it.delegate = inis; it.usesAlternatingRowBackgroundColors = YES; inis.table = it;
            NSSearchField *search = [NSSearchField new]; search.placeholderString = @"Filter settings"; search.delegate = inis;
            NSTextField *inote = [NSTextField labelWithString:@"Double-click a value to change it. Saved to My Games/FalloutNV when you press Play."];
            inote.font = [NSFont systemFontOfSize:11]; inote.textColor = NSColor.secondaryLabelColor;
            NSStackView *iniView = [NSStackView stackViewWithViews:@[search, scrolled(it, 260), inote]];
            iniView.orientation = NSUserInterfaceLayoutOrientationVertical; iniView.alignment = NSLayoutAttributeLeading;
            iniView.edgeInsets = NSEdgeInsetsMake(12, 12, 12, 12);

            NSTabView *tabs = [NSTabView new];
            NSArray *tabViews = @[settings, modsView, iniView], *tabNames = @[@"Settings", @"Mods", @"INI"];
            for (NSUInteger i = 0; i < 3; i++) {
                NSTabViewItem *ti = [NSTabViewItem tabViewItemWithViewController:[NSViewController new]];
                ti.viewController.view = tabViews[i]; ti.label = tabNames[i];
                [tabs addTabViewItem:ti];
            }
            tabs.translatesAutoresizingMaskIntoConstraints = NO;
            [tabs.widthAnchor constraintGreaterThanOrEqualToConstant:580].active = YES;

            NSStackView *stack = [NSStackView stackViewWithViews:@[title, tabs, buttons]];
            stack.orientation = NSUserInterfaceLayoutOrientationVertical;
            stack.alignment = NSLayoutAttributeLeading;
            stack.spacing = 14;
            stack.edgeInsets = NSEdgeInsetsMake(20, 24, 20, 24);
            buttons.translatesAutoresizingMaskIntoConstraints = NO;
            [buttons.trailingAnchor constraintEqualToAnchor:stack.trailingAnchor constant:-24].active = YES;

            L.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 480)
                                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                     backing:NSBackingStoreBuffered defer:NO];
            L.window.title = @"Fallout: New Vegas";
            L.window.contentView = stack;
            L.window.delegate = (id<NSWindowDelegate>)L;
            [L.window center];
            [L.window makeKeyAndOrderFront:nil];
            [NSApp activateIgnoringOtherApps:YES];
            NSModalResponse r = [NSApp runModalForWindow:L.window];
            [L.window orderOut:nil];
            if (r != NSModalResponseOK) return 0;

            NSString *preset = L.quality.titleOfSelectedItem;
            if (![preset isEqual:applied]) {
                NSString *pf = preset_file(preset);
                Lines *pl = pf ? ini_load(pf) : nil;
                if (pl) { ini_merge(prefs, pl); [d setObject:preset forKey:@"FNVPreset"]; rt_log("[launcher] quality %s (%s)", preset.UTF8String, pf.lastPathComponent.UTF8String); }
                else rt_log("[launcher] no preset file for %s in the game folder", preset.UTF8String);
            }
            NSUInteger edits = [inis applyToPrefs:prefs ini:ini];
            if (edits) rt_log("[launcher] %lu INI settings changed", (unsigned long)edits);
            [mods save];
            NSArray<NSString *> *wh = [L.resolution.titleOfSelectedItem componentsSeparatedByString:@" × "];
            NSDictionary<NSString *, NSString *> *disp = @{
                @"iSize W": wh[0], @"iSize H": wh[1],
                @"bFull Screen": L.mode.indexOfSelectedItem == 1 ? @"1" : @"0",
                @"iPresentInterval": L.vsync.state == NSControlStateValueOn ? @"1" : @"0",
            };
            for (NSString *k in disp) { ini_set(prefs, @"Display", k, disp[k]); if (ini) ini_set(ini, @"Display", k, disp[k]); }
            ini_save(prefs, prefsPath);
            if (ini) ini_save(ini, iniPath);
            [d setBool:L.havok.state == NSControlStateValueOn forKey:@"FNVHavokFix"];
            [d setObject:@[@"Off", @"Spatial", @"Temporal"][(NSUInteger)L.upscale.indexOfSelectedItem] forKey:@"FNVUpscaling"];
            [d setObject:L.scale.titleOfSelectedItem forKey:@"FNVRenderScale"];
            [d setBool:L.show.state == NSControlStateValueOn forKey:@"FNVShowLauncher"];
            rt_log("[launcher] %s x %s, %s, vsync %s", wh[0].UTF8String, wh[1].UTF8String, L.mode.titleOfSelectedItem.UTF8String, disp[@"iPresentInterval"].UTF8String);
        }
        if (![d boolForKey:@"FNVHavokFix"] && !getenv("FNV_FPS_FIX")) setenv("FNV_FPS_FIX", "0", 1);
        // upscaling -> the renderer's settings (variables already set win: testing)
        if (!getenv("RT_RENDER_SCALE")) {
            NSString *up = [d stringForKey:@"FNVUpscaling"], *sc = [d stringForKey:@"FNVRenderScale"];
            float k = [sc hasPrefix:@"Ultra"] ? 0.77f : [sc hasPrefix:@"Balanced"] ? 0.58f : [sc hasPrefix:@"Performance"] ? 0.5f : 0.67f;
            char v[16]; snprintf(v, sizeof v, "%.2f", [up isEqual:@"Off"] ? 1.0f : k);
            setenv("RT_RENDER_SCALE", v, 1);
            if ([up isEqual:@"Spatial"] && !getenv("RT_TAA")) setenv("RT_TAA", "0", 1);
            rt_log("[launcher] upscaling %s, render scale %s", up.UTF8String, v);
        }
        return 1;
    }
}
