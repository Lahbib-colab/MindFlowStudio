#import "AppDelegate.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>

#define CMD NSEventModifierFlagCommand
#define SHF NSEventModifierFlagShift
#define OPT NSEventModifierFlagOption
#define CTL NSEventModifierFlagControl

// Encode une NSString en littéral JavaScript (guillemets et échappements inclus).
static NSString *JSLit(NSString *s) {
    if (![s isKindOfClass:[NSString class]]) return @"null";
    NSData *d = [NSJSONSerialization dataWithJSONObject:@[s] options:0 error:nil];
    NSString *arr = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
    if (arr.length < 2) return @"null";
    return [arr substringWithRange:NSMakeRange(1, arr.length - 2)];
}

static NSString *StrOrNil(id v) { return [v isKindOfClass:[NSString class]] ? v : nil; }

@interface AppDelegate ()
@property (strong) NSWindow *window;
@property (strong) NSMenu *menuBar;
@property (strong) WKWebView *webView;
@property (assign) BOOL pageReady;
@property (assign) BOOL backedUp;
@property (assign) BOOL replied;
@property (strong) NSMutableArray<NSDictionary *> *pendingImports;
@property (nonatomic, copy) NSString *syncDir;
@property (strong) NSDate *lastRemoteMTime;
@property (strong) NSTimer *syncTimer;
@end

@implementation AppDelegate

#pragma mark - Stockage

- (NSURL *)storageDir {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [[NSURL fileURLWithPath:base] URLByAppendingPathComponent:@"MindFlow Studio" isDirectory:YES];
}

- (NSURL *)libraryURL { return [[self storageDir] URLByAppendingPathComponent:@"library.json"]; }

- (NSString *)readLibrary {
    return [NSString stringWithContentsOfURL:[self libraryURL] encoding:NSUTF8StringEncoding error:nil];
}

- (void)writeLibrary:(NSString *)json {
    if (![json isKindOfClass:[NSString class]] || json.length == 0) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtURL:[self storageDir] withIntermediateDirectories:YES attributes:nil error:nil];
    if (!self.backedUp) {
        self.backedUp = YES;
        NSURL *bak = [[self storageDir] URLByAppendingPathComponent:@"library.bak.json"];
        if ([fm fileExistsAtPath:[self libraryURL].path]) {
            [fm removeItemAtURL:bak error:nil];
            [fm copyItemAtURL:[self libraryURL] toURL:bak error:nil];
        }
    }
    [json writeToURL:[self libraryURL] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    if (self.syncDir.length && ![self writeRemote:json]) { /* dossier momentanément inaccessible : la copie locale reste la référence */ }
}

#pragma mark - Synchronisation (dossier iCloud Drive ou autre)

- (NSURL *)remoteURL {
    if (self.syncDir.length == 0) return nil;
    return [[NSURL fileURLWithPath:self.syncDir isDirectory:YES] URLByAppendingPathComponent:@"library.json"];
}

- (NSDate *)remoteMTime {
    NSURL *u = [self remoteURL]; if (!u) return nil;
    NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath:u.path error:nil];
    return a[NSFileModificationDate];
}

- (NSString *)readRemote {
    NSURL *u = [self remoteURL]; if (!u) return nil;
    return [NSString stringWithContentsOfURL:u encoding:NSUTF8StringEncoding error:nil];
}

- (BOOL)writeRemote:(NSString *)json {
    NSURL *u = [self remoteURL]; if (!u || json.length == 0) return YES;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtURL:[u URLByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
    BOOL ok = [json writeToURL:u atomically:YES encoding:NSUTF8StringEncoding error:nil];
    if (ok) self.lastRemoteMTime = [self remoteMTime];
    return ok;
}

- (void)pushSyncStatusMsg:(NSString *)msg error:(NSString *)err {
    NSMutableString *js = [NSMutableString stringWithFormat:@"MF.syncStatus({dir:%@", self.syncDir.length ? JSLit(self.syncDir) : @"null"];
    if (msg) [js appendFormat:@",msg:%@", JSLit(msg)];
    if (err) [js appendFormat:@",error:%@", JSLit(err)];
    [js appendString:@"})"];
    [self runJS:js];
}

// Lit le dossier distant et fusionne dans l'app (les cartes les plus récentes gagnent, côté JavaScript).
- (void)pullRemoteForce:(BOOL)force {
    if (!self.syncDir.length || !self.pageReady) return;
    NSDate *mt = [self remoteMTime]; if (!mt) return;
    if (!force && self.lastRemoteMTime && [mt timeIntervalSinceDate:self.lastRemoteMTime] < 0.5) return;
    NSString *text = [self readRemote]; if (text.length == 0) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *pre = [[self storageDir] URLByAppendingPathComponent:@"library.pre-sync.json"];
    if ([fm fileExistsAtPath:[self libraryURL].path]) { [fm removeItemAtURL:pre error:nil]; [fm copyItemAtURL:[self libraryURL] toURL:pre error:nil]; }
    self.lastRemoteMTime = mt;
    [self runJS:[NSString stringWithFormat:@"MF.syncIn(%@)", JSLit(text)]];
}

- (void)setSyncDir:(NSString *)dir {
    _syncDir = [dir copy];
    if (dir.length) [[NSUserDefaults standardUserDefaults] setObject:dir forKey:@"mfSyncDir"];
    else [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"mfSyncDir"];
    self.lastRemoteMTime = nil;
}

- (void)handleSync:(NSString *)action {
    if ([action isEqualToString:@"off"]) {
        self.syncDir = nil; [self pushSyncStatusMsg:@"Synchronisation désactivée" error:nil];
    } else if ([action isEqualToString:@"now"]) {
        [self pullRemoteForce:YES];
        [self runJS:@"MF.flush()"];
        [self pushSyncStatusMsg:@"Synchronisation effectuée" error:nil];
    } else if ([action isEqualToString:@"icloud"]) {
        NSString *cloud = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Mobile Documents/com~apple~CloudDocs"];
        BOOL isDir = NO;
        if (![[NSFileManager defaultManager] fileExistsAtPath:cloud isDirectory:&isDir] || !isDir) {
            [self pushSyncStatusMsg:nil error:@"iCloud Drive n’est pas activé sur ce Mac. Choisissez un autre dossier."]; return;
        }
        [self activateSyncDir:[cloud stringByAppendingPathComponent:@"MindFlow Studio"]];
    } else if ([action isEqualToString:@"choose"]) {
        NSOpenPanel *p = [NSOpenPanel openPanel];
        p.canChooseFiles = NO; p.canChooseDirectories = YES; p.canCreateDirectories = YES; p.allowsMultipleSelection = NO;
        p.message = @"Choisissez le dossier de synchronisation (par exemple dans iCloud Drive).";
        [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
            if (r == NSModalResponseOK && p.URL) [self activateSyncDir:[p.URL.path stringByAppendingPathComponent:@"MindFlow Studio"]];
        }];
    }
}

