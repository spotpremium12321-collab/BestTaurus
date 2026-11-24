#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "Settings/SGPageStyle.h"
#import "Pages.h"
#import "Shared/AlphaIndex/AlphaIndex.h"
#import "Shared/ArtistBlock/ArtistBlock.h"
#import "Shared/Concerts/Concerts.h"
#import "Shared/Gestures/Gestures.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsMeanings/Meanings.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "Shared/Fonts/Fonts.h"
#import "Shared/ListeningStats/ListeningStats.h"
#import "Shared/Lossless/SGLossless.h"
#import "Shared/Navigation/KeyCommands.h"
#import "Shared/Player/PlayerSettings.h"
#import "Native/Appearance/Appearance.h"
#import "Native/Navbar/Navbar.h"
#import "Native/NowPlayingBar/NowPlayingBar.h"
#import "Native/Player/NowPlaying.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/LiveActivity/LiveActivity.h"
#import "Redesigned/Lyrics/LyricsText.h"
#import "Redesigned/Lyrics/LyricsLook.h"
#import "Redesigned/Home/Home.h"
#import "Redesigned/Navbar/Navbar.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Redesigned/Player/Player.h"
#import "Redesigned/Kit/SGRAccent.h"

NSString *const SGRedesignedUIInfo = @"Taurus's redesigned look, leaning towards Apple Music's style. It is not compatible with the legacy look's settings.\n\nThe legacy look gives you more freedom, yet still looks like Spotify.";
NSNotificationName const SGSidebarBadgeTextDidChangeNotification = @"spotifyglass.sidebarBadgeTextDidChange";

static NSString *sidebarBadgeText(void) {
    NSString *text = [NSUserDefaults.standardUserDefaults stringForKey:SGKeySidebarBadgeText];
    return text.length ? text : @"Individual";
}

static SGModRow *sidebarBadgeTextRow(void) {
    SGModRow *row = SGStatActionRow(@"Sidebar badge text", @"Change the text shown in Spotify's sidebar badge",
        ^NSString *{ return sidebarBadgeText(); }, ^{
            UIViewController *top = SGTopController();
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Sidebar badge text"
                message:@"Leave the field empty to use Taurus." preferredStyle:UIAlertControllerStyleAlert];
            [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
                field.text = sidebarBadgeText();
                field.clearButtonMode = UITextFieldViewModeWhileEditing;
                field.returnKeyType = UIReturnKeyDone;
            }];
            [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
            [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (text.length) [NSUserDefaults.standardUserDefaults setObject:text forKey:SGKeySidebarBadgeText];
                else [NSUserDefaults.standardUserDefaults removeObjectForKey:SGKeySidebarBadgeText];
                [NSNotificationCenter.defaultCenter postNotificationName:SGSidebarBadgeTextDidChangeNotification object:nil];
            }]];
            [top presentViewController:alert animated:YES completion:nil];
        });
    row.refreshOn = SGSidebarBadgeTextDidChangeNotification;
    return SGWithSymbol(row, @"tag");
}

void SGSetRedesignedUI(BOOL on) {
    SGSetEnabled(SGKeyRedesign, on);
}

static void offerRestart(BOOL on) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Restart Spotify"
        message:on ? @"The redesign takes over when Spotify starts again. Spotify closes now; open it again to see it." : @"Spotify's own look comes back when Spotify starts again. Spotify closes now; open it again to see it."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Later" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Restart now" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { SGRestartSpotify(); }]];
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

static SGModRow *unavailableRow(void) {
    SGModRow *row = SGStatActionRow(@"Redesigned UI", nil, ^NSString *{ return @"Needs iOS 26"; }, ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Redesigned UI"
            message:[NSString stringWithFormat:@"The redesign is built on Liquid Glass, which iOS 26 draws and no earlier version can. This phone runs iOS %@, so the mod gives you its legacy look instead: Spotify's own screens with everything else the mod adds on them.", UIDevice.currentDevice.systemVersion]
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [SGTopController() presentViewController:alert animated:YES completion:nil];
    });
    return SGWithSymbol(row, @"sparkles");
}

UIViewController *SGAppearanceSettingsPage(void) {
    NSMutableArray<SGModRow *> *rows = [NSMutableArray array];
    if (!SGRedesignAvailable()) {
        [rows addObject:unavailableRow()];
        [rows addObjectsFromArray:SGNativeAppearanceRows()];
    } else {
        SGModRow *redesign = SGOptionRow(@"Redesigned UI", nil, SGKeyRedesign);
        redesign.glows = YES;
        redesign.info = SGRedesignedUIInfo;
        redesign.changed = ^(BOOL on) {
            SGSetRedesignedUI(on);
            offerRestart(on);
        };
        [rows addObject:SGWithSymbol(redesign, @"sparkles")];
        if (SGRedesignedUIStored()) {
            [rows addObjectsFromArray:SGRAppearanceRows()];
            [rows addObject:SGRHomeStyleRow()];
            [rows addObject:SGRHomeTopPicksRow()];
        } else {
            [rows addObjectsFromArray:SGNativeAppearanceRows()];
        }
    }
    [rows addObjectsFromArray:SGAppFontRows()];
    [rows addObject:sidebarBadgeTextRow()];
    SGModSection *section = SGNotedSection(nil, rows, @"Some changes apply after you restart Spotify.");
    return [[SGModPage alloc] initWithTitle:@"Appearance" intro:nil sections:@[section] footer:nil];
}

