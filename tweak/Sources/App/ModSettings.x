#import "Core/SGCore.h"
#import "Settings/SGPage.h"
#import "Settings/SGPageStyle.h"
#import "Settings/SGModPage.h"
#import "Settings/SGGlowSwitch.h"
#import "Native/Home/Home.h"
#import "Shared/AdBlock/AdBlock.h"
#import "Shared/Player/PlayerSettings.h"
#import "Redesigned/Album/Album.h"
#import "Redesigned/Artist/Artist.h"
#import "Redesigned/Home/Home.h"
#import "Redesigned/Library/Library.h"
#import "Redesigned/Lyrics/Sing.h"
#import "Redesigned/Playlist/Playlist.h"
#import "Redesigned/Search/Search.h"
#import "Shared/Sing/SGSingModel.h"
#import "Shared/Flags/Flags.h"
#import "Shared/AudioEffects/AudioEffectsPage.h"
#import "Shared/Ambient/Ambient.h"
#import "Shared/AutoMix/AutoMix.h"
#import "Shared/LocalFiles/LocalFiles.h"
#import "Shared/Jam/WebJam.h"
#import "Shared/LiveActivity/LiveActivity.h"
#import "Shared/HeadGestures/HeadGestures.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Downloads/Downloads.h"
#import "Shared/ListeningStats/ListeningStats.h"
#import "App/About/About.h"
#import "Pages.h"

// The Misc page's switch that hides the Discord banner row in modSettingsPage below.
#define SGKeyHideDiscordBanner @"spotifyglass.hide.discordBanner"

static SGModRow *pageRow(NSString *title, NSString *symbol, UIViewController *(^page)(void)) {
    return SGWithSymbol(SGPageRow(title, page), symbol);
}

// How long the wordmark takes to carry its spectrum all the way round, matching the glow switch's turn.
static const double kRainbowSpinSeconds = 4;

static UIColor *SGRainbowTextColor(CGFloat width, CGFloat height, double phase) {
    width = MAX(1, width);
    height = MAX(1, height);
    NSArray<UIColor *> *stops = SGGlowRainbowColors();
    NSUInteger count = stops.count;
    if (count < 2) return UIColor.whiteColor;
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:count];
    for (UIColor *stop in stops) [colors addObject:(id)stop.CGColor];
    CGFloat *locations = malloc(sizeof(CGFloat) * count);
    for (NSUInteger i = 0; i < count; i++) locations[i] = (CGFloat)i / (CGFloat)(count - 1);
    CGFloat offset = (CGFloat)phase * width;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(width, height)];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, locations);
        CGContextDrawLinearGradient(context.CGContext, gradient, CGPointMake(-offset, 0), CGPointMake(width - offset, 0), 0);
        CGContextDrawLinearGradient(context.CGContext, gradient, CGPointMake(width - offset, 0), CGPointMake(2 * width - offset, 0), 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);
    }];
    free(locations);
    return [UIColor colorWithPatternImage:image];
}

@interface SGTaurusSettingsPage : SGModPage <UITextFieldDelegate>
- (instancetype)initWithSections:(NSArray<SGModSection *> *)sections;
@end

@implementation SGTaurusSettingsPage {
    NSArray<SGModSection *> *_allSections;
    NSArray<SGModSection *> *_indexedChildSections;
    UIView *_masthead;
    UILabel *_mastheadTitle, *_mastheadByline, *_compactTitle;
    UISearchTextField *_searchField;
    BOOL _compactTitleVisible;
    CADisplayLink *_rainbowLink;
    CFTimeInterval _rainbowLast;
    double _rainbowPhase;
}