- (void)activateSyncDir:(NSString *)dir {
    NSError *err = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&err]) {
        [self pushSyncStatusMsg:nil error:@"Impossible d’utiliser ce dossier."]; return;
    }
    self.syncDir = dir;
    [self pullRemoteForce:YES];           // récupère d'abord ce qui existe déjà
    [self runJS:@"MF.flush()"];           // puis publie l'état fusionné
    [self pushSyncStatusMsg:@"Synchronisation activée" error:nil];
}

- (void)applicationDidBecomeActive:(NSNotification *)note { [self pullRemoteForce:NO]; }

#pragma mark - Cycle de vie

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.pendingImports = [NSMutableArray array];
    _syncDir = [[NSUserDefaults standardUserDefaults] stringForKey:@"mfSyncDir"];
    self.syncTimer = [NSTimer scheduledTimerWithTimeInterval:15 repeats:YES block:^(NSTimer *t) { [self pullRemoteForce:NO]; }];
    NSWindow.allowsAutomaticWindowTabbing = NO;
    NSSetUncaughtExceptionHandler(&MFCrashLog);
    [NSTimer scheduledTimerWithTimeInterval:45 repeats:YES block:^(NSTimer *t) { // sauvegarde de sécurité
        if (!self.webView || !self.pageReady) return;
        [self.webView evaluateJavaScript:@"MF.snapshot()" completionHandler:^(id r, NSError *err) { if ([r isKindOfClass:[NSString class]]) [self writeLibrary:r]; }];
    }];
    [self buildMenu];
    [self buildWindow];
    [NSApp activateIgnoringOtherApps:YES];
}

// La fermeture de la fenêtre ne quitte plus l'app (évite les arrêts intempestifs) ; un clic sur le Dock la rouvre.
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return NO; }

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)flag {
    if (!self.window.isVisible) [self.window makeKeyAndOrderFront:nil];
    if (self.window.isMiniaturized) [self.window deminiaturize:nil];
    return YES;
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    [self runJS:@"try{MF.flush()}catch(e){}"]; // sauvegarde avant de masquer la fenêtre
    return YES;
}

static void MFCrashLog(NSException *e) {
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"MindFlow Studio"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *line = [NSString stringWithFormat:@"%@ %@ — %@\n%@\n\n", [NSDate date], e.name, e.reason, [e.callStackSymbols componentsJoinedByString:@"\n"]];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:[dir stringByAppendingPathComponent:@"crash.log"]];
    if (!fh) { [line writeToFile:[dir stringByAppendingPathComponent:@"crash.log"] atomically:YES encoding:NSUTF8StringEncoding error:nil]; return; }
    [fh seekToEndOfFile]; [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; [fh closeFile];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (!self.webView || !self.pageReady) return NSTerminateNow;
    __weak AppDelegate *weakSelf = self;
    void (^reply)(void) = ^{
        AppDelegate *s = weakSelf;
        if (!s || s.replied) return;
        s.replied = YES;
        [NSApp replyToApplicationShouldTerminate:YES];
    };
    [self.webView evaluateJavaScript:@"MF.snapshot()" completionHandler:^(id result, NSError *err) {
        if ([result isKindOfClass:[NSString class]]) [weakSelf writeLibrary:result];
        reply();
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), reply);
    return NSTerminateLater;
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { return YES; }

- (BOOL)application:(NSApplication *)sender openFile:(NSString *)filename {
    NSString *text = [NSString stringWithContentsOfFile:filename encoding:NSUTF8StringEncoding error:nil];
    if (!text) return NO;
    [self deliverImport:text name:filename.lastPathComponent];
    return YES;
}

#pragma mark - Fenêtre et WebView

- (NSColor *)colorFromHex:(NSString *)hex {
    if (![hex isKindOfClass:[NSString class]] || hex.length != 7 || [hex characterAtIndex:0] != '#') return nil;
    unsigned v = (unsigned)strtoul([[hex substringFromIndex:1] UTF8String], NULL, 16);
    return [NSColor colorWithSRGBRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
}

- (void)showAbout:(id)sender {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *v = info[@"CFBundleShortVersionString"] ?: @"";
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init]; ps.alignment = NSTextAlignmentCenter;
    NSDictionary *a1 = @{NSFontAttributeName: [NSFont boldSystemFontOfSize:12], NSParagraphStyleAttributeName: ps, NSForegroundColorAttributeName: NSColor.labelColor};
    NSDictionary *a2 = @{NSFontAttributeName: [NSFont systemFontOfSize:10], NSParagraphStyleAttributeName: ps, NSForegroundColorAttributeName: NSColor.secondaryLabelColor};
    NSMutableAttributedString *cr = [[NSMutableAttributedString alloc] initWithString:@"Développé par Lahbib.AI\n" attributes:a1];
    [cr appendAttributedString:[[NSAttributedString alloc] initWithString:@"Icônes : Material Design Icons (Pictogrammers, Apache-2.0)" attributes:a2]];
    [NSApp orderFrontStandardAboutPanelWithOptions:@{@"Credits": cr, @"ApplicationVersion": v, @"Version": info[@"CFBundleVersion"] ?: @"", @"Copyright": @"© 2026 Lahbib.AI"}];
}

- (void)buildWindow {
    NSRect frame = NSMakeRect(0, 0, 1280, 820);
    NSScreen *scr = NSScreen.mainScreen;
    if (scr && (scr.visibleFrame.size.width < 1300 || scr.visibleFrame.size.height < 840)) frame = NSInsetRect(scr.visibleFrame, 24, 24);
    NSWindowStyleMask mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    self.window = [[NSWindow alloc] initWithContentRect:frame styleMask:mask backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"MindFlow Studio";
    self.window.minSize = NSMakeSize(880, 560);
    self.window.titlebarAppearsTransparent = YES;
    self.window.releasedWhenClosed = NO;
    self.window.delegate = self;
    NSString *savedBg = [[NSUserDefaults standardUserDefaults] stringForKey:@"mfBg"];
    self.window.backgroundColor = [self colorFromHex:savedBg] ?: [self colorFromHex:@"#f5f5f7"];
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    if (![ud objectForKey:@"mfSplash"] || [ud boolForKey:@"mfSplash"]) self.window.backgroundColor = [self colorFromHex:@"#04090f"];
    [self.window center];
    [self.window setFrameAutosaveName:@"MindFlowMainWindow"];

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    [cfg.userContentController addScriptMessageHandler:self name:@"mf"];
    cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    NSString *lib = [self readLibrary];
    NSString *remote = self.syncDir.length ? [self readRemote] : nil;
    self.lastRemoteMTime = [self remoteMTime];
    NSString *boot = [NSString stringWithFormat:@"window.__MF_BOOT__ = %@; window.__MF_REMOTE__ = %@; window.__MF_SYNC__ = %@;",
                      lib.length ? JSLit(lib) : @"null", remote.length ? JSLit(remote) : @"null", self.syncDir.length ? JSLit(self.syncDir) : @"null"];
    WKUserScript *us = [[WKUserScript alloc] initWithSource:boot injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES];
    [cfg.userContentController addUserScript:us];

    self.webView = [[WKWebView alloc] initWithFrame:((NSView *)self.window.contentView).bounds configuration:cfg];
    self.webView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.webView.navigationDelegate = self;
    self.webView.UIDelegate = self;
    self.webView.alphaValue = 0;
    [self.window.contentView addSubview:self.webView];

    NSURL *index = [[NSBundle mainBundle] URLForResource:@"index" withExtension:@"html" subdirectory:@"web"];
    if (index) {
        [self.webView loadFileURL:index allowingReadAccessToURL:[index URLByDeletingLastPathComponent]];
    } else {
        NSAlert *a = [[NSAlert alloc] init];
        a.messageText = @"Ressources introuvables";
        a.informativeText = @"Le fichier web/index.html est absent de l’application. Réinstallez MindFlow Studio.";
        [a runModal];
    }
    [self.window makeKeyAndOrderFront:nil];
}

- (void)applyWindowBg:(NSString *)bg dark:(BOOL)dark automatic:(BOOL)automatic {
    NSColor *c = [self colorFromHex:bg];
    if (c) {
        self.window.backgroundColor = c;
        [[NSUserDefaults standardUserDefaults] setObject:bg forKey:@"mfBg"];
    }
    if (automatic) self.window.appearance = nil;
    else self.window.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
}

- (void)webView:(WKWebView *)wv didFinishNavigation:(WKNavigation *)nav {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.15;
        wv.animator.alphaValue = 1;
    } completionHandler:nil];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)wv {
    self.pageReady = NO;
    [wv reload];
}