UIViewController *SGNavbarPage(void) {
    return SGRedesignedUIStored() ? SGRNavbarSettingsPage() : SGNavbarSettingsPage();
}

// Pronunciation, translation, word sweeping and line meanings exist only in the redesign's lyrics.
UIViewController *SGLyricsSettingsPage(void) {
    BOOL redesigned = SGRedesignedUIStored();
    NSMutableArray<SGModRow *> *more = [NSMutableArray arrayWithObject:SGLockScreenLyricsRow()];
    if (!redesigned) [more insertObject:SGGlassLyricsRow() atIndex:0];
    NSMutableArray<SGModSection *> *sections = [NSMutableArray arrayWithObject:SGLyricsSourcesSection(redesigned)];
    if (redesigned) {
        SGModRow *landscape = SGSwitchRow(@"Landscape lyrics", @"Show lyrics beside the player controls", SGRKeyLandscapeLyrics);
        landscape.changed = ^(BOOL on) { SGRPlayerLyricsOrientationChanged(); };
        [sections addObject:SGSection(@"Display", @[landscape,
            SGLyricsWordTimingRow(), SGLyricsRomanisedRow(), SGLyricsPronunciationScriptRow(), SGRLyricsFuriganaRow(), SGLyricsDelayRow(),
            SGRLyricsTextSizesRow(), SGLyricsTranslationLanguageRow(), SGLyricsMeaningsRow(), SGLyricsMeaningMarkersRow()])];
        [sections addObject:SGSection(@"Translation", @[SGTranslateEverySongRow(), SGGeminiKeyRow(), SGSavedTranslationsRow()])];
    }
    [sections addObject:SGLyricsOfflineCacheSection()];
    [sections addObject:SGSection(nil, more)];
    // The redesign's page leads with a live preview of the lyrics, a glass pill to search the song it plays,
    // the presets and the sliders and font behind the Adjust button; every change applies to the app's lyrics at once.
    if (redesigned) return SGRLyricsSettingsPage(@"Lyrics", SGRestartNote, sections);
    return [[SGModPage alloc] initWithTitle:@"Lyrics" intro:SGRestartNote sections:sections footer:nil];
}

UIViewController *SGPlayerSettingsPage(void) {
    SGModRow *blocked = SGPageRow(@"Blocked artists", ^UIViewController *{ return SGArtistBlockSettingsPage(); });
    blocked.value = ^NSString *{
        return SGFlag(SGKeyArtistBlock, NO) ? @(SGBlockedArtists().count).stringValue : @"Off";
    };
    BOOL native = !SGRedesignedUIStored();

    // AirPods gestures has its own row on the Mod Settings root, so it is not repeated here.
    NSMutableArray<SGModSection *> *sections = [NSMutableArray arrayWithObject:SGSection(nil, @[
        SGWithSymbol(SGPageRow(@"Gestures", ^UIViewController *{ return SGGesturesSettingsPage(); }), @"hand.tap"),
        SGWithSymbol(blocked, @"person.crop.circle.badge.xmark"),
        SGWithSymbol(SGKeyboardShortcutsRow(), @"command"),
    ])];
    NSMutableArray<SGModRow *> *pages = [NSMutableArray array];
    if (native) {
        [pages addObject:SGWithSymbol(SGPageRow(@"Now playing bar", ^UIViewController *{ return SGNowPlayingBarSettingsPage(); }), @"rectangle.bottomthird.inset.filled")];
        [pages addObject:SGWithSymbol(SGPageRow(@"Queue & devices", ^UIViewController *{ return SGQueueSettingsPage(); }), @"text.line.first.and.arrowtriangle.forward")];
    } else {
        [pages addObject:SGWithSymbol(SGPageRow(@"Now playing", ^UIViewController *{ return SGRNowPlayingBarSettingsPage(); }), @"rectangle.bottomthird.inset.filled")];
    }
    [sections addObject:SGSection(nil, pages)];
    // Playlists and artist pages: the alphabet index works with either look, the concerts card is the redesign's.
    NSMutableArray<SGModRow *> *browsing = [NSMutableArray arrayWithObject:SGWithSymbol(SGAlphaIndexRow(), @"textformat.abc")];
    if (!native) {
        [browsing addObject:SGWithSymbol(SGSwitchRow(@"Upcoming concerts", @"Show an artist's tour dates under their name", SGKeyConcerts), @"ticket")];
    }
    [sections addObject:SGNotedSection(@"Browsing", browsing, @"Applies after you restart Spotify.")];
    [sections addObject:SGNotedSection(@"Lossless", @[
        SGOptionRow(@"Lossless files", @"Play matching FLAC or ALAC files instead of Spotify's stream", SGKeyLossless),
    ], @"Put matching files in Files › Spotify › Lossless. Applies after you restart Spotify.")];
    if (!native) return SGRPlayerSettingsPage(sections);
    if (native) [sections addObjectsFromArray:SGNativePlayerScreenSections()];
    return [[SGModPage alloc] initWithTitle:@"Player" intro:SGRestartNote sections:sections footer:nil];
}

