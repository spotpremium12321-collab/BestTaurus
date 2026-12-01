#import <CoreText/SFNTLayoutTypes.h>
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Shared/AudioEffects/AudioEffects.h"
#import "Shared/Haptics/Haptics.h"
#import "SpeedPitch.h"

static const CGFloat kRowHeight = 56, kSliderBlockHeight = 72, kFollowHeight = 44, kPanelBottom = 12;
static const CGFloat kSideMargin = 16, kGrid = 8;
static const NSTimeInterval kOpenDuration = 0.45;

static UIColor *primary(void) {
    return UIColor.whiteColor;
}

// White at the weight the sheet's own secondary text is, a step firmer with Increase Contrast.
static UIColor *secondary(void) {
    return [UIColor colorWithWhite:1 alpha:UIAccessibilityDarkerSystemColorsEnabled() ? 0.80 : 0.65];
}

// The system font at a text style's size, which stops growing past `largest` so the row still fits.
static UIFont *font(UIFontTextStyle style, UIFontWeight weight, UIContentSizeCategory largest) {
    UIContentSizeCategory current = UIApplication.sharedApplication.preferredContentSizeCategory;
    if (largest && UIContentSizeCategoryCompareToCategory(current, largest) == NSOrderedDescending) current = largest;
    UITraitCollection *traits = [UITraitCollection traitCollectionWithPreferredContentSizeCategory:current];
    CGFloat size = [UIFont preferredFontForTextStyle:style compatibleWithTraitCollection:traits].pointSize;
    return [UIFont systemFontOfSize:size weight:weight];
}

// Digits of one width, so a value does not shuffle as it counts.
static UIFont *monospacedDigits(UIFont *base) {
    if (!base) return nil;
    NSArray *features = @[@{UIFontFeatureTypeIdentifierKey: @(kNumberSpacingType), UIFontFeatureSelectorIdentifierKey: @(kMonospacedNumbersSelector)}];
    UIFontDescriptor *descriptor = [base.fontDescriptor fontDescriptorByAddingAttributes:@{UIFontDescriptorFeatureSettingsAttribute: features}];
    return [UIFont fontWithDescriptor:descriptor size:base.pointSize];
}

static void animateOpen(void (^animations)(void), void (^completion)(BOOL finished)) {
    if (UIAccessibilityIsReduceMotionEnabled()) {
        [UIView performWithoutAnimation:animations];
        if (completion) completion(YES);
        return;
    }
    [UIView animateWithDuration:kOpenDuration delay:0 usingSpringWithDamping:1 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:animations completion:completion];
}
static const float kMinSpeed = 0.5f, kMaxSpeed = 2, kSpeedStep = 0.05f;
static const float kMaxPitch = 12;
// Speed is applied at most this often while the slider moves.
static const NSTimeInterval kSpeedInterval = 0.05;

static BOOL sg_open;

#pragma mark - the block

NSNotificationName const SGSpeedPitchChangedNotification = @"SGSpeedPitchChangedNotification";

@interface SGSpeedPitchView : UIView
@property (nonatomic, weak) UITableView *table;
@property (nonatomic) BOOL inFooter;
// The sliders alone: no row, the panel at the top and always open.
@property (nonatomic) BOOL panelOnly;
@end

@implementation SGSpeedPitchView {
    UIControl *_row;
    UIImageView *_icon, *_chevron;
    UILabel *_title, *_summary;
    UIView *_panel;
    UILabel *_speedName, *_pitchName, *_followName, *_keepSongName, *_fadePauseName, *_reverbName;
    UIButton *_speedValue, *_pitchValue, *_reverbValue;
    UISlider *_speed, *_pitch, *_reverb;
    UISwitch *_follow, *_keepSong, *_fadePause;
    float _shownSpeed, _shownPitch, _shownReverb;
    NSTimeInterval _speedSentAt;
    BOOL _speedPending;
}

static UIImage *symbol(NSString *name, CGFloat size, UIImageSymbolWeight weight) {
    return [UIImage systemImageNamed:name withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:size weight:weight]];
}

// A glyph with its colour drawn in, so it never passes through a tint on its way to the screen.
static UIImage *paintedSymbol(NSString *name, CGFloat size, UIImageSymbolWeight weight, UIColor *color) {
    return [symbol(name, size, weight) imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal];
}

static UILabel *makeLabel(UIFont *font, UIColor *color) {
    UILabel *label = [UILabel new];
    label.font = font;
    label.textColor = color;
    label.adjustsFontForContentSizeCategory = NO;
    return label;
}

