// neocity_rp.mm
// Native NEOCITY RP Launcher Page & FiveM-Style WKWebView NUI Overlay compiled directly into libgtacompat.dylib.
// Directly uses online_set_server, online_set_server_password, compat_OnlineSetName, online_session_parse,
// and online_work_status from macport/compat/src/online.mm.

#if defined(MACPORT_IOS)

#import "neocity_rp.h"
#import "online.h"
#import <WebKit/WebKit.h>

#pragma mark - Custom Sidebar Icon

UIImage *NeoCitySidebarIcon(void) {
    CGSize sz = CGSizeMake(96, 96);
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        NSArray *colors = @[
            (id)[UIColor colorWithRed:0.86 green:0.12 blue:0.16 alpha:1.0].CGColor,
            (id)[UIColor colorWithRed:0.24 green:0.03 blue:0.06 alpha:1.0].CGColor
        ];
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGGradientRef g = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(c, g, CGPointZero, CGPointMake(sz.width, sz.height), 0);
        CGGradientRelease(g);
        CGColorSpaceRelease(cs);

        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont systemFontOfSize:44 weight:UIFontWeightBlack],
            NSForegroundColorAttributeName: [UIColor whiteColor]
        };
        NSString *txt = @"NC";
        CGSize ts = [txt sizeWithAttributes:attrs];
        [txt drawAtPoint:CGPointMake((sz.width - ts.width) / 2.0, (sz.height - ts.height) / 2.0) withAttributes:attrs];
    }];
}

#pragma mark - FiveM-Style WKWebView NUI Overlay

@interface NeoCityPassthroughView : UIView
@property (nonatomic, assign) BOOL nuiFocused;
@property (nonatomic, weak) UIButton *menuBtn;
@property (nonatomic, weak) WKWebView *webView;
@end

@implementation NeoCityPassthroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.menuBtn && !self.menuBtn.hidden) {
        CGPoint p = [self convertPoint:point toView:self.menuBtn];
        if ([self.menuBtn pointInside:p withEvent:event]) return self.menuBtn;
    }
    if (self.nuiFocused && self.webView && !self.webView.hidden) {
        return [super hitTest:point withEvent:event];
    }
    return nil;
}
@end

@interface NeoCityNuiManager : NSObject <WKScriptMessageHandler, WKNavigationDelegate>
@property (nonatomic, strong) NeoCityPassthroughView *container;
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UIButton *menuBtn;
@property (nonatomic, strong) NSTimer *hudTimer;
+ (instancetype)shared;
- (void)attachToWindow:(UIWindow *)window;
- (void)detach;
@end

@implementation NeoCityNuiManager

+ (instancetype)shared {
    static NeoCityNuiManager *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [NeoCityNuiManager new]; });
    return s;
}

- (NSDictionary *)currentConfig {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    std::string stateStr;
    bool isHost = false;
    std::vector<OnlinePlayer> players;
    online_session_parse(&stateStr, &isHost, &players);
    std::string work = online_work_status();
    std::string pname = online_profile_name();
    return @{
        @"serverName": [ud stringForKey:@"nc_server_name"] ?: @"NEOCITY RP",
        @"apiUrl": [ud stringForKey:@"nc_api_url"] ?: @"https://proxy-butter-floors-independently.trycloudflare.com",
        @"relay": [NSString stringWithUTF8String:online_server().c_str()],
        @"nuiUrl": [ud stringForKey:@"nc_nui_url"] ?: @"",
        @"characterName": pname.empty() ? ([ud stringForKey:@"nc_char_name"] ?: @"Warga Baru") : [NSString stringWithUTF8String:pname.c_str()],
        @"job": work.empty() ? @"Warga" : [NSString stringWithUTF8String:work.c_str()],
        @"onlinePlayers": @(MAX(1, (int)players.size())),
        @"cash": @([ud integerForKey:@"nc_cash"] ?: 5000),
        @"bank": @([ud integerForKey:@"nc_bank"])
    };
}