- (void)webView:(WKWebView *)wv decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))handler {
    NSURL *url = action.request.URL;
    if ([url.scheme isEqualToString:@"file"] || [url.scheme isEqualToString:@"about"]) { handler(WKNavigationActionPolicyAllow); return; }
    if ([url.scheme isEqualToString:@"http"] || [url.scheme isEqualToString:@"https"]) [[NSWorkspace sharedWorkspace] openURL:url];
    handler(WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)wv runOpenPanelWithParameters:(WKOpenPanelParameters *)params initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray<NSURL *> *))done {
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.allowsMultipleSelection = params.allowsMultipleSelection;
    p.canChooseDirectories = NO;
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) { done(r == NSModalResponseOK ? p.URLs : nil); }];
}

- (void)webView:(WKWebView *)wv runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))done {
    NSAlert *a = [[NSAlert alloc] init]; a.messageText = message; [a runModal]; done();
}

- (void)webView:(WKWebView *)wv runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))done {
    NSAlert *a = [[NSAlert alloc] init]; a.messageText = message;
    [a addButtonWithTitle:@"OK"]; [a addButtonWithTitle:@"Annuler"];
    done([a runModal] == NSAlertFirstButtonReturn);
}

#pragma mark - Pont JavaScript → natif

- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)msg {
    if (![msg.body isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *b = msg.body;
    NSString *type = StrOrNil(b[@"type"]);
    if ([type isEqualToString:@"save"]) {
        [self writeLibrary:StrOrNil(b[@"json"])];
    } else if ([type isEqualToString:@"window"]) {
        NSString *title = StrOrNil(b[@"title"]);
        if (title.length) self.window.title = title;
        if (StrOrNil(b[@"bg"])) [self applyWindowBg:b[@"bg"] dark:[b[@"dark"] boolValue] automatic:[b[@"auto"] boolValue]];
    } else if ([type isEqualToString:@"exportFile"]) {
        [self exportFile:b];
    } else if ([type isEqualToString:@"sync"]) {
        [self handleSync:StrOrNil(b[@"action"])];
    } else if ([type isEqualToString:@"splash"]) {
        [[NSUserDefaults standardUserDefaults] setBool:[b[@"on"] boolValue] forKey:@"mfSplash"];
    } else if ([type isEqualToString:@"openURL"]) {
        NSURL *u = [NSURL URLWithString:StrOrNil(b[@"url"]) ?: @""];
        if (u && ([u.scheme isEqualToString:@"https"] || [u.scheme isEqualToString:@"http"])) [[NSWorkspace sharedWorkspace] openURL:u];
    } else if ([type isEqualToString:@"download"]) {
        [self handleDownload:b];
    } else if ([type isEqualToString:@"update"]) {
        [self handleUpdate:b];
    } else if ([type isEqualToString:@"keychain"]) {
        [self handleKeychain:b];
    } else if ([type isEqualToString:@"closeWindow"]) {
        [self.window performClose:nil];
    } else if ([type isEqualToString:@"openFile"]) {
        [self openDocument:nil];
    } else if ([type isEqualToString:@"ready"]) {
        self.pageReady = YES;
        NSArray *items = [self.pendingImports copy];
        [self.pendingImports removeAllObjects];
        for (NSDictionary *d in items) [self deliverImport:d[@"text"] name:d[@"name"]];
    }
}

/* Trousseau macOS : jeton GitHub (jamais écrit dans library.json) */
static NSString *const kKCService = @"Lahbib.AI.MindFlowStudio.github";
- (NSDictionary *)kcQuery:(NSString *)account {
    return @{ (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService: kKCService, (__bridge id)kSecAttrAccount: account };
}
- (void)handleKeychain:(NSDictionary *)b {
    NSString *op = StrOrNil(b[@"op"]), *acct = StrOrNil(b[@"account"]) ?: @"token", *cbid = StrOrNil(b[@"id"]);
    NSDictionary *q = [self kcQuery:acct];
    if ([op isEqualToString:@"set"]) {
        NSString *v = StrOrNil(b[@"value"]); SecItemDelete((__bridge CFDictionaryRef)q);
        if (v.length) {
            NSMutableDictionary *a = [q mutableCopy]; a[(__bridge id)kSecValueData] = [v dataUsingEncoding:NSUTF8StringEncoding];
            SecItemAdd((__bridge CFDictionaryRef)a, NULL);
        }
    } else if ([op isEqualToString:@"del"]) {
        SecItemDelete((__bridge CFDictionaryRef)q);
    } else if ([op isEqualToString:@"get"] && cbid.length) {
        NSMutableDictionary *a = [q mutableCopy]; a[(__bridge id)kSecReturnData] = @YES; a[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
        CFTypeRef res = NULL; NSString *val = @"";
        if (SecItemCopyMatching((__bridge CFDictionaryRef)a, &res) == errSecSuccess && res) {
            NSString *t = [[NSString alloc] initWithData:(__bridge_transfer NSData *)res encoding:NSUTF8StringEncoding]; if (t) val = t;
        }
        NSData *j = [NSJSONSerialization dataWithJSONObject:@[cbid, val] options:0 error:nil];
        NSString *arr = j ? [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding] : @"[]";
        [self runJS:[NSString stringWithFormat:@"MF.kcReply.apply(null,%@)", arr]];
    }
}

- (void)runJS:(NSString *)js {
    if (self.pageReady) [self.webView evaluateJavaScript:js completionHandler:nil];
}

- (void)deliverImport:(NSString *)text name:(NSString *)name {
    if (!self.pageReady) { [self.pendingImports addObject:@{@"text": text ?: @"", @"name": name ?: @""}]; return; }
    [self runJS:[NSString stringWithFormat:@"MF.importText(%@, %@)", JSLit(text), JSLit(name)]];
}

- (void)exportFile:(NSDictionary *)b {
    NSString *name = StrOrNil(b[@"name"]) ?: @"carte-mentale";
    NSString *kind = StrOrNil(b[@"kind"]) ?: @"mindflow";
    NSString *ext = [kind isEqualToString:@"png"] ? @"png" : [kind isEqualToString:@"md"] ? @"md" : [kind isEqualToString:@"pdf"] ? @"pdf" : [kind isEqualToString:@"pptx"] ? @"pptx" : @"mindflow";
    NSData *data = nil;
    if (StrOrNil(b[@"base64"])) data = [[NSData alloc] initWithBase64EncodedString:b[@"base64"] options:0];
    else if (StrOrNil(b[@"text"])) data = [b[@"text"] dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return;
    NSSavePanel *p = [NSSavePanel savePanel];
    p.nameFieldStringValue = name;
    p.allowedFileTypes = @[ext];
    p.canCreateDirectories = YES;
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK || !p.URL) return;
        NSError *err = nil;
        if (![data writeToURL:p.URL options:NSDataWritingAtomic error:&err]) {
            NSAlert *a = [NSAlert alertWithError:err]; [a beginSheetModalForWindow:self.window completionHandler:nil];
        }
    }];
}

- (void)openDocument:(id)sender {
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.allowedFileTypes = @[@"mindflow", @"json"];
    p.allowsMultipleSelection = NO;
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK || !p.URL) return;
        NSString *text = [NSString stringWithContentsOfURL:p.URL encoding:NSUTF8StringEncoding error:nil];
        if (text) [self deliverImport:text name:p.URL.lastPathComponent];
    }];
}