- (UIButton *)valueButton:(SEL)reset {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.titleLabel.font = monospacedDigits(font(UIFontTextStyleSubheadline, UIFontWeightSemibold, UIContentSizeCategoryExtraLarge));
    button.tintColor = primary();
    [button setTitleColor:primary() forState:UIControlStateNormal];
    [button setTitleColor:[primary() colorWithAlphaComponent:0.4] forState:UIControlStateHighlighted];
    [button setTitleColor:primary() forState:UIControlStateDisabled];
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    button.accessibilityHint = @"Resets it";
    [button addTarget:self action:reset forControlEvents:UIControlEventTouchUpInside];
    return button;
}

// A glyph centred in a box of one size, so both sliders' tracks start and end at the same x.
static UIImage *endImage(NSString *name, CGFloat size) {
    UIImage *glyph = paintedSymbol(name, size, UIImageSymbolWeightMedium, secondary());
    CGSize box = CGSizeMake(24, 24);
    return [[[UIGraphicsImageRenderer alloc] initWithSize:box] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [glyph drawAtPoint:CGPointMake((box.width - glyph.size.width) / 2, (box.height - glyph.size.height) / 2)];
    }];
}

- (UISlider *)slider:(float)min max:(float)max normal:(float)normal minImage:(NSString *)minImage maxImage:(NSString *)maxImage {
    UISlider *slider = [UISlider new];
    slider.minimumValue = min;
    slider.maximumValue = max;
    UIColor *track = [UIColor colorWithWhite:1 alpha:0.2];
    slider.minimumTrackTintColor = track;
    slider.maximumTrackTintColor = track;
    slider.minimumValueImage = endImage(minImage, 13);
    slider.maximumValueImage = endImage(maxImage, 17);
    UIView *tick = [UIView new];
    tick.backgroundColor = secondary();
    tick.layer.cornerRadius = 1;
    tick.userInteractionEnabled = NO;
    tick.tag = (NSInteger)(normal * 1000);
    [slider insertSubview:tick atIndex:0];
    [slider addTarget:self action:@selector(sliderMoved:) forControlEvents:UIControlEventValueChanged];
    [slider addTarget:self action:@selector(sliderReleased:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    return slider;
}

// The tick at the normal value's x on the track, found the way the thumb is placed.
static void placeTick(UISlider *slider) {
    UIView *tick = slider.subviews.firstObject;
    if (tick.subviews.count || tick.class != UIView.class) return;
    CGRect track = [slider trackRectForBounds:slider.bounds];
    float normal = tick.tag / 1000.0f;
    CGRect thumb = [slider thumbRectForBounds:slider.bounds trackRect:track value:normal];
    tick.frame = CGRectMake(roundf(CGRectGetMidX(thumb)) - 1, CGRectGetMidY(track) - 6, 2, 12);
    [slider sendSubviewToBack:tick];
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.clipsToBounds = YES;
    self.backgroundColor = UIColor.clearColor;
    self.tintColor = primary();

    _row = [UIControl new];
    [_row addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
    [_row addTarget:self action:@selector(rowHighlight) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [_row addTarget:self action:@selector(rowUnhighlight) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    _row.isAccessibilityElement = YES;
    _row.accessibilityTraits = UIAccessibilityTraitButton;
    [self addSubview:_row];

    _icon = [[UIImageView alloc] initWithImage:paintedSymbol(@"slider.horizontal.3", 20, UIImageSymbolWeightRegular, secondary())];
    _icon.contentMode = UIViewContentModeCenter;
    _title = makeLabel(font(UIFontTextStyleBody, UIFontWeightRegular, UIContentSizeCategoryExtraLarge), primary());
    _title.text = @"Speed, pitch and reverb";
    _summary = makeLabel(monospacedDigits(font(UIFontTextStyleSubheadline, UIFontWeightRegular, UIContentSizeCategoryExtraLarge)), secondary());
    _summary.textAlignment = NSTextAlignmentRight;
    _chevron = [[UIImageView alloc] initWithImage:paintedSymbol(@"chevron.down", 13, UIImageSymbolWeightSemibold, secondary())];
    _chevron.contentMode = UIViewContentModeCenter;
    for (UIView *view in @[_icon, _title, _summary, _chevron]) {
        view.userInteractionEnabled = NO;
        [_row addSubview:view];
    }

    _panel = [UIView new];
    [self addSubview:_panel];
    UIFont *nameFont = font(UIFontTextStyleSubheadline, UIFontWeightRegular, UIContentSizeCategoryExtraLarge);
    _speedName = makeLabel(nameFont, secondary());
    _speedName.text = @"Speed";
    _pitchName = makeLabel(nameFont, secondary());
    _pitchName.text = @"Pitch";
    _speedValue = [self valueButton:@selector(resetSpeed)];
    _pitchValue = [self valueButton:@selector(resetPitch)];
    _speed = [self slider:kMinSpeed max:kMaxSpeed normal:1 minImage:@"tortoise.fill" maxImage:@"hare.fill"];
    _speed.accessibilityLabel = @"Speed";
    _pitch = [self slider:-kMaxPitch max:kMaxPitch normal:0 minImage:@"arrow.down" maxImage:@"arrow.up"];
    _pitch.accessibilityLabel = @"Pitch";
    _reverbName = makeLabel(nameFont, secondary());
    _reverbName.text = @"Reverb";
    _reverbValue = [self valueButton:@selector(resetReverb)];
    _reverb = [self slider:0 max:100 normal:0 minImage:@"speaker.slash.fill" maxImage:@"speaker.wave.3.fill"];
    _reverb.accessibilityLabel = @"Reverb";
    _followName = makeLabel(nameFont, secondary());
    _followName.text = @"Pitch follows speed";
    _followName.adjustsFontSizeToFitWidth = YES;
    _followName.minimumScaleFactor = 0.8;
    _followName.isAccessibilityElement = NO;
    _follow = [UISwitch new];
    _follow.onTintColor = SGGreen();
    _follow.accessibilityLabel = @"Pitch follows speed";
    _follow.accessibilityHint = @"Faster plays higher, as a record does";
    [_follow addTarget:self action:@selector(followChanged) forControlEvents:UIControlEventValueChanged];
    _keepSongName = makeLabel(nameFont, secondary());
    _keepSongName.text = @"Keep for This Song";
    _keepSongName.adjustsFontSizeToFitWidth = YES;
    _keepSongName.minimumScaleFactor = 0.8;
    _keepSongName.isAccessibilityElement = NO;
    _keepSong = [UISwitch new];
    _keepSong.onTintColor = SGGreen();
    _keepSong.accessibilityLabel = @"Keep for This Song";
    [_keepSong addTarget:self action:@selector(keepSongChanged) forControlEvents:UIControlEventValueChanged];
    _fadePauseName = makeLabel(nameFont, secondary());
    _fadePauseName.text = @"Fade on pause";
    _fadePauseName.adjustsFontSizeToFitWidth = YES;
    _fadePauseName.minimumScaleFactor = 0.8;
    _fadePauseName.isAccessibilityElement = NO;
    _fadePause = [UISwitch new];
    _fadePause.onTintColor = SGGreen();
    _fadePause.accessibilityLabel = @"Fade on pause";
    [_fadePause addTarget:self action:@selector(fadePauseChanged) forControlEvents:UIControlEventValueChanged];
    for (UIView *view in @[_speedName, _speedValue, _speed, _followName, _follow, _keepSongName, _keepSong, _fadePauseName, _fadePause,
                           _pitchName, _pitchValue, _pitch, _reverbName, _reverbValue, _reverb]) [_panel addSubview:view];

    [self refresh];
    return self;
}

// The sliders' part: speed, the switches, and pitch unless it follows speed.
static CGFloat panelHeight(void) {
    return kSliderBlockHeight * 2 + kFollowHeight * 3 + (SGPlayerPitchFollowsSpeed() ? 0 : kSliderBlockHeight) + kPanelBottom;
}

+ (CGFloat)heightOpen:(BOOL)open {
    return kRowHeight + (open ? panelHeight() : 0);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width, side = kSideMargin;
    _row.frame = CGRectMake(0, 0, width, kRowHeight);
    _icon.frame = CGRectMake(side, (kRowHeight - 24) / 2, 24, 24);
    _chevron.frame = CGRectMake(width - side - 20, (kRowHeight - 20) / 2, 20, 20);
    CGFloat titleX = side + 24 + side;
    CGFloat titleWidth = MIN([_title sizeThatFits:CGSizeMake(CGFLOAT_MAX, kRowHeight)].width, CGRectGetMinX(_chevron.frame) - titleX - kGrid);
    _title.frame = CGRectMake(titleX, 0, titleWidth, kRowHeight);
    CGFloat summaryX = CGRectGetMaxX(_title.frame) + kGrid;
    _summary.frame = CGRectMake(summaryX, 0, MAX(0, CGRectGetMinX(_chevron.frame) - kGrid - summaryX), kRowHeight);

    _row.hidden = self.panelOnly;
    // Pitch stays laid out under the switch when it folds away, so it fades where it was rather than moving.
    _panel.frame = CGRectMake(0, self.panelOnly ? 0 : kRowHeight, width, kSliderBlockHeight * 3 + kFollowHeight * 3 + kPanelBottom);
    CGFloat y = 0;
    for (NSArray<UIView *> *line in @[@[_speedName, _speedValue, _speed], @[_followName, _follow], @[_keepSongName, _keepSong],
                                      @[_fadePauseName, _fadePause], @[_reverbName, _reverbValue, _reverb], @[_pitchName, _pitchValue, _pitch]]) {
        if (line.count == 2) {
            CGSize toggle = [_follow sizeThatFits:CGSizeZero];
            line[1].frame = CGRectMake(width - side - toggle.width, y + roundf((kFollowHeight - toggle.height) / 2), toggle.width, toggle.height);
            line[0].frame = CGRectMake(side, y, MAX(0, CGRectGetMinX(line[1].frame) - kGrid - side), kFollowHeight);
            y += kFollowHeight;
            continue;
        }
        line[0].frame = CGRectMake(side, y + 4, width / 2 - side, 24);
        line[1].frame = CGRectMake(width / 2, y + 4, width / 2 - side, 24);
        line[2].frame = CGRectMake(side, y + 30, width - 2 * side, 36);
        [line[2] layoutIfNeeded];
        placeTick((UISlider *)line[2]);
        y += kSliderBlockHeight;
    }
}

#pragma mark state

static float snappedSpeed(float value) {
    float speed = roundf(value / kSpeedStep) * kSpeedStep;
    return fabsf(speed - 1) < kSpeedStep * 0.6f ? 1 : speed;
}

static NSString *speedText(float speed) {
    return [NSString stringWithFormat:@"%.2f×", speed];
}

static NSString *pitchText(float pitch) {
    if (pitch == 0) return @"0";
    return [NSString stringWithFormat:@"%@%.0f", pitch > 0 ? @"+" : @"−", fabsf(pitch)];
}

static NSString *reverbText(float amount) {
    return [NSString stringWithFormat:@"%.0f%%", amount];
}

// The semitones a speed moves the pitch by while it follows, to a tenth (+3.9 at 1.25×, +12 at 2×).
static NSString *followedPitchText(float speed) {
    float semitones = roundf(12 * log2f(speed) * 10) / 10;
    if (semitones == 0) return nil;
    BOOL whole = semitones == roundf(semitones);
    return [NSString stringWithFormat:whole ? @"%@%.0f st" : @"%@%.1f st", semitones > 0 ? @"+" : @"−", fabsf(semitones)];
}

// What the row says beside its name: the speed, and the pitch where it is moved, set or followed.
static NSString *summaryText(float speed, BOOL speedShown, float pitch, BOOL follows, float reverb, BOOL reverbOn) {
    NSMutableArray<NSString *> *changed = [NSMutableArray array];
    if (speedShown && speed != 1) [changed addObject:speedText(speed)];
    NSString *moved = follows ? (speedShown ? followedPitchText(speed) : nil) : pitch != 0 ? [pitchText(pitch) stringByAppendingString:@" st"] : nil;
    if (moved) [changed addObject:moved];
    if (reverbOn) [changed addObject:reverbText(reverb)];
    return changed.count ? [changed componentsJoinedByString:@"  "] : nil;
}

// What the player and the pitch say now, onto the controls (not while a finger is on one).
- (void)refresh {
    BOOL speedAllowed = SGPlayerSpeedAllowed(), pitchAvailable = SGPlayerPitchAvailable();
    if (!_speed.tracking) _shownSpeed = snappedSpeed(SGPlayerSpeed());
    if (!_pitch.tracking) _shownPitch = SGPlayerPitch();
    if (!_reverb.tracking) _shownReverb = SGDSPNumber(SGKeyDSPReverbAmount);
    _speed.value = _shownSpeed;
    _pitch.value = _shownPitch;
    _reverb.value = _shownReverb;
    _speed.enabled = speedAllowed;
    _pitch.enabled = pitchAvailable;
    _speed.alpha = speedAllowed ? 1 : 0.4;
    // It only means anything where speed applies, so elsewhere it is off and cannot be turned on.
    _follow.on = SGPlayerPitchFollowsSpeed();
    _follow.enabled = speedAllowed;
    _followName.alpha = speedAllowed ? 1 : 0.4;
    _keepSong.on = SGPlayerKeepForCurrentSong();
    _fadePause.on = SGPlayerFadeOnPause();
    [self showValues];
}

- (void)showValues {
    BOOL speedAllowed = SGPlayerSpeedAllowed(), pitchAvailable = SGPlayerPitchAvailable();
    [UIView performWithoutAnimation:^{
        [_speedValue setTitle:speedAllowed ? speedText(_shownSpeed) : @"Unavailable here" forState:UIControlStateNormal];
        [_pitchValue setTitle:pitchAvailable ? [pitchText(_shownPitch) stringByAppendingString:_shownPitch ? @" st" : @""] : @"Unavailable" forState:UIControlStateNormal];
        [_reverbValue setTitle:reverbText(_shownReverb) forState:UIControlStateNormal];
        [_speedValue layoutIfNeeded];
        [_pitchValue layoutIfNeeded];
        [_reverbValue layoutIfNeeded];
    }];
    _speedValue.enabled = speedAllowed && _shownSpeed != 1;
    _pitchValue.enabled = pitchAvailable && _shownPitch != 0;
    _reverbValue.enabled = _shownReverb != 0;
    BOOL follows = SGPlayerPitchFollowsSpeed();
    NSString *followed = follows ? followedPitchText(_shownSpeed) : nil;
    _speed.accessibilityValue = !speedAllowed ? @"Unavailable" : followed ? [NSString stringWithFormat:@"%@, pitch %@", speedText(_shownSpeed), followed] : speedText(_shownSpeed);
    _pitch.accessibilityValue = _shownPitch == 0 ? @"Original pitch" : [NSString stringWithFormat:@"%.0f semitones %@", fabsf(_shownPitch), _shownPitch > 0 ? @"up" : @"down"];
    _reverb.accessibilityValue = reverbText(_shownReverb);

    NSString *summary = summaryText(_shownSpeed, YES, _shownPitch, follows, _shownReverb, SGDSPSwitch(SGKeyDSPReverb));
    _summary.text = sg_open ? nil : summary;
    _row.accessibilityLabel = summary ? [@"Speed, pitch and reverb, " stringByAppendingString:[summary stringByReplacingOccurrencesOfString:@"  " withString:@", "]] : @"Speed, pitch and reverb";
    _row.accessibilityValue = sg_open ? @"Expanded" : @"Collapsed";
    _chevron.transform = sg_open ? CGAffineTransformMakeRotation(M_PI) : CGAffineTransformIdentity;
    BOOL showsPanel = sg_open || self.panelOnly;
    _panel.alpha = showsPanel ? 1 : 0;
    _panel.accessibilityElementsHidden = !showsPanel;
    for (UIView *view in @[_pitchName, _pitchValue]) view.alpha = follows ? 0 : 1;
    _pitch.alpha = follows ? 0 : SGPlayerPitchAvailable() ? 1 : 0.4;
    for (UIView *view in @[_pitchName, _pitchValue, _pitch]) view.accessibilityElementsHidden = follows;
    [NSNotificationCenter.defaultCenter postNotificationName:SGSpeedPitchChangedNotification object:nil
                                                    userInfo:summary ? @{@"summary": summary} : nil];
}

#pragma mark actions

- (void)rowHighlight {
    _row.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
}

- (void)rowUnhighlight {
    [UIView animateWithDuration:0.2 animations:^{ _row.backgroundColor = UIColor.clearColor; }];
}

- (void)resize {
    UITableView *table = self.table;
    CGRect frame = self.frame;
    frame.size.height = [SGSpeedPitchView heightOpen:sg_open];
    BOOL inTable = table && !self.panelOnly;
    animateOpen(^{
        if (inTable) {
            [table beginUpdates];
            self.frame = frame;
            if (self.inFooter) table.tableFooterView = self;
            else table.tableHeaderView = self;
        }
        [self showValues];
        [self setNeedsLayout];
        [self layoutIfNeeded];
        if (inTable) [table endUpdates];
    }, ^(BOOL finished) {
        if (sg_open && inTable) [table scrollRectToVisible:[table convertRect:self.bounds fromView:self] animated:YES];
    });
    if (!inTable) return;
    [table invalidateIntrinsicContentSize];
    UIView *sheet = table.superview;
    for (int i = 0; sheet && i < 4; i++, sheet = sheet.superview) [sheet setNeedsLayout];
}

- (void)toggle {
    sg_open = !sg_open;
    if (sg_open) [self refresh];
    [self resize];
    UITableView *table = self.table;
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, sg_open ? _speed : nil);
    SGLog(@"speed and pitch: speed and pitch %@, table %.0f tall showing %.0f", sg_open ? @"opened" : @"closed", table.contentSize.height, table.bounds.size.height);
}

- (void)followChanged {
    SGSetPlayerPitchFollowsSpeed(_follow.on);
    _shownPitch = SGPlayerPitch();
    _pitch.value = _shownPitch;
    [self resize];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
    SGLog(@"speed and pitch: pitch %@ speed at %.2fx", SGPlayerPitchFollowsSpeed() ? @"follows" : @"no longer follows", _shownSpeed);
}

- (void)keepSongChanged {
    SGSetPlayerKeepForCurrentSong(_keepSong.on);
}

- (void)fadePauseChanged {
    SGSetPlayerFadeOnPause(_fadePause.on);
}

- (void)sendSpeed {
    _speedPending = NO;
    _speedSentAt = CACurrentMediaTime();
    SGSetPlayerSpeed(_shownSpeed);
}

- (void)sliderMoved:(UISlider *)slider {
    if (slider == _speed) {
        float speed = snappedSpeed(slider.value);
        if (speed == _shownSpeed) return;
        if (speed == 1 || _shownSpeed == 1) SGPlayFeedback(SGFeedbackDetent);
        _shownSpeed = speed;
        NSTimeInterval wait = kSpeedInterval - (CACurrentMediaTime() - _speedSentAt);
        if (wait <= 0) [self sendSpeed];
        else if (!_speedPending) {
            _speedPending = YES;
            __weak SGSpeedPitchView *weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                SGSpeedPitchView *view = weakSelf;
                if (view && view->_speedPending) [view sendSpeed];
            });
        }
    } else if (slider == _pitch) {
        float pitch = roundf(slider.value);
        if (pitch == _shownPitch) return;
        if (pitch == 0 || _shownPitch == 0) SGPlayFeedback(SGFeedbackDetent);
        _shownPitch = pitch;
        SGSetPlayerPitch(pitch);
    } else {
        float amount = roundf(slider.value);
        if (amount == _shownReverb) return;
        if (amount == 0 || _shownReverb == 0) SGPlayFeedback(SGFeedbackDetent);
        _shownReverb = amount;
        SGDSPSetReverbAmount(amount);
    }
    [self showValues];
}

- (void)sliderReleased:(UISlider *)slider {
    if (slider == _speed) {
        slider.value = _shownSpeed;
        if (_speedPending || snappedSpeed(SGPlayerSpeed()) != _shownSpeed) [self sendSpeed];
    } else if (slider == _pitch) {
        slider.value = _shownPitch;
    } else {
        slider.value = _shownReverb;
    }
    SGPlayerSaveSongSpeedPitchIfKept();
}

- (void)resetSpeed {
    _shownSpeed = 1;
    [self sendSpeed];
    [_speed setValue:1 animated:YES];
    [self showValues];
}

- (void)resetPitch {
    _shownPitch = 0;
    SGSetPlayerPitch(0);
    [_pitch setValue:0 animated:YES];
    [self showValues];
}

- (void)resetReverb {
    _shownReverb = 0;
    SGDSPSetReverbAmount(_shownReverb);
    [_reverb setValue:_shownReverb animated:YES];
    [self showValues];
}

@end

#pragma mark - the sliders for a menu of a look's own

CGFloat SGSpeedPitchPanelHeight(void) {
    return panelHeight();
}

UIView *SGSpeedPitchPanelMake(void) {
    SGSpeedPitchView *panel = [[SGSpeedPitchView alloc] initWithFrame:CGRectMake(0, 0, 320, SGSpeedPitchPanelHeight())];
    panel.panelOnly = YES;
    [panel refresh];
    return panel;
}

NSString *SGSpeedPitchSummary(void) {
    return summaryText(snappedSpeed(SGPlayerSpeed()), SGPlayerSpeedAllowed(), SGPlayerPitch(), SGPlayerPitchFollowsSpeed(),
                       SGDSPNumber(SGKeyDSPReverbAmount), SGDSPSwitch(SGKeyDSPReverb));
}