- (instancetype)initWithSections:(NSArray<SGModSection *> *)sections {
    if (!(self = [super initWithTitle:@"taurus" intro:nil sections:sections footer:@"Contributor: @Pulse-Ice (EeveeImmersive)\nBug fixes: @darkit"])) return nil;
    _allSections = [sections copy];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _masthead = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 168)];
    _masthead.backgroundColor = SGPageBackground();
    _masthead.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _mastheadTitle = [UILabel new];
    _mastheadTitle.text = @"taurus";
    _mastheadTitle.font = [UIFont systemFontOfSize:36 weight:UIFontWeightBold];
    _mastheadTitle.textAlignment = NSTextAlignmentRight;
    [_mastheadTitle sizeToFit];
    _mastheadTitle.textColor = SGRainbowTextColor(_mastheadTitle.bounds.size.width, _mastheadTitle.bounds.size.height, 0);
    _mastheadByline = [UILabel new];
    _mastheadByline.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    _mastheadByline.textColor = [UIColor colorWithWhite:1 alpha:0.72];
    _mastheadByline.textAlignment = NSTextAlignmentRight;
    _searchField = [[UISearchTextField alloc] initWithFrame:CGRectZero];
    _searchField.placeholder = @"Search settings";
    _searchField.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _searchField.returnKeyType = UIReturnKeyDone;
    _searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _searchField.delegate = self;
    [_searchField addTarget:self action:@selector(searchChanged:) forControlEvents:UIControlEventEditingChanged];
    [_masthead addSubview:_mastheadTitle];
    [_masthead addSubview:_mastheadByline];
    [_masthead addSubview:_searchField];
    self.tableView.tableHeaderView = _masthead;

    _compactTitle = [UILabel new];
    _compactTitle.text = @"taurus";
    _compactTitle.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    [_compactTitle sizeToFit];
    _compactTitle.textColor = SGRainbowTextColor(_compactTitle.bounds.size.width, _compactTitle.bounds.size.height, 0);
    _compactTitle.alpha = 0;
    _compactTitle.isAccessibilityElement = YES;
    _compactTitle.accessibilityElementsHidden = YES;
    self.navigationItem.titleView = _compactTitle;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

static void collectSectionsFromPage(NSString *prefix, SGModPage *page, NSMutableArray<SGModSection *> *into, int depth) {
    if (![page isKindOfClass:SGModPage.class] || depth > 2) return;
    for (SGModSection *sec in page.sections) {
        NSString *secTitle = sec.title.length ? [NSString stringWithFormat:@"%@ › %@", prefix, sec.title] : prefix;
        [into addObject:SGSection(secTitle, sec.rows)];
        for (SGModRow *row in sec.rows) {
            if (row.page && depth < 2) {
                UIViewController *child = row.page();
                if ([child isKindOfClass:SGModPage.class]) {
                    collectSectionsFromPage([NSString stringWithFormat:@"%@ › %@", prefix, row.title], (SGModPage *)child, into, depth + 1);
                }
            }
        }
    }
}

- (NSArray<SGModSection *> *)indexedChildSections {
    if (_indexedChildSections) return _indexedChildSections;
    NSMutableArray<SGModSection *> *collected = [NSMutableArray array];
    for (SGModSection *sec in _allSections) {
        for (SGModRow *row in sec.rows) {
            if (!row.page || [row.title isEqualToString:@"All flags"]) continue;
            UIViewController *child = row.page();
            if ([child isKindOfClass:SGModPage.class]) {
                collectSectionsFromPage(row.title, (SGModPage *)child, collected, 1);
            }
        }
    }
    _indexedChildSections = [collected copy];
    return _indexedChildSections;
}

- (void)searchChanged:(UITextField *)field {
    NSString *query = [field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!query.length) {
        [self setSections:_allSections];
        return;
    }
    NSMutableArray<SGModSection *> *results = [NSMutableArray array];
    NSMutableArray<SGModRow *> *rootMatches = [NSMutableArray array];
    for (SGModSection *sec in _allSections) {
        for (SGModRow *row in sec.rows) {
            if ([row.title localizedCaseInsensitiveContainsString:query]
                || (row.subtitle && [row.subtitle localizedCaseInsensitiveContainsString:query])) {
                [rootMatches addObject:row];
            }
        }
    }
    if (rootMatches.count) [results addObject:SGSection(@"Pages", rootMatches)];
    for (SGModSection *sec in [self indexedChildSections]) {
        NSMutableArray<SGModRow *> *matchingRows = [NSMutableArray array];
        for (SGModRow *row in sec.rows) {
            if ([row.title localizedCaseInsensitiveContainsString:query]
                || (row.subtitle && [row.subtitle localizedCaseInsensitiveContainsString:query])
                || (sec.title && [sec.title localizedCaseInsensitiveContainsString:query])) {
                [matchingRows addObject:row];
            }
        }
        if (matchingRows.count) [results addObject:SGSection(sec.title, matchingRows)];
    }
    [self setSections:results];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    NSArray<NSString *> *bylines = @[
        @"by natasha, samj, and arnaupq.", @"by natasha, arnaupq, and samj.",
        @"by samj, natasha, and arnaupq.", @"by samj, arnaupq, and natasha.",
        @"by arnaupq, natasha, and samj.", @"by arnaupq, samj, and natasha.",
    ];
    _mastheadByline.text = bylines[arc4random_uniform((uint32_t)bylines.count)];
    [self startRainbow];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self stopRainbow];
}