- (void)postToWeb:(NSDictionary *)payload {
    if (!self.webView || !payload) return;
    NSData *d = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!d) return;
    NSString *js = [NSString stringWithFormat:@"window.postMessage(%@, '*');",
                    [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.webView evaluateJavaScript:js completionHandler:nil];
    });
}

- (void)attachToWindow:(UIWindow *)window {
    [self detach];
    if (!window) return;

    NeoCityPassthroughView *box = [[NeoCityPassthroughView alloc] initWithFrame:window.bounds];
    box.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    box.backgroundColor = UIColor.clearColor;
    box.nuiFocused = YES;

    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.allowsInlineMediaPlayback = YES;
    [cfg.userContentController addScriptMessageHandler:self name:@"rpNui"];

    WKWebView *wv = [[WKWebView alloc] initWithFrame:box.bounds configuration:cfg];
    wv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    wv.opaque = NO;
    wv.backgroundColor = UIColor.clearColor;
    wv.scrollView.backgroundColor = UIColor.clearColor;
    wv.scrollView.bounces = NO;
    wv.scrollView.scrollEnabled = NO;
    wv.navigationDelegate = self;
    [box addSubview:wv];

    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:@"MENU RP" forState:UIControlStateNormal];
    [btn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
    btn.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.12 alpha:0.84];
    btn.layer.cornerRadius = 8.0;
    btn.layer.borderWidth = 1.0;
    btn.layer.borderColor = [UIColor colorWithRed:0.92 green:0.22 blue:0.26 alpha:0.8].CGColor;
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    [btn addTarget:self action:@selector(toggleMenu) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:btn];

    UILayoutGuide *safe = box.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [btn.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8.0],
        [btn.centerXAnchor constraintEqualToAnchor:box.centerXAnchor],
        [btn.widthAnchor constraintEqualToConstant:86.0],
        [btn.heightAnchor constraintEqualToConstant:28.0]
    ]];

    box.webView = wv;
    box.menuBtn = btn;
    self.container = box;
    self.webView = wv;
    self.menuBtn = btn;
    [window addSubview:box];

    NSString *customUrl = [NSUserDefaults.standardUserDefaults stringForKey:@"nc_nui_url"];
    if (customUrl.length > 0 && ([customUrl hasPrefix:@"http://"] || [customUrl hasPrefix:@"https://"])) {
        [wv loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:customUrl]]];
    } else {
        NSString *nuiDir = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"custom-nui"];
        NSString *idx = [nuiDir stringByAppendingPathComponent:@"index.html"];
        if ([NSFileManager.defaultManager fileExistsAtPath:idx]) {
            [wv loadFileURL:[NSURL fileURLWithPath:idx] allowingReadAccessToURL:[NSURL fileURLWithPath:nuiDir]];
        } else {
            box.nuiFocused = NO;
        }
    }

    __weak NeoCityNuiManager *wself = self;
    self.hudTimer = [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:YES block:^(NSTimer *t) {
        NeoCityNuiManager *me = wself;
        if (me) [me postToWeb:@{ @"type": @"initSession", @"config": [me currentConfig] }];
    }];
}

- (void)toggleMenu {
    BOOL next = !self.container.nuiFocused;
    self.container.nuiFocused = next;
    [self postToWeb:@{ @"type": @"toggleMenu", @"open": @(next) }];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    [self postToWeb:@{ @"type": @"initSession", @"config": [self currentConfig] }];
}

- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)message {
    if (![message.name isEqualToString:@"rpNui"] || ![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *b = (NSDictionary *)message.body;
    NSString *action = b[@"action"];
    if ([action isEqualToString:@"setFocus"]) {
        self.container.nuiFocused = [b[@"focused"] boolValue];
    } else if ([action isEqualToString:@"dismissLoading"]) {
        self.container.nuiFocused = NO;
    } else if ([action isEqualToString:@"getConfig"]) {
        [self postToWeb:@{ @"type": @"initSession", @"config": [self currentConfig] }];
    } else if ([action isEqualToString:@"sendChat"]) {
        NSString *txt = b[@"text"];
        if (txt.length > 0) compat_OnlineSendChat(txt.UTF8String);
    } else if ([action isEqualToString:@"disconnect"]) {
        [self detach];
    }
}

- (void)detach {
    [self.hudTimer invalidate];
    self.hudTimer = nil;
    if (self.webView) {
        [self.webView.configuration.userContentController removeScriptMessageHandlerForName:@"rpNui"];
        [self.webView removeFromSuperview];
        self.webView = nil;
    }
    if (self.container) {
        [self.container removeFromSuperview];
        self.container = nil;
    }
    self.menuBtn = nil;
}

@end

#pragma mark - Native NEOCITY RP Page inside MPLauncherViewController

@interface NeoCityRPPageView : UIView
@property (nonatomic, weak) UIViewController *ownerVC;
@property (nonatomic, copy) void (^onLaunch)(void);
@property (nonatomic, strong) CAGradientLayer *bgGrad;
@property (nonatomic, strong) UILabel *emblemLbl;
@property (nonatomic, strong) UILabel *subLbl;
@property (nonatomic, strong) UIButton *playBtn;
@property (nonatomic, strong) UILabel *statusLbl;
@property (nonatomic, strong) UIButton *accountBtn;
@property (nonatomic, strong) UIButton *serverBtn;
@property (nonatomic, strong) UIButton *portalBtn;
@property (nonatomic, assign) NSInteger onlinePlayers;
@property (nonatomic, assign) BOOL serverOnline;
@end

@implementation NeoCityRPPageView

- (instancetype)initWithOwner:(UIViewController *)owner onLaunch:(void (^)(void))onLaunch {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _ownerVC = owner;
    _onLaunch = [onLaunch copy];

    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    if (![ud stringForKey:@"nc_server_name"]) [ud setObject:@"NEOCITY RP" forKey:@"nc_server_name"];
    if (![ud stringForKey:@"nc_api_url"]) [ud setObject:@"https://proxy-butter-floors-independently.trycloudflare.com" forKey:@"nc_api_url"];
    if (![ud stringForKey:@"nc_relay_addr"]) [ud setObject:@"10.88.0.1:7788" forKey:@"nc_relay_addr"];
    if (![ud stringForKey:@"nc_relay_pass"]) [ud setObject:@"neocity-live-pass" forKey:@"nc_relay_pass"];
    if (![ud stringForKey:@"nc_char_name"]) [ud setObject:@"Warga Baru" forKey:@"nc_char_name"];
    [ud synchronize];

    _bgGrad = [CAGradientLayer layer];
    _bgGrad.colors = @[
        (id)[UIColor colorWithRed:0.58 green:0.06 blue:0.08 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:0.20 green:0.03 blue:0.05 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:0.06 green:0.02 blue:0.03 alpha:1.0].CGColor
    ];
    _bgGrad.startPoint = CGPointMake(0, 0);
    _bgGrad.endPoint = CGPointMake(1, 1);
    [self.layer insertSublayer:_bgGrad atIndex:0];

    _emblemLbl = [UILabel new];
    _emblemLbl.font = [UIFont systemFontOfSize:44 weight:UIFontWeightBlack];
    _emblemLbl.textColor = UIColor.whiteColor;
    _emblemLbl.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_emblemLbl];

    _subLbl = [UILabel new];
    _subLbl.text = @"ROLEPLAY INDONESIA · DEDICATED SERVER + VOICE + NUI";
    _subLbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
    _subLbl.textColor = [UIColor colorWithWhite:0.9 alpha:0.85];
    _subLbl.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_subLbl];

    _playBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [_playBtn setTitle:@"▶  MAIN" forState:UIControlStateNormal];
    [_playBtn setTitleColor:[UIColor colorWithRed:0.06 green:0.06 blue:0.08 alpha:1.0] forState:UIControlStateNormal];
    _playBtn.titleLabel.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBlack];
    _playBtn.backgroundColor = UIColor.whiteColor;
    _playBtn.layer.cornerRadius = 10.0;
    [_playBtn addTarget:self action:@selector(playTapped) forControlEvents:UIControlEventTouchUpInside];
    UIView *bar = [UIView new];
    bar.backgroundColor = [UIColor colorWithRed:0.98 green:0.68 blue:0.10 alpha:1.0];
    bar.tag = 77;
    bar.userInteractionEnabled = NO;
    [_playBtn addSubview:bar];
    [self addSubview:_playBtn];

    _statusLbl = [UILabel new];
    _statusLbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    _statusLbl.textColor = [UIColor colorWithWhite:0.92 alpha:0.95];
    _statusLbl.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_statusLbl];

    _accountBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    _accountBtn.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.12 alpha:0.85];
    _accountBtn.layer.cornerRadius = 16.0;
    _accountBtn.layer.borderWidth = 1.0;
    _accountBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    [_accountBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    _accountBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightBold];
    [_accountBtn addTarget:self action:@selector(accountTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_accountBtn];

    _serverBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    _serverBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    _serverBtn.layer.cornerRadius = 8.0;
    [_serverBtn setTitle:@"Atur Server RP" forState:UIControlStateNormal];
    [_serverBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    _serverBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightBold];
    [_serverBtn addTarget:self action:@selector(serverTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_serverBtn];

    _portalBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    _portalBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.46 blue:0.64 alpha:0.88];
    _portalBtn.layer.cornerRadius = 8.0;
    [_portalBtn setTitle:@"Portal & WireGuard" forState:UIControlStateNormal];
    [_portalBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    _portalBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightBold];
    [_portalBtn addTarget:self action:@selector(portalTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_portalBtn];

    [self refreshLabels];
    [self pollStatus];
    return self;
}

- (void)refreshLabels {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSString *srv = [ud stringForKey:@"nc_server_name"] ?: @"NEOCITY RP";
    NSString *relay = [ud stringForKey:@"nc_relay_addr"] ?: @"10.88.0.1:7788";
    NSString *chr = [ud stringForKey:@"nc_char_name"] ?: @"Warga Baru";
    self.emblemLbl.text = srv.uppercaseString;
    [self.accountBtn setTitle:[NSString stringWithFormat:@"  AKUN · %@  ", chr] forState:UIControlStateNormal];
    self.statusLbl.text = self.serverOnline
        ? [NSString stringWithFormat:@"ONLINE (%ld warga) · Relay %@", (long)self.onlinePlayers, relay]
        : [NSString stringWithFormat:@"Relay: %@ · Siap Bermain", relay];
}

- (void)pollStatus {
    NSString *api = [NSUserDefaults.standardUserDefaults stringForKey:@"nc_api_url"] ?: @"";
    if (api.length == 0) return;
    NSURL *u = [NSURL URLWithString:[api stringByAppendingString:@"/api/public/status"]];
    if (!u) return;
    [[NSURLSession.sharedSession dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        if (e || !d) return;
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if (![j isKindOfClass:NSDictionary.class]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            self.serverOnline = YES;
            NSDictionary *srv = [j[@"server"] isKindOfClass:NSDictionary.class] ? j[@"server"] : nil;
            NSNumber *n = srv[@"players"] ?: j[@"onlinePlayers"] ?: j[@"playersOnline"] ?: j[@"online"];
            self.onlinePlayers = n ? n.integerValue : 1;
            [self refreshLabels];
        });
    }] resume];
}