#pragma mark - Mise à jour automatique (GitHub Releases → DMG → remplacement → redémarrage)

static NSURLSession *sUpSession; static NSURLSessionDownloadTask *sUpTask; static NSDictionary *sUpAsset; static BOOL sUpBusy, sUpApplyAfter, sUpApplied; static int sUpLastPct = -1; static NSString *sStage, *sScript, *sWork, *sTarget; static BOOL sFallback;

static NSInteger VerCmp(NSString *a, NSString *b) {
    NSArray *(^parts)(NSString *) = ^NSArray *(NSString *v) {
        NSMutableArray *o = [NSMutableArray array];
        for (NSString *p in [[v stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"vV "]] componentsSeparatedByString:@"."]) [o addObject:@([p integerValue])];
        return o;
    };
    NSArray *x = parts(a), *y = parts(b);
    for (NSUInteger i = 0; i < MAX(x.count, y.count); i++) {
        NSInteger u = i < x.count ? [x[i] integerValue] : 0, w = i < y.count ? [y[i] integerValue] : 0;
        if (u != w) return u < w ? -1 : 1;
    }
    return 0;
}

static NSString *RunTool(NSString *path, NSArray *args, int *status) {
    NSTask *t = [[NSTask alloc] init]; t.launchPath = path; t.arguments = args;
    NSPipe *pipe = [NSPipe pipe]; t.standardOutput = pipe; t.standardError = pipe;
    @try { [t launch]; } @catch (NSException *e) { if (status) *status = -1; return @""; }
    NSData *d = [[pipe fileHandleForReading] readDataToEndOfFile]; [t waitUntilExit];
    if (status) *status = t.terminationStatus;
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
}

- (NSString *)keychainToken {
    NSMutableDictionary *a = [[self kcQuery:@"token"] mutableCopy]; a[(__bridge id)kSecReturnData] = @YES; a[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef res = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)a, &res) == errSecSuccess && res) return [[NSString alloc] initWithData:(__bridge_transfer NSData *)res encoding:NSUTF8StringEncoding];
    return nil;
}

- (NSMutableURLRequest *)upRequest:(NSString *)url accept:(NSString *)accept {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    [r setValue:accept forHTTPHeaderField:@"Accept"]; [r setValue:@"2022-11-28" forHTTPHeaderField:@"X-GitHub-Api-Version"]; [r setValue:@"MindFlowStudio" forHTTPHeaderField:@"User-Agent"];
    NSString *tk = [self keychainToken]; if (tk.length) [r setValue:[@"Bearer " stringByAppendingString:tk] forHTTPHeaderField:@"Authorization"];
    return r;
}

- (void)upSend:(NSString *)fn payload:(NSDictionary *)d {
    NSData *j = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    NSString *s = j ? [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding] : @"{}";
    dispatch_async(dispatch_get_main_queue(), ^{ [self runJS:[NSString stringWithFormat:@"MF.%@(%@)", fn, s]]; });
}
- (void)upProgress:(NSString *)stage pct:(double)pct msg:(NSString *)msg { [self upSend:@"upProg" payload:@{ @"stage": stage, @"pct": @(pct), @"msg": msg ?: @"" }]; }
- (void)upFail:(NSString *)msg { sUpBusy = NO; [self upSend:@"upProg" payload:@{ @"stage": @"error", @"pct": @0, @"msg": msg ?: @"Erreur" }]; }