- (void)startRainbow {
    if (_rainbowLink) return;
    _rainbowLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(rainbowTick:)];
    _rainbowLink.preferredFrameRateRange = CAFrameRateRangeMake(24, 30, 30);
    [_rainbowLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)stopRainbow {
    [_rainbowLink invalidate];
    _rainbowLink = nil;
    _rainbowLast = 0;
}

- (void)rainbowTick:(CADisplayLink *)link {
    CFTimeInterval step = _rainbowLast > 0 ? MIN(link.timestamp - _rainbowLast, 0.1) : 0;
    _rainbowLast = link.timestamp;
    _rainbowPhase += step / kRainbowSpinSeconds;
    _rainbowPhase -= floor(_rainbowPhase);
    [self applyRainbow];
}

- (void)applyRainbow {
    CGSize compact = _compactTitle.bounds.size;
    if (_compactTitleVisible) {
        if (compact.width >= 1)
            _compactTitle.textColor = SGRainbowTextColor(compact.width, compact.height, _rainbowPhase);
        return;
    }
    CGSize title = _mastheadTitle.bounds.size;
    if (title.width >= 1)
        _mastheadTitle.textColor = SGRainbowTextColor(title.width, title.height, _rainbowPhase);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.tableView.bounds.size.width;
    if (width > 0) {
        BOOL sizeChanged = _masthead.bounds.size.width != width || _masthead.bounds.size.height != 168;
        _masthead.frame = CGRectMake(0, 0, width, 168);
        if (sizeChanged || self.tableView.tableHeaderView != _masthead) self.tableView.tableHeaderView = _masthead;
        _masthead.backgroundColor = UIColor.blackColor;
        _mastheadByline.textColor = UIColor.whiteColor;
        CGSize title = _mastheadTitle.bounds.size;
        _mastheadTitle.frame = CGRectMake(MAX(16, width - 16 - title.width), 24 + (48 - title.height) / 2, title.width, title.height);
        _mastheadByline.frame = CGRectMake(16, 72, MAX(0, width - 32), 24);
        _searchField.frame = CGRectMake(16, 110, MAX(0, width - 32), 38);
    }
    [self updateCompactTitleForScrollView:self.tableView];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [self updateCompactTitleForScrollView:scrollView];
}

- (void)updateCompactTitleForScrollView:(UIScrollView *)scrollView {
    CGFloat scrolled = scrollView.contentOffset.y + scrollView.adjustedContentInset.top;
    BOOL show = scrolled >= CGRectGetHeight(_masthead.bounds);
    if (show == _compactTitleVisible) return;
    _compactTitleVisible = show;
    if (show) {
        _compactTitle.accessibilityElementsHidden = NO;
        [UIView animateWithDuration:0.18 animations:^{ self->_compactTitle.alpha = 1; }];
    } else {
        _compactTitle.accessibilityElementsHidden = YES;
        [UIView animateWithDuration:0.18 animations:^{ self->_compactTitle.alpha = 0; }];
    }
}

@end

static UIViewController *miscSettingsPage(void) {
    SGModRow *hideSigning = SGHideRow(@"Hide the lock screen alert", @"Hide the notice that this build cannot be opened from the lock screen", SGKeyHideSigningWarning);
    SGModRow *hideDiscord = SGHideRow(@"Hide the Discord banner", @"Hide the row here that advertises the Discord server", SGKeyHideDiscordBanner);
    SGModSection *banners = SGSection(nil, @[
        SGWithSymbol(hideSigning, @"lock.slash"),
        SGWithSymbol(hideDiscord, @"bubble.left.and.bubble.right"),
    ]);
    return [[SGModPage alloc] initWithTitle:@"Misc" intro:SGRestartNote sections:@[banners] footer:nil];
}