- (void)accountTapped {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSString *chr = [ud stringForKey:@"nc_char_name"] ?: @"Warga Baru";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"AKUN NEOCITY RP"
                                                                message:@"Atur nama karakter IC yang akan tampil di dalam game dan voice chat."
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Nama Karakter IC (min. 3 huruf)";
        tf.text = chr;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Simpan" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *name = ac.textFields.firstObject.text;
        if (name.length >= 3) {
            [ud setObject:name forKey:@"nc_char_name"];
            [ud synchronize];
            compat_OnlineSetName(name.UTF8String);
            [self refreshLabels];
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Tutup" style:UIAlertActionStyleCancel handler:nil]];
    [self.ownerVC presentViewController:ac animated:YES completion:nil];
}

- (void)portalTapped {
    NSURL *u = [NSURL URLWithString:@"https://neocity-rp.pages.dev"];
    if (u) [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil];
}

- (void)serverTapped {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Server Roleplay"
                                                                message:@"Hubungkan ke backend & relay UDP 7788 server RP kamu."
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"Nama Kota"; tf.text = [ud stringForKey:@"nc_server_name"]; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"API URL (https://... atau http://10.88.0.1:4000)"; tf.text = [ud stringForKey:@"nc_api_url"]; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"Relay UDP (10.88.0.1:7788)"; tf.text = [ud stringForKey:@"nc_relay_addr"]; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"Join Password"; tf.text = [ud stringForKey:@"nc_relay_pass"]; }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"Custom NUI URL (opsional)"; tf.text = [ud stringForKey:@"nc_nui_url"]; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Simpan" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [ud setObject:(ac.textFields[0].text.length ? ac.textFields[0].text : @"NEOCITY RP") forKey:@"nc_server_name"];
        [ud setObject:(ac.textFields[1].text ?: @"") forKey:@"nc_api_url"];
        [ud setObject:(ac.textFields[2].text ?: @"") forKey:@"nc_relay_addr"];
        [ud setObject:(ac.textFields[3].text ?: @"") forKey:@"nc_relay_pass"];
        [ud setObject:(ac.textFields[4].text ?: @"") forKey:@"nc_nui_url"];
        [ud synchronize];
        [self refreshLabels];
        [self pollStatus];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Batal" style:UIAlertActionStyleCancel handler:nil]];
    [self.ownerVC presentViewController:ac animated:YES completion:nil];
}