- (void)handleUpdate:(NSDictionary *)b {
    NSString *op = StrOrNil(b[@"op"]);
    if ([op isEqualToString:@"cancel"]) { [sUpTask cancel]; sUpTask = nil; sUpBusy = NO; return; }
    if ([op isEqualToString:@"install"]) { sUpApplyAfter = [b[@"apply"] boolValue]; [self upInstall]; return; }
    if ([op isEqualToString:@"apply"]) { if (sStage) [self upApply:YES]; else [self upFail:@"Aucune mise à jour préparée."]; return; }
    if (![op isEqualToString:@"check"]) return;
    NSString *repo = StrOrNil(b[@"repo"]); if (!repo.length) repo = @"Lahbib-colab/MindFlowStudio"; BOOL silent = [b[@"silent"] boolValue];
    NSString *cur = [[NSBundle mainBundle] infoDictionary][@"CFBundleShortVersionString"] ?: @"0";
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$" options:0 error:nil];
    if (!repo.length || [re numberOfMatchesInString:repo options:0 range:NSMakeRange(0, repo.length)] != 1) {
        [self upSend:@"upReply" payload:@{ @"ok": @NO, @"err": @"Indiquez le dépôt sous la forme utilisateur/dépôt.", @"cur": cur, @"silent": @(silent) }]; return;
    }
    NSMutableURLRequest *r = [self upRequest:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest", repo] accept:@"application/vnd.github+json"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        NSDictionary *rel = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (err || code != 200 || ![rel isKindOfClass:[NSDictionary class]]) {
            NSString *m = err ? @"Connexion à GitHub impossible." : code == 404 ? @"Aucune release trouvée (dépôt privé ? ajoutez un jeton dans l’import GitHub)." : code == 403 ? @"Limite GitHub atteinte, réessayez plus tard." : [NSString stringWithFormat:@"Erreur GitHub (%ld).", (long)code];
            [self upSend:@"upReply" payload:@{ @"ok": @NO, @"err": m, @"cur": cur, @"silent": @(silent) }]; return;
        }
        NSString *tag = StrOrNil(rel[@"tag_name"]) ?: @"";
        NSDictionary *asset = nil;
        for (NSDictionary *a in ([rel[@"assets"] isKindOfClass:[NSArray class]] ? rel[@"assets"] : @[])) {
            NSString *n = StrOrNil(a[@"name"]);
            if ([n.lowercaseString hasSuffix:@".dmg"]) { asset = a; break; }
        }
        BOOL newer = VerCmp(cur, tag) < 0;
        if (asset) sUpAsset = @{ @"url": StrOrNil(asset[@"url"]) ?: @"", @"name": StrOrNil(asset[@"name"]) ?: @"", @"size": asset[@"size"] ?: @0, @"digest": StrOrNil(asset[@"digest"]) ?: @"" };
        else sUpAsset = nil;
        [self upSend:@"upReply" payload:@{ @"ok": @YES, @"cur": cur, @"ver": [tag stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"vV"]], @"newer": @(newer), @"hasAsset": @(asset != nil),
            @"size": asset[@"size"] ?: @0, @"notes": [(StrOrNil(rel[@"body"]) ?: @"") substringToIndex:MIN(900, [StrOrNil(rel[@"body"]) ?: @"" length])], @"html": StrOrNil(rel[@"html_url"]) ?: @"", @"silent": @(silent) }];
    }] resume];
}

// Téléchargement d'un fichier (build GitHub) vers ~/Téléchargements, avec le jeton du Trousseau pour les dépôts privés.
- (void)handleDownload:(NSDictionary *)b {
    NSString *url = StrOrNil(b[@"url"]) ?: @"", *api = StrOrNil(b[@"api"]) ?: @"", *name = StrOrNil(b[@"name"]) ?: @"fichier";
    NSString *tk = [self keychainToken]; BOOL useApi = api.length && tk.length && [api hasPrefix:@"https://api.github.com/"];
    NSString *target = useApi ? api : url;
    if (![target hasPrefix:@"https://"]) { [self upSend:@"dlReply" payload:@{ @"ok": @NO, @"name": name, @"err": @"lien invalide" }]; return; }
    NSString *safe = [[name stringByReplacingOccurrencesOfString:@"/" withString:@"_"] stringByReplacingOccurrencesOfString:@":" withString:@"_"];
    if (!safe.pathExtension.length && [api containsString:@"/artifacts/"]) safe = [safe stringByAppendingString:@".zip"];
    NSMutableURLRequest *r = useApi ? [self upRequest:api accept:@"application/octet-stream"] : [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    [[[NSURLSession sharedSession] downloadTaskWithRequest:r completionHandler:^(NSURL *loc, NSURLResponse *resp, NSError *err) {
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        if (err || !loc || code >= 400) {
            NSString *why = code == 404 || code == 401 || code == 403 ? @"accès refusé (jeton GitHub requis ?)" : @"réseau";
            [self upSend:@"dlReply" payload:@{ @"ok": @NO, @"name": safe, @"err": why }]; return;
        }
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dir = NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES).firstObject;
        NSString *dst = [dir stringByAppendingPathComponent:safe]; int i = 1;
        while ([fm fileExistsAtPath:dst]) { dst = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ (%d).%@", [safe stringByDeletingPathExtension], i++, safe.pathExtension]]; }
        NSError *mv = nil; [fm moveItemAtURL:loc toURL:[NSURL fileURLWithPath:dst] error:&mv];
        if (mv) { [self upSend:@"dlReply" payload:@{ @"ok": @NO, @"name": safe, @"err": @"enregistrement impossible" }]; return; }
        dispatch_async(dispatch_get_main_queue(), ^{ [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:dst]]]; });
        [self upSend:@"dlReply" payload:@{ @"ok": @YES, @"name": dst.lastPathComponent }];
    }] resume];
}