static UIViewController *modSettingsPage(void) {
    // Opening the page is the only thing that asks; the cache keeps it to once every six hours.
    SGCheckForUpdate();
    NSMutableArray<SGModSection *> *sections = [NSMutableArray array];
    SGModRow *signing = SGSigningWarningRow();
    if (signing) signing.visible = ^BOOL { return !SGFlag(SGKeyHideSigningWarning, NO); };
    NSMutableArray<SGModRow *> *topRows = [NSMutableArray array];
    SGModRow *update = SGActionRow(@"Taurus update available", @"Tap to view the latest release", ^{
        NSString *url = SGUpdateNewestRelease().url;
        if (url.length) SGOpenURL(url);
    });
    update.symbol = @"arrow.down.circle.fill";
    update.color = SGGreen();
    update.visible = ^BOOL { return SGUpdateVersion() != nil; };
    update.refreshOn = SGUpdateCheckedNotification;
    [topRows addObject:update];
    SGModRow *discord = SGLinkRow(@"Join the Discord", @"Release pings, help and previews", SGDiscordURL);
    discord.image = SGDiscordIcon();
    discord.color = SGDiscordColor();
    discord.visible = ^BOOL { return !SGFlag(SGKeyHideDiscordBanner, NO); };
    [topRows addObject:discord];
    if (signing) [topRows addObject:signing];
    [sections addObject:SGSection(nil, topRows)];
    SGModRow *mod = pageRow(@"Mod", @"info.circle", ^UIViewController *{ return SGAboutPage(); });
    mod.value = ^NSString *{ return @(SG_VERSION); };
    // The audio effects work on the sound, so both looks have them, with what they are doing beside the chevron.
    SGModRow *audioEffects = pageRow(@"Audio effects", @"slider.vertical.3", ^UIViewController *{ return SGDSPSettingsPage(); });
    audioEffects.value = ^NSString *{ return SGDSPSummary(); };
    SGModRow *downloads = pageRow(@"Downloads", @"arrow.down.circle", ^UIViewController *{ return SGDownloadsSettingsPage(); });
    downloads.value = ^NSString *{ return SGDownloadsRowSummary(); };
    downloads.refreshOn = SGDownloadsDidChangeNotification;
    SGModRow *ambient = pageRow(@"Ambient", @"cloud.rain", ^UIViewController *{ return SGAmbientSettingsPage(); });
    ambient.value = ^NSString *{ return SGAmbientSummary(); };
    ambient.refreshOn = SGAmbientDidChangeNotification;
    // Web Jam also lives under Premium, ads & privacy → Jam; the root row makes the browser queue findable.
    SGModRow *autoMix = pageRow(@"AutoMix", @"waveform.path", ^UIViewController *{ return SGAutoMixSettingsPage(); });
    autoMix.value = ^NSString *{ return SGFlag(SGKeyAutoMix, NO) ? SGAutoMixStatus() : @"Off"; };
    autoMix.refreshOn = SGAutoMixStatusDidChangeNotification;
    SGModRow *webJam = pageRow(@"Web Jam", @"globe", ^UIViewController *{ return SGWebJamPage(); });
    webJam.value = ^NSString *{ return SGWebJamStatus(); };
    webJam.refreshOn = SGWebJamDidChangeNotification;
    NSMutableArray<SGModRow *> *parts = [NSMutableArray arrayWithArray:@[
        pageRow(@"Appearance", @"paintpalette", ^UIViewController *{ return SGAppearanceSettingsPage(); }),
        pageRow(@"Navbar", @"dock.rectangle", ^UIViewController *{ return SGNavbarPage(); }),
        pageRow(@"Player", @"play.circle", ^UIViewController *{ return SGPlayerSettingsPage(); }),
        pageRow(@"Lyrics", @"quote.bubble", ^UIViewController *{ return SGLyricsSettingsPage(); }),
        downloads,
        pageRow(@"Your files", @"folder", ^UIViewController *{ return SGLocalFilesSettingsPage(); }),
        pageRow(@"Lock Screen", @"lock.iphone", ^UIViewController *{ return SGLockScreenSettingsPage(); }),
        audioEffects,
        ambient,
        autoMix,
        webJam,
        pageRow(@"Vibrations", @"iphone.radiowaves.left.and.right", ^UIViewController *{ return SGVibrationsSettingsPage(); }),
    ]];
    if (@available(iOS 17.0, *)) {
        SGModRow *liveActivity = pageRow(@"Live Activity", @"platter.filled.top.iphone", ^UIViewController *{ return SGLiveActivitySettingsPage(); });
        liveActivity.value = ^NSString *{ return SGLiveActivitySummary(); };
        [parts addObject:liveActivity];
    }
    [parts addObjectsFromArray:@[
        pageRow(@"AirPods gestures", @"airpods.pro", ^UIViewController *{ return SGHeadGesturesSettingsPage(); }),
        pageRow(@"Listening stats", @"chart.bar", ^UIViewController *{ return SGListeningStatsPage(); }),
    ]];
    if (SGRedesignedUIStored()) {
        [parts addObject:pageRow(@"Home", @"house", ^UIViewController *{ return SGRHomeSettingsPage(); })];
        [parts addObject:pageRow(@"Search", @"magnifyingglass", ^UIViewController *{ return SGRSearchSettingsPage(); })];
        [parts addObject:pageRow(@"Library", @"books.vertical", ^UIViewController *{ return SGRLibrarySettingsPage(); })];
        [parts addObject:pageRow(@"Playlists", @"music.note.list", ^UIViewController *{ return SGRPlaylistSettingsPage(); })];
        [parts addObject:pageRow(@"Albums", @"square.stack", ^UIViewController *{ return SGRAlbumSettingsPage(); })];
        [parts addObject:pageRow(@"Artists", @"person.2", ^UIViewController *{ return SGRArtistSettingsPage(); })];
    }
    else [parts addObject:pageRow(@"Home & Library", @"house", ^UIViewController *{ return SGHomeSettingsPage(); })];
    [parts addObject:pageRow(@"Misc", @"ellipsis.circle", ^UIViewController *{ return miscSettingsPage(); })];
    // Sing's microphone is the redesigned player's, so Karaoke is the redesign's; its row follows a download.
    if (SGRedesignedUIStored()) {
        SGModRow *karaoke = pageRow(@"Karaoke", @"music.mic", ^UIViewController *{ return SGRKaraokeSettingsPage(); });
        karaoke.value = ^NSString *{ return SGRKaraokeSummary(); };
        karaoke.refreshOn = SGSingModelDidChangeNotification;
        [sections addObject:SGSection(nil, @[karaoke])];
    }
    [sections addObjectsFromArray:@[
        SGSection(nil, parts),
        SGSection(nil, @[
            pageRow(@"Premium, ads & privacy", @"crown", ^UIViewController *{ return SGAdsSettingsPage(); }),
            pageRow(@"Labs", @"testtube.2", ^UIViewController *{ return SGLabsPage(); }),
        ]),
        SGSection(nil, @[
            pageRow(@"All flags", @"flag", ^UIViewController *{ return SGAllFlagsPage(); }),
            mod,
        ]),
    ]];
    return [[SGTaurusSettingsPage alloc] initWithSections:sections];
}