#pragma mark - Individual benefits, the sidebar badge's tap target

// The Spotify mark, drawn: a green disc with its three arcs.
static UIImage *SGSpotifyMarkImage(void) {
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(28, 28)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        UIBezierPath *disc = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 28, 28)];
        [SGGreen() setFill];
        [disc fill];
        [UIColor.blackColor setStroke];
        CGFloat widths[3] = {12, 16, 20};
        for (NSInteger i = 0; i < 3; i++) {
            CGFloat w = widths[i], y = 9 + i * 5;
            UIBezierPath *arc = [UIBezierPath bezierPath];
            [arc moveToPoint:CGPointMake((28 - w) / 2, y)];
            [arc addQuadCurveToPoint:CGPointMake((28 + w) / 2, y) controlPoint:CGPointMake(14, y - 4)];
            arc.lineWidth = 2.4;
            arc.lineCapStyle = kCGLineCapRound;
            [arc stroke];
        }
    }];
}

@interface SGBenefitsPage : SGModPage
@end

@implementation SGBenefitsPage

- (void)viewDidLoad {
    [super viewDidLoad];
    CGFloat width = self.tableView.bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 320)];
    header.backgroundColor = SGPageBackground();
    header.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    UIImageView *mark = [[UIImageView alloc] initWithImage:SGSpotifyMarkImage()];
    mark.frame = CGRectMake(20, 26, 24, 24);
    UILabel *wordmark = [[UILabel alloc] initWithFrame:CGRectMake(52, 26, width - 72, 24)];
    wordmark.text = @"Premium";
    wordmark.textColor = UIColor.whiteColor;
    wordmark.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];

    UILabel *plan = [[UILabel alloc] initWithFrame:CGRectMake(20, 58, width - 40, 40)];
    plan.text = @"Individual";
    plan.textColor = SGGreen();
    plan.font = [UIFont systemFontOfSize:32 weight:UIFontWeightBold];

    // The promo banner between the plan name and the benefits, same card as the reference page.
    UIView *banner = [[UIView alloc] initWithFrame:CGRectMake(20, 108, width - 40, 92)];
    banner.backgroundColor = SGCardBackground();
    banner.layer.cornerRadius = 12;
    banner.layer.masksToBounds = YES;
    UILabel *promo = [[UILabel alloc] initWithFrame:CGRectMake(16, 0, banner.bounds.size.width - 32, banner.bounds.size.height)];
    promo.numberOfLines = 0;
    promo.text = @"Spotify Premium for 12 months only £30 for this week.";
    promo.textColor = UIColor.whiteColor;
    promo.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];
    promo.textAlignment = NSTextAlignmentCenter;
    [banner addSubview:promo];

    UILabel *snapshot = [[UILabel alloc] initWithFrame:CGRectMake(20, 216, width - 40, 28)];
    snapshot.text = @"Snapshot of your benefits";
    snapshot.textColor = UIColor.whiteColor;
    snapshot.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];

    [header addSubview:mark];
    [header addSubview:wordmark];
    [header addSubview:plan];
    [header addSubview:banner];
    [header addSubview:snapshot];
    self.tableView.tableHeaderView = header;

    UIButton *explore = [UIButton buttonWithType:UIButtonTypeSystem];
    [explore setTitle:@"Explore your benefits" forState:UIControlStateNormal];
    [explore setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    explore.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    explore.layer.borderWidth = 1;
    explore.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.45].CGColor;
    explore.layer.cornerRadius = 24;
    explore.frame = CGRectMake(20, 12, width - 40, 48);
    [explore addTarget:self action:@selector(exploreBenefits) forControlEvents:UIControlEventTouchUpInside];
    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 72)];
    footer.backgroundColor = SGPageBackground();
    [footer addSubview:explore];
    self.tableView.tableFooterView = footer;
}

- (void)exploreBenefits {
    SGOpenURL(@"https://www.spotify.com/premium/");
}

@end

UIViewController *SGIndividualBenefitsPage(void) {
    NSArray<NSString *> *benefits = @[
        @"Ad-free music listening",
        @"Download to listen offline",
        @"Play songs in any order",
        @"High audio quality",
        @"Listen with friends in real time",
        @"Organise listening queue",
    ];
    NSMutableArray<SGModRow *> *rows = [NSMutableArray arrayWithCapacity:benefits.count];
    for (NSString *benefit in benefits) {
        SGModRow *row = [SGModRow new];
        row.title = benefit;
        row.color = SGGreen();
        row.symbol = @"checkmark";
        [rows addObject:row];
    }
    return [[SGBenefitsPage alloc] initWithTitle:@"Your Premium" intro:nil sections:@[SGSection(nil, rows)] footer:nil];
}