/// Dossier où installer la mise à jour : l'app elle-même si son dossier est modifiable, sinon /Applications, sinon ~/Applications.
- (NSString *)upDestination {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundle = [[NSBundle mainBundle] bundlePath];
    BOOL translocated = [bundle containsString:@"/AppTranslocation/"] || [bundle hasPrefix:@"/Volumes/"];
    if ([bundle.pathExtension isEqualToString:@"app"] && !translocated && [fm isWritableFileAtPath:[bundle stringByDeletingLastPathComponent]]) return bundle;
    NSString *name = [bundle.lastPathComponent.pathExtension isEqualToString:@"app"] && !translocated ? bundle.lastPathComponent : @"MindFlow Studio.app";
    NSString *sys = [@"/Applications" stringByAppendingPathComponent:name];
    if ([fm isWritableFileAtPath:@"/Applications"]) return sys;
    NSString *userApps = [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"];
    [fm createDirectoryAtPath:userApps withIntermediateDirectories:YES attributes:nil error:nil];
    if ([fm isWritableFileAtPath:userApps]) return [userApps stringByAppendingPathComponent:name];
    return nil;
}

- (void)upInstall {
    if (sUpBusy) return;
    if (!sUpAsset || ![sUpAsset[@"url"] length]) { [self upFail:@"Aucun fichier .dmg dans cette release."]; return; }
    NSString *bundle = [[NSBundle mainBundle] bundlePath];
    sTarget = [self upDestination];
    if (!sTarget) { [self upFail:@"Impossible de trouver un dossier d’installation modifiable."]; return; }
    sFallback = ![sTarget isEqualToString:bundle];
    if (sStage) { if (sUpApplyAfter) [self upApply:YES]; return; }
    sUpBusy = YES; sUpLastPct = -1;
    [self upProgress:@"download" pct:0 msg:@"Connexion…"];
    sUpSession = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration] delegate:(id<NSURLSessionDelegate>)self delegateQueue:[NSOperationQueue mainQueue]];
    sUpTask = [sUpSession downloadTaskWithRequest:[self upRequest:sUpAsset[@"url"] accept:@"application/octet-stream"]];
    [sUpTask resume];
}

- (void)upApply:(BOOL)reopen {
    if (sUpApplied || !sStage || !sScript) return; sUpApplied = YES;
    [self upProgress:@"restart" pct:50 msg:@"Enregistrement puis redémarrage…"];
    [self runJS:@"try{MF.flush()}catch(e){}"];
    NSTask *t = [[NSTask alloc] init]; t.launchPath = @"/bin/sh";
    t.arguments = @[@"-c", @"nohup /bin/sh \"$0\" \"$1\" \"$2\" \"$3\" \"$4\" \"$5\" >/dev/null 2>&1 &", sScript, [NSString stringWithFormat:@"%d", getpid()], sStage, sTarget ?: [[NSBundle mainBundle] bundlePath], sWork, reopen ? @"open" : @"quiet"];
    @try { [t launch]; } @catch (NSException *e) { sUpApplied = NO; [self upFail:@"Impossible de lancer le remplacement."]; return; }
    if (!reopen) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self upProgress:@"restart" pct:100 msg:@"Redémarrage…"]; [NSApp terminate:nil]; });
}

- (void)applicationWillTerminate:(NSNotification *)note { if (sStage && !sUpApplied && !sFallback) [self upApply:NO]; }

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didWriteData:(int64_t)n totalBytesWritten:(int64_t)w totalBytesExpectedToWrite:(int64_t)total {
    double exp = total > 0 ? (double)total : [sUpAsset[@"size"] doubleValue];
    int pct = exp > 0 ? (int)MIN(100.0, 100.0 * w / exp) : 0;
    if (pct == sUpLastPct) return; sUpLastPct = pct;
    [self upProgress:@"download" pct:pct msg:[NSString stringWithFormat:@"%.1f / %.1f Mo", w / 1048576.0, exp / 1048576.0]];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (error && error.code != NSURLErrorCancelled) [self upFail:@"Téléchargement interrompu."];
    else if (!error && [(NSHTTPURLResponse *)task.response statusCode] >= 400) [self upFail:[NSString stringWithFormat:@"Téléchargement refusé (%ld).", (long)[(NSHTTPURLResponse *)task.response statusCode]]];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didFinishDownloadingToURL:(NSURL *)location {
    if ([(NSHTTPURLResponse *)task.response statusCode] >= 400) return;
    NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"mfupdate-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    [[NSFileManager defaultManager] createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *dmg = [work stringByAppendingPathComponent:@"update.dmg"];
    NSError *mv = nil; [[NSFileManager defaultManager] moveItemAtPath:location.path toPath:dmg error:&mv];
    if (mv) { [self upFail:@"Impossible d’enregistrer le fichier téléchargé."]; return; }
    NSString *digest = sUpAsset[@"digest"];
    NSString *myId = [[NSBundle mainBundle] bundleIdentifier];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // 1) Vérification d'intégrité (SHA-256 fourni par GitHub, si présent)
        [self upProgress:@"verify" pct:30 msg:@"Contrôle d’intégrité…"];
        if ([digest hasPrefix:@"sha256:"]) {
            NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:dmg]; CC_SHA256_CTX c; CC_SHA256_Init(&c);
            while (YES) { @autoreleasepool { NSData *d = [fh readDataOfLength:1 << 20]; if (!d.length) break; CC_SHA256_Update(&c, d.bytes, (CC_LONG)d.length); } }
            unsigned char h[CC_SHA256_DIGEST_LENGTH]; CC_SHA256_Final(h, &c); NSMutableString *hex = [NSMutableString string];
            for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", h[i]];
            if (![[digest substringFromIndex:7].lowercaseString isEqualToString:hex]) { [self upFail:@"Fichier corrompu (empreinte SHA-256 différente)."]; return; }
        }
        [self upProgress:@"verify" pct:100 msg:@"Intégrité vérifiée"];
        // 2) Installation : montage du DMG, copie de la nouvelle app dans un dossier temporaire
        [self upProgress:@"install" pct:10 msg:@"Ouverture de l’image disque…"];
        NSString *mp = [work stringByAppendingPathComponent:@"mnt"]; [[NSFileManager defaultManager] createDirectoryAtPath:mp withIntermediateDirectories:YES attributes:nil error:nil];
        int st = 0; RunTool(@"/usr/bin/hdiutil", @[@"attach", @"-nobrowse", @"-readonly", @"-noautoopen", @"-mountpoint", mp, dmg], &st);
        if (st != 0) { [self upFail:@"Impossible d’ouvrir l’image disque."]; return; }
        NSString *src = nil; for (NSString *n in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:mp error:nil]) if ([n hasSuffix:@".app"]) { src = [mp stringByAppendingPathComponent:n]; break; }
        if (!src) { RunTool(@"/usr/bin/hdiutil", @[@"detach", mp, @"-force"], NULL); [self upFail:@"Aucune application dans l’image disque."]; return; }
        [self upProgress:@"install" pct:40 msg:@"Copie de la nouvelle version…"];
        NSString *stage = [work stringByAppendingPathComponent:@"new.app"];
        RunTool(@"/usr/bin/ditto", @[src, stage], &st);
        RunTool(@"/usr/bin/hdiutil", @[@"detach", mp, @"-force"], NULL);
        NSDictionary *ni = [NSDictionary dictionaryWithContentsOfFile:[stage stringByAppendingPathComponent:@"Contents/Info.plist"]];
        if (st != 0 || ![ni[@"CFBundleIdentifier"] isEqualToString:myId]) { [self upFail:@"La mise à jour téléchargée n’est pas valide."]; return; }
        [self upProgress:@"install" pct:80 msg:@"Préparation du remplacement…"];
        NSString *script = [work stringByAppendingPathComponent:@"swap.sh"];
        NSString *sh = @"#!/bin/sh\nPID=$1; NEW=\"$2\"; DST=\"$3\"; BAK=\"$DST.old-update\"; WORK=\"$4\"\ni=0; while kill -0 $PID 2>/dev/null && [ $i -lt 150 ]; do sleep 0.2; i=$((i+1)); done\nrm -rf \"$BAK\"\nif [ ! -e \"$DST\" ] || mv \"$DST\" \"$BAK\"; then\n  if ditto \"$NEW\" \"$DST\"; then xattr -dr com.apple.quarantine \"$DST\" 2>/dev/null; rm -rf \"$BAK\"; else rm -rf \"$DST\"; [ -e \"$BAK\" ] && mv \"$BAK\" \"$DST\"; fi\nfi\n[ \"$5\" = open ] && open \"$DST\"\nrm -rf \"$WORK\"\n";
        [sh writeToFile:script atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [self upProgress:@"install" pct:100 msg:@"Prêt"];
        // 3) Mise à jour prête : remplacement immédiat (si demandé) ou au prochain redémarrage / à la fermeture
        sStage = stage; sScript = script; sWork = work; sUpBusy = NO;
        [self upProgress:@"ready" pct:100 msg:@"Mise à jour prête"];
        if (sUpApplyAfter) dispatch_async(dispatch_get_main_queue(), ^{ [self upApply:YES]; });
    });
}