static UINavigationController *navigationIn(UIViewController *page) {
    if ([page isKindOfClass:UINavigationController.class]) return (UINavigationController *)page;
    for (UIViewController *child in page.childViewControllers) {
        UINavigationController *found = navigationIn(child);
        if (found) return found;
    }
    return nil;
}

// The tab bar's controller holds no stack itself; the selected tab's sits among its parent's children.
void SGOpenModSettings(UIView *source) {
    UIViewController *owner = nil;
    for (UIResponder *r = source; r && !owner; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) owner = (UIViewController *)r;
    }
    UINavigationController *nav = nil;
    for (UIViewController *page = owner; page && !nav; page = page.parentViewController) nav = navigationIn(page);
    SGShowPage(nav.topViewController ?: SGTopController(), modSettingsPage());
}

static UIColor *planBadgeColor(void) {
    if (!SGRedesignedUI()) return SGGreen();
    NSInteger rgb = SGInt(@"spotifyglass.redesign.accent", 0x37F200);
    if (rgb < 0 || rgb > 0xFFFFFF) return SGGreen();
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0 alpha:1];
}

static __weak UIView *sg_drawerRoot;
static char kPlanBadgeLabelKey;

static NSString *sidebarBadgeText(void) {
    NSString *text = [NSUserDefaults.standardUserDefaults stringForKey:SGKeySidebarBadgeText];
    return text.length ? text : @"Individual";
}

static BOOL isSidebarBadgeText(NSString *text) {
    return [text isEqualToString:@"Spotify Free"] || [text isEqualToString:@"Taurine"]
        || [text isEqualToString:@"Taurus"] || [text isEqualToString:@"Individual"]
        || [text isEqualToString:sidebarBadgeText()];
}

static BOOL isDrawerBadgeLabel(UILabel *label) {
    for (UIView *view = label; view; view = view.superview) {
        if (view == sg_drawerRoot ||
            [NSStringFromClass(view.class) containsString:@"SideDrawer"]) return YES;
    }
    return NO;
}

static BOOL isPlanBadgeLabel(UILabel *label) {
    return objc_getAssociatedObject(label, &kPlanBadgeLabelKey) != nil || isSidebarBadgeText(label.text);
}

// Tapping the plan badge opens the Individual benefits page instead of Spotify's plan page.
@interface SGBadgeTap : NSObject
+ (void)tapped:(UITapGestureRecognizer *)gesture;
+ (void)openFrom:(UIView *)view;
@end

@implementation SGBadgeTap
+ (void)tapped:(UITapGestureRecognizer *)gesture {
    [self openFrom:gesture.view];
}
+ (void)openFrom:(UIView *)view {
    // A tap can arrive both as the label's gesture and as the cell's selection; open once.
    static CFTimeInterval lastOpen;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - lastOpen < 1.0) return;
    lastOpen = now;
    UIViewController *owner = nil;
    for (UIResponder *r = view; r && !owner; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) owner = (UIViewController *)r;
    }
    if (!owner) owner = SGTopController();
    UIViewController *presenting = owner.presentingViewController;
    if (presenting) {
        [presenting dismissViewControllerAnimated:YES completion:^{
            SGShowPage(navigationIn(presenting).topViewController ?: presenting, SGIndividualBenefitsPage());
        }];
        return;
    }
    SGShowPage(owner, SGIndividualBenefitsPage());
}
@end