- (void)playTapped {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSString *relay = [ud stringForKey:@"nc_relay_addr"] ?: @"";
    NSString *pass = [ud stringForKey:@"nc_relay_pass"] ?: @"";
    NSString *chr = [ud stringForKey:@"nc_char_name"] ?: @"Warga Baru";

    if (relay.length > 0) online_set_server(relay.UTF8String);
    if (pass.length > 0) online_set_server_password(pass.UTF8String);
    if (chr.length >= 3) compat_OnlineSetName(chr.UTF8String);

    UIWindow *win = self.window ?: self.ownerVC.view.window;
    if (self.onLaunch) self.onLaunch();
    if (win) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NeoCityAttachInGameNUI(win);
        });
    }
}

@end

UIView *NeoCityBuildRoleplayPage(UIViewController *owner, void (^onLaunchRoleplay)(void)) {
    return [[NeoCityRPPageView alloc] initWithOwner:owner onLaunch:onLaunchRoleplay];
}

void NeoCityLayoutRoleplayPage(UIView *page, CGRect bounds, UIEdgeInsets safe) {
    if (![page isKindOfClass:NeoCityRPPageView.class]) return;
    NeoCityRPPageView *p = (NeoCityRPPageView *)page;
    p.frame = bounds;
    p.bgGrad.frame = bounds;

    CGFloat cx = CGRectGetMidX(bounds) + 26.0;
    CGFloat cy = CGRectGetMidY(bounds);
    p.emblemLbl.frame = CGRectMake(cx - 220, cy - 102, 440, 54);
    p.subLbl.frame = CGRectMake(cx - 220, cy - 44, 440, 20);
    p.playBtn.frame = CGRectMake(cx - 130, cy - 10, 260, 52);
    UIView *bar = [p.playBtn viewWithTag:77];
    bar.frame = CGRectMake(0, 48, 260, 4);
    p.statusLbl.frame = CGRectMake(cx - 220, cy + 52, 440, 22);
    p.serverBtn.frame = CGRectMake(cx - 160, cy + 84, 150, 32);
    p.portalBtn.frame = CGRectMake(cx + 10, cy + 84, 150, 32);

    CGSize accSz = [p.accountBtn sizeThatFits:CGSizeMake(240, 34)];
    p.accountBtn.frame = CGRectMake(bounds.size.width - MAX(safe.right, 16) - MAX(120, accSz.width + 16),
                                    MAX(safe.top, 14) + 46, MAX(120, accSz.width + 16), 34);
}

void NeoCityAttachInGameNUI(UIWindow *window) {
    [[NeoCityNuiManager shared] attachToWindow:window];
}

void NeoCityDetachInGameNUI(void) {
    [[NeoCityNuiManager shared] detach];
}

#endif