#pragma mark - Menus

- (void)js:(NSMenuItem *)item {
    NSArray *rep = item.representedObject;
    if (![rep isKindOfClass:[NSArray class]] || rep.count == 0) return;
    NSString *js = rep.count > 1 ? [NSString stringWithFormat:@"MF.cmd(%@, %@)", JSLit(rep[0]), JSLit(rep[1])] : [NSString stringWithFormat:@"MF.cmd(%@)", JSLit(rep[0])];
    [self runJS:js];
}

- (NSMenuItem *)add:(NSMenu *)m title:(NSString *)t action:(SEL)a key:(NSString *)k mods:(NSEventModifierFlags)mods {
    NSMenuItem *it = [m addItemWithTitle:t action:a keyEquivalent:k ?: @""];
    if (k.length) it.keyEquivalentModifierMask = mods;
    return it;
}

- (NSMenuItem *)cmd:(NSMenu *)m title:(NSString *)t name:(NSString *)n arg:(NSString *)arg key:(NSString *)k mods:(NSEventModifierFlags)mods {
    NSMenuItem *it = [self add:m title:t action:@selector(js:) key:k mods:mods];
    it.target = self;
    it.representedObject = arg ? @[n, arg] : @[n];
    return it;
}

- (NSMenu *)topMenu:(NSString *)title {
    NSMenuItem *host = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    host.submenu = menu;
    [self.menuBar addItem:host];
    return menu;
}