static char kBadgeTapKey;

static void stylePlanBadgeLabel(UILabel *label) {
    UIColor *color = planBadgeColor();
    CGFloat red = 0, green = 0, blue = 0, alpha = 0;
    [color getRed:&red green:&green blue:&blue alpha:&alpha];
    NSString *text = sidebarBadgeText();
    if (![label.text isEqualToString:text]) label.text = text;
    label.textColor = (0.2126 * red + 0.7152 * green + 0.0722 * blue) > 0.55 ? UIColor.blackColor : UIColor.whiteColor;
    label.backgroundColor = color;
    label.layer.backgroundColor = color.CGColor;
    label.layer.cornerRadius = MIN(8, CGRectGetHeight(label.bounds) / 2);
    label.clipsToBounds = YES;
    objc_setAssociatedObject(label, &kPlanBadgeLabelKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!objc_getAssociatedObject(label, &kBadgeTapKey)) {
        label.userInteractionEnabled = YES;
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:SGBadgeTap.class action:@selector(tapped:)];
        [label addGestureRecognizer:tap];
        objc_setAssociatedObject(label, &kBadgeTapKey, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGRect labelBounds = label.bounds;
    for (UIView *badge = label.superview; badge && badge != sg_drawerRoot; badge = badge.superview) {
        CGRect labelFrame = [label convertRect:labelBounds toView:badge];
        if (badge.bounds.size.width > CGRectGetWidth(labelFrame) + 80 ||
            badge.bounds.size.height > CGRectGetHeight(labelFrame) + 32) break;
        badge.backgroundColor = color;
        badge.layer.backgroundColor = color.CGColor;
        badge.layer.cornerRadius = MIN(8, CGRectGetHeight(badge.bounds) / 2);
        badge.layer.masksToBounds = YES;
        if (!objc_getAssociatedObject(badge, &kBadgeTapKey)) {
            badge.userInteractionEnabled = YES;
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:SGBadgeTap.class action:@selector(tapped:)];
            [badge addGestureRecognizer:tap];
            objc_setAssociatedObject(badge, &kBadgeTapKey, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void updatePlanBadge(UIView *root) {
    SGForEachView(root, ^(UIView *view) {
        if (![view isKindOfClass:UILabel.class]) return;
        UILabel *label = (UILabel *)view;
        if (!isPlanBadgeLabel(label)) return;
        stylePlanBadgeLabel(label);
    });
}

// The green "Premium" tag beside "Very high" on Settings > Media quality: hidden wherever it appears there.
static BOOL isInsideMediaQualityPage(UIResponder *responder) {
    for (UIResponder *r = responder; r; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class] &&
            [NSStringFromClass(r.class).lowercaseString containsString:@"mediaquality"]) return YES;
    }
    return NO;
}

static char kPremiumTagKey;

static void hidePremiumTag(UILabel *label) {
    if (objc_getAssociatedObject(label, &kPremiumTagKey)) return;
    objc_setAssociatedObject(label, &kPremiumTagKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    label.alpha = 0;
    label.userInteractionEnabled = NO;
    UIView *container = label.superview;
    if (container && [container isKindOfClass:UIStackView.class]) {
        for (UIView *sibling in container.subviews) {
            if (sibling != label && [sibling isKindOfClass:UIImageView.class]) sibling.alpha = 0;
        }
        container.alpha = 0;
    } else if (container) {
        for (UIView *sibling in container.subviews) {
            if (sibling != label && [sibling isKindOfClass:UIImageView.class]) sibling.alpha = 0;
        }
    }
}

static void unhidePremiumTagIfNeeded(UILabel *label) {
    if (!objc_getAssociatedObject(label, &kPremiumTagKey)) return;
    objc_setAssociatedObject(label, &kPremiumTagKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    label.alpha = 1;
    label.userInteractionEnabled = YES;
    UIView *container = label.superview;
    if (container) {
        container.alpha = 1;
        for (UIView *sibling in container.subviews) {
            if (sibling != label && [sibling isKindOfClass:UIImageView.class]) sibling.alpha = 1;
        }
    }
}

static BOOL isGreenText(UIColor *color) {
    if (!color) return NO;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) return NO;
    return a > 0.5 && g > 0.6 && g > r + 0.2 && g > b + 0.2;
}

static BOOL isPremiumTagText(NSString *text) {
    return [text.lowercaseString isEqualToString:@"premium"];
}

// Green as the attributed string paints it, not just the label's own color.
static BOOL attributedIsGreen(NSAttributedString *text) {
    if (!text.length) return NO;
    UIColor *color = [text attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL];
    return isGreenText(color);
}

static BOOL looksLikePremiumTag(UILabel *label) {
    if (!isPremiumTagText(label.text)) return NO;
    if (isInsideMediaQualityPage(label)) return YES;
    return isGreenText(label.textColor) || attributedIsGreen(label.attributedText);
}

static void hidePremiumTagsIn(UIView *root) {
    SGForEachView(root, ^(UIView *view) {
        if (![view isKindOfClass:UILabel.class]) return;
        UILabel *label = (UILabel *)view;
        if (looksLikePremiumTag(label)) hidePremiumTag(label);
    });
}

// Structural fallback: on a "Very high" row, hide the trailing Premium-tag cluster (logo + text),
// whatever class renders it. The checkmark is a lone small image and is left alone.
static BOOL isVeryHighText(NSString *text) {
    return [text.lowercaseString containsString:@"very high"];
}

static void hideVeryHighTag(UIView *cell) {
    __block UILabel *title = nil;
    SGForEachView(cell, ^(UIView *view) {
        if ([view isKindOfClass:UILabel.class] && isVeryHighText(((UILabel *)view).text)) title = (UILabel *)view;
    });
    if (!title) return;
    CGFloat threshold = cell.bounds.size.width * 0.55;
    for (UIView *sub in cell.subviews) {
        if (sub == title || CGRectGetMinX(sub.frame) < threshold) continue;
        // The Premium tag is a wide cluster (logo + text) or a premium-text label; the selected-row
        // checkmark is a lone small image and stays.
        __block BOOL hasPremiumText = NO;
        __block BOOL hasGreen = NO;
        SGForEachView(sub, ^(UIView *v) {
            if ([v isKindOfClass:UILabel.class]) {
                UILabel *l = (UILabel *)v;
                if (isPremiumTagText(l.text)) hasPremiumText = YES;
                if (isGreenText(l.textColor)) hasGreen = YES;
            }
            if ([v isKindOfClass:UIImageView.class] && isGreenText(((UIImageView *)v).tintColor)) hasGreen = YES;
        });
        BOOL isTag = hasPremiumText || (hasGreen && CGRectGetWidth(sub.frame) > 32);
        if (isTag) {
            sub.alpha = 0;
            sub.userInteractionEnabled = NO;
        }
    }
}

static BOOL isBadgePlanText(NSString *text) {
    return [text isEqualToString:@"Spotify Free"] || [text isEqualToString:@"Taurine"]
        || [text isEqualToString:@"Taurus"] || [text isEqualToString:@"Individual"];
}

static char kBadgeTextGuardKey;

%hook UILabel
- (void)setText:(NSString *)text {
    if (objc_getAssociatedObject(self, &kBadgeTextGuardKey)) {
        %orig;
        return;
    }
    if (isBadgePlanText(text) && isDrawerBadgeLabel(self)) {
        // Swap the text before it is ever drawn, so the badge never flashes "Spotify Free" first.
        objc_setAssociatedObject(self, &kBadgeTextGuardKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self setText:sidebarBadgeText()];
        objc_setAssociatedObject(self, &kBadgeTextGuardKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        stylePlanBadgeLabel(self);
        return;
    }
    %orig;
    if (isBadgePlanText(text) && isDrawerBadgeLabel(self)) {
        stylePlanBadgeLabel(self);
    } else if (isPremiumTagText(text)) {
        if (looksLikePremiumTag(self)) hidePremiumTag(self);
        else unhidePremiumTagIfNeeded(self);
    } else {
        unhidePremiumTagIfNeeded(self);
    }
}
- (void)setAttributedText:(NSAttributedString *)text {
    %orig;
    if (isPremiumTagText(text.string) && looksLikePremiumTag(self)) hidePremiumTag(self);
}
// The tag's green is often applied after its text: catch it when the color lands.
- (void)setTextColor:(UIColor *)color {
    %orig;
    if (looksLikePremiumTag(self)) hidePremiumTag(self);
}
// Style the badge the moment it joins the drawer's hierarchy, before its first draw.
- (void)didMoveToWindow {
    %orig;
    if (self.window && isPlanBadgeLabel(self) && isDrawerBadgeLabel(self)) stylePlanBadgeLabel(self);
}
%end

// Keep the drawer's plan badge current as Spotify rebuilds its view, and style it before first draw.
%hook _TtC23SideDrawer_ListPageImpl18ListViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    sg_drawerRoot = ((UIViewController *)self).view;
    updatePlanBadge(sg_drawerRoot);
}
- (void)viewDidLayoutSubviews {
    %orig;
    sg_drawerRoot = ((UIViewController *)self).view;
    updatePlanBadge(sg_drawerRoot);
}
// Selecting the "Your plan" row where its badge sits opens the badge's page, not Spotify's plan page.
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    UICollectionViewCell *cell = [collectionView cellForItemAtIndexPath:indexPath];
    __block BOOL badge = NO;
    SGForEachView(cell, ^(UIView *view) {
        if (objc_getAssociatedObject(view, &kPlanBadgeLabelKey)) badge = YES;
        if ([view isKindOfClass:UILabel.class] && isSidebarBadgeText(((UILabel *)view).text)) badge = YES;
    });
    if (badge) {
        [SGBadgeTap openFrom:cell];
        return;
    }
    %orig;
}
%end

// The lists lay out after their controllers and again whenever their content changes.
%hook UICollectionView
- (void)layoutSubviews {
    %orig;
    if ([NSStringFromClass(self.class) containsString:@"SideDrawer"]) updatePlanBadge(self);
    // Catch the Media quality page's "Premium" tags even if their labels were filled before they joined the page.
    if (isInsideMediaQualityPage(self)) hidePremiumTagsIn(self);
}
%end

%hook UITableView
- (void)layoutSubviews {
    %orig;
    if (isInsideMediaQualityPage(self)) hidePremiumTagsIn(self);
}
%end

%hook UIScrollView
- (void)layoutSubviews {
    %orig;
    if (isInsideMediaQualityPage(self)) hidePremiumTagsIn(self);
}
%end

// "Very high" rows carry the Premium tag at their trailing edge, on the media quality page.
%hook UITableViewCell
- (void)layoutSubviews {
    %orig;
    hideVeryHighTag((UIView *)self);
}
%end

%hook UICollectionViewCell
- (void)layoutSubviews {
    %orig;
    hideVeryHighTag((UIView *)self);
}
%end

// Settings list rows (Media quality included) wrap their trailing tag in this view; a tag subview
// carries an accessibility label containing "Premium". Hide every such subview (and the logo image
// beside it) wherever the row lays out or joins the window.
static void hidePremiumTagInRow(UIView *row) {
    NSMutableArray<UIView *> *tagViews = [NSMutableArray array];
    SGForEachView(row, ^(UIView *view) {
        NSString *label = view.accessibilityLabel;
        if (label && [label.lowercaseString containsString:@"premium"]) [tagViews addObject:view];
    });
    if (!tagViews.count) return;
    // Hide each tag view and the whole cluster it sits in (the logo image beside the text).
    for (UIView *tag in tagViews) {
        UIView *cluster = tag.superview;
        if (cluster && cluster != row && [cluster isKindOfClass:UIStackView.class]) {
            cluster.alpha = 0;
            cluster.userInteractionEnabled = NO;
        }
        tag.alpha = 0;
        tag.userInteractionEnabled = NO;
        for (UIView *sibling in tag.superview.subviews) {
            if ([sibling isKindOfClass:UIImageView.class]) sibling.alpha = 0;
        }
    }
}

static BOOL rowHasPremiumTag(UIView *row) {
    __block BOOL found = NO;
    SGForEachView(row, ^(UIView *view) {
        NSString *label = view.accessibilityLabel;
        if (label && [label.lowercaseString containsString:@"premium"]) found = YES;
    });
    return found;
}

%hook _TtC15Settings_ECMKit30ListRowInteractionListenerView
- (void)layoutSubviews {
    %orig;
    hidePremiumTagInRow((UIView *)self);
}
- (void)didMoveToWindow {
    %orig;
    if (((UIView *)self).window) hidePremiumTagInRow((UIView *)self);
}
// Tapping a row that carries the Premium tag (the "Very high" quality rows) does nothing.
- (void)performAction {
    if (rowHasPremiumTag((UIView *)self)) return;
    %orig;
}
%end

%ctor {
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:SGSidebarBadgeTextDidChangeNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) {
        if (sg_drawerRoot) updatePlanBadge(sg_drawerRoot);
    }];
    SGRequireClasses(@[@"_TtC23SideDrawer_ListPageImpl18ListViewController",
                       @"_TtC15Settings_ECMKit30ListRowInteractionListenerView"]);
    SGRegisterPages();
    SGCheckSigningOnce();
}