- (void)buildMenu {
    NSMenu *bar = [[NSMenu alloc] initWithTitle:@"MainMenu"]; // la barre est remplie entièrement avant d'être installée
    self.menuBar = bar;
    NSString *app = @"MindFlow Studio";

    NSMenu *m = [self topMenu:app];
    [self add:m title:[@"À propos de " stringByAppendingString:app] action:@selector(showAbout:) key:nil mods:0];
    [self cmd:m title:@"Rechercher une mise à jour…" name:@"update" arg:nil key:nil mods:0];
    [m addItem:NSMenuItem.separatorItem];
    [self add:m title:[@"Masquer " stringByAppendingString:app] action:@selector(hide:) key:@"h" mods:CMD];
    [self add:m title:@"Masquer les autres" action:@selector(hideOtherApplications:) key:@"h" mods:CMD | OPT];
    [self add:m title:@"Tout afficher" action:@selector(unhideAllApplications:) key:nil mods:0];
    [m addItem:NSMenuItem.separatorItem];
    [self add:m title:[@"Quitter " stringByAppendingString:app] action:@selector(terminate:) key:@"q" mods:CMD];

    m = [self topMenu:@"Fichier"];
    [self cmd:m title:@"Nouvelle carte…" name:@"newMap" arg:nil key:@"n" mods:CMD];
    [self add:m title:@"Ouvrir…" action:@selector(openDocument:) key:@"o" mods:CMD].target = self;
    [m addItem:NSMenuItem.separatorItem];
    [self cmd:m title:@"Actualiser depuis GitHub" name:@"ghRefresh" arg:nil key:@"r" mods:CMD | SHF];
    [self cmd:m title:@"Renommer la carte…" name:@"renameMap" arg:nil key:nil mods:0];
    [self cmd:m title:@"Dupliquer la carte" name:@"duplicateMap" arg:nil key:nil mods:0];
    [self cmd:m title:@"Supprimer la carte…" name:@"deleteMap" arg:nil key:nil mods:0];
    [m addItem:NSMenuItem.separatorItem];
    [self cmd:m title:@"Exporter en image PNG…" name:@"exportPNG" arg:nil key:@"e" mods:CMD | SHF];
    [self cmd:m title:@"Exporter en PDF…" name:@"exportPDF" arg:nil key:nil mods:0];
    [self cmd:m title:@"Exporter en PowerPoint…" name:@"exportPPTX" arg:nil key:nil mods:0];
    [self cmd:m title:@"Exporter en plan Markdown…" name:@"exportMD" arg:nil key:nil mods:0];
    [self cmd:m title:@"Enregistrer sous…" name:@"exportFile" arg:nil key:@"s" mods:CMD | SHF];
    [m addItem:NSMenuItem.separatorItem];
    [self cmd:m title:@"Importer une icône SVG…" name:@"importSvg" arg:nil key:nil mods:0];
    [self cmd:m title:@"Synchronisation iCloud…" name:@"syncModal" arg:nil key:nil mods:0];
    [m addItem:NSMenuItem.separatorItem];
    [self cmd:m title:@"Fermer l’onglet" name:@"closeTab" arg:nil key:@"w" mods:CMD];
    [self add:m title:@"Fermer la fenêtre" action:@selector(performClose:) key:@"w" mods:CMD | SHF];

    m = [self topMenu:@"Édition"];
    [self cmd:m title:@"Annuler" name:@"undo" arg:nil key:@"z" mods:CMD];
    [self cmd:m title:@"Rétablir" name:@"redo" arg:nil key:@"z" mods:CMD | SHF];
    [m addItem:NSMenuItem.separatorItem];
    [self add:m title:@"Couper" action:@selector(cut:) key:@"x" mods:CMD];
    [self add:m title:@"Copier" action:@selector(copy:) key:@"c" mods:CMD];
    [self add:m title:@"Coller" action:@selector(paste:) key:@"v" mods:CMD];
    [self add:m title:@"Tout sélectionner" action:@selector(selectAll:) key:@"a" mods:CMD];
    [m addItem:NSMenuItem.separatorItem];
    [self cmd:m title:@"Nœud enfant (Tab)" name:@"addChild" arg:nil key:nil mods:0];
    [self cmd:m title:@"Nœud frère (Entrée)" name:@"addSibling" arg:nil key:nil mods:0];
    [self cmd:m title:@"Renommer le nœud (F2)" name:@"editNode" arg:nil key:nil mods:0];
    [self cmd:m title:@"Dupliquer la branche" name:@"duplicateNode" arg:nil key:@"d" mods:CMD];
    [self cmd:m title:@"Replier / déplier (Espace)" name:@"toggleFold" arg:nil key:nil mods:0];
    [self cmd:m title:@"Copier le style" name:@"copyStyle" arg:nil key:@"c" mods:CMD | OPT];
    [self cmd:m title:@"Coller le style" name:@"pasteStyle" arg:nil key:@"v" mods:CMD | OPT];
    [self cmd:m title:@"Ajouter une image au nœud…" name:@"addImage" arg:nil key:nil mods:0];
    [self cmd:m title:@"Retirer l’image du nœud" name:@"removeImage" arg:nil key:nil mods:0];
    [self cmd:m title:@"Supprimer le nœud (⌫)" name:@"deleteNode" arg:nil key:nil mods:0];
    [m addItem:NSMenuItem.separatorItem];
    [self cmd:m title:@"Rechercher…" name:@"find" arg:nil key:@"f" mods:CMD];
    [self cmd:m title:@"Résultat suivant" name:@"findNext" arg:nil key:@"g" mods:CMD];
    [self cmd:m title:@"Résultat précédent" name:@"findPrev" arg:nil key:@"g" mods:CMD | SHF];

    m = [self topMenu:@"Présentation"];
    [self cmd:m title:@"Zoom avant" name:@"zoomIn" arg:nil key:@"+" mods:CMD];
    [self cmd:m title:@"Zoom arrière" name:@"zoomOut" arg:nil key:@"-" mods:CMD];
    [self cmd:m title:@"Taille réelle" name:@"zoomReset" arg:nil key:@"0" mods:CMD];
    [self cmd:m title:@"Ajuster à la fenêtre" name:@"fit" arg:nil key:@"9" mods:CMD];
    [self cmd:m title:@"Centrer sur le thème central" name:@"centerRoot" arg:nil key:nil mods:0];
    [self cmd:m title:@"Tout déplier" name:@"expandAll" arg:nil key:@"=" mods:CMD | OPT];
    [self cmd:m title:@"Tout replier" name:@"collapseAll" arg:nil key:@"-" mods:CMD | OPT];
    [self cmd:m title:@"Plan d’ensemble" name:@"toggleMini" arg:nil key:@"o" mods:CMD | OPT];
    [m addItem:NSMenuItem.separatorItem];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@"Disposition"];
    [self cmd:sub title:@"Étoile" name:@"layout" arg:@"star" key:@"1" mods:CMD | OPT];
    [self cmd:sub title:@"Arbre" name:@"layout" arg:@"tree" key:@"2" mods:CMD | OPT];
    [self cmd:sub title:@"Organigramme" name:@"layout" arg:@"org" key:@"3" mods:CMD | OPT];
    NSMenuItem *host = [m addItemWithTitle:@"Disposition" action:nil keyEquivalent:@""]; host.submenu = sub;
    sub = [[NSMenu alloc] initWithTitle:@"Thème"];
    [self cmd:sub title:@"Automatique" name:@"theme" arg:@"auto" key:nil mods:0];
    [self cmd:sub title:@"Clair" name:@"theme" arg:@"paper" key:nil mods:0];
    [self cmd:sub title:@"Sombre" name:@"theme" arg:@"midnight" key:nil mods:0];
    [self cmd:sub title:@"Océan" name:@"theme" arg:@"ocean" key:nil mods:0];
    [self cmd:sub title:@"Sauge" name:@"theme" arg:@"sage" key:nil mods:0];
    host = [m addItemWithTitle:@"Thème" action:nil keyEquivalent:@""]; host.submenu = sub;
    [self cmd:m title:@"Harmoniser les couleurs" name:@"harmonize" arg:nil key:nil mods:0];
    [self cmd:m title:@"Grille à points" name:@"toggleGrid" arg:nil key:nil mods:0];
    [self cmd:m title:@"Animations" name:@"toggleAnim" arg:nil key:nil mods:0];
    [self cmd:m title:@"Inspecteur de style" name:@"toggleInspector" arg:nil key:@"i" mods:CMD | OPT];
    [m addItem:NSMenuItem.separatorItem];
    [self add:m title:@"Passer en plein écran" action:@selector(toggleFullScreen:) key:@"f" mods:CMD | CTL];

    m = [self topMenu:@"Fenêtre"];
    [self add:m title:@"Réduire" action:@selector(performMiniaturize:) key:@"m" mods:CMD];
    [self add:m title:@"Zoom" action:@selector(performZoom:) key:nil mods:0];
    [m addItem:NSMenuItem.separatorItem];
    [self cmd:m title:@"Onglet suivant" name:@"nextTab" arg:nil key:@"\t" mods:CTL];
    [self cmd:m title:@"Onglet précédent" name:@"prevTab" arg:nil key:@"\t" mods:CTL | SHF];
    [m addItem:NSMenuItem.separatorItem];
    [self add:m title:@"Tout ramener au premier plan" action:@selector(arrangeInFront:) key:nil mods:0];
    [NSApp setWindowsMenu:m];

    m = [self topMenu:@"Aide"];
    [self cmd:m title:@"Raccourcis clavier" name:@"help" arg:nil key:@"?" mods:CMD];
    [self cmd:m title:@"Nouveautés de cette version" name:@"news" arg:nil key:nil mods:0];
    [NSApp setHelpMenu:m];
    [NSApp setMainMenu:bar];
}

@end
