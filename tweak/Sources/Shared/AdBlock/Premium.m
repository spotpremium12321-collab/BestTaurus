#import "Core/SGCore.h"
#import "AdBlock.h"
#import "Protobuf.h"
#import "Shared/Jam/Jam.h"

#pragma mark - account attributes

static BOOL downloadsCompanionPresent(void) {
    Class found = NSClassFromString(@"SAPTaurusBridge");
    SEL versionSelector = @selector(interfaceVersion);
    if (!found || ![found respondsToSelector:versionSelector]) return NO;
    NSInteger (*version)(id, SEL) = (NSInteger (*)(id, SEL))[found methodForSelector:versionSelector];
    return version(found, versionSelector) >= 1;
}

// A string goes in as string_value (4), a CFBoolean as bool_value (2), and an integer NSNumber as long_value (3).
static NSDictionary<NSString *, id> *forcedAttributes(BOOL includeOffline) {
    NSISO8601DateFormatter *iso = [NSISO8601DateFormatter new];
    iso.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
    NSString *yearOn = [iso stringFromDate:[NSCalendar.currentCalendar dateByAddingUnit:NSCalendarUnitYear value:1 toDate:NSDate.date options:0]];
    NSMutableDictionary *attributes = [@{
        @"ads": @NO,
        @"ab-ad-player-targeting": @"0",
        @"allow-advertising-id-transmission": @NO,
        @"restrict-advertising-id-transmission": @YES,
        @"can_use_superbird": @YES,
        @"enable-crossfade-product-state": @"1",
        @"enable-gapless-product-state": @"1",
        @"catalogue": @"premium",
        @"financial-product": @"pr:premium,tc:0",
        @"is-eligible-premium-unboxing": @YES,
        @"name": @"Spotify Premium",
        @"nft-disabled": @"1",
        @"on-demand": @YES,
        @"payments-initial-campaign": @"default",
        @"player-license": @"premium",
        @"player-license-v2": @"premium",
        @"product-expiry": yearOn,
        @"shuffle-eligible": @YES,
        @"streaming-rules": @"",
        @"subscription-enddate": yearOn,
        @"type": @"premium",
        @"unrestricted": @YES,
        @"high-bitrate": @YES,
        @"loudness-levels": @"1:-5.0,0.0,3.0:-2.0",
        @"pick-and-shuffle": @NO,
        @"mixing-tools": @"EDIT",
        @"jam-social-session": @"EXPANDED",
        @"jam-queue-commands-feedback": @"1",
        @"social-session": @YES,
        @"social-session-free-tier": @NO,
        @"your-library-tags": @YES,
        @"libspotify": @YES,
        @"mobile": @YES,
    } mutableCopy];
    if (includeOffline) {
        attributes[@"offline"] = @YES;
        attributes[@"can-use-offline"] = @YES;
        attributes[@"max-offline-tracks"] = @(10000);
        attributes[@"max-offline-downloads-per-device"] = @(10000);
    }
    if (SGJamUsesAccountIdentity()) [attributes removeObjectsForKeys:@[
        @"catalogue", @"financial-product", @"name", @"type", @"product-expiry", @"subscription-enddate", @"is-eligible-premium-unboxing",
    ]];
    return attributes;
}

// Attributes that would have the client validate the state against the server, or offer a trial.
static NSString *const strippedAttributes[] = {
    @"payment-state", @"last-premium-activation-date", @"on-demand-trial", @"on-demand-trial-in-progress",
    @"smart-shuffle", @"at-signal", @"feature-set-id-masked", @"strider-key", @"is-eligible-for-trial",
    @"is-eligible-for-upsell", @"upsell-state", @"ad-session-persistence", @"ad-formats-preroll-video",
};

static BOOL stripped(NSString *key) {
    if ([key hasPrefix:@"is-premium-eligible"]) return YES;
    for (size_t i = 0; i < sizeof(strippedAttributes) / sizeof(strippedAttributes[0]); i++) {
        if ([key isEqualToString:strippedAttributes[i]]) return YES;
    }
    return NO;
}

static SGPBField *attributeEntry(NSString *key, id value) {
    SGPBField *attribute;
    if ([value isKindOfClass:NSString.class]) {
        attribute = SGPBString(4, value);
    } else if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) {
        attribute = SGPBVarint(2, [value boolValue] ? 1 : 0);
    } else {
        attribute = SGPBVarint(3, (uint64_t)[value longLongValue]);
    }
    return SGPBBytes(1, SGPBSerialize(@[SGPBString(1, key), SGPBBytes(2, SGPBSerialize(@[attribute]))]));
}

static NSData *patchAttributes(NSData *response, BOOL includeOffline) {
    NSMutableArray<SGPBField *> *fields = SGPBParse(response);
    if (!fields) return nil;
    NSDictionary<NSString *, id> *forced = forcedAttributes(includeOffline);
    NSMutableArray<SGPBField *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (SGPBField *field in fields) {
        NSString *key = field.number == 1 && field.wire == 2 ? SGPBText(SGPBFirst(SGPBParse(field.payload), 1)) : nil;
        if (!key || (!forced[key] && !stripped(key))) {
            [out addObject:field];
            continue;
        }
        if (!forced[key]) continue;
        [seen addObject:key];
        [out addObject:attributeEntry(key, forced[key])];
    }
    for (NSString *key in forced) {
        if (![seen containsObject:key]) [out addObject:attributeEntry(key, forced[key])];
    }
    return SGPBSerialize(out);
}

#pragma mark - remote config

typedef NS_ENUM(NSInteger, SGRuleKind) { SGRuleRemove, SGRuleSet, SGRuleForce, SGRuleEnum };
// A NULL scope or name matches any. Set changes a value that is there, Force adds it when it is not.
typedef struct { const char *scope, *name; SGRuleKind kind; BOOL on; const char *text; } SGRule;

static const SGRule rules[] = {
    // The ios-feature-settings flags only draw the rows; the player core gates each on its own scope.
    {"ios-feature-settings", "crossfade_enabled", SGRuleForce, YES, NULL},
    {"ios-feature-settings", "automix_enabled", SGRuleForce, YES, NULL},
    {"core-playback-setup", "crossfade_enabled", SGRuleForce, YES, NULL},
    {"core-automix", "automix_enabled", SGRuleForce, YES, NULL},
    // The player core's own ad machinery. A Free account's config leaves these out, so the core runs its defaults; a
    // Premium account's sets both off (compared on 2026-10-09: the other core-ads values are the same for both).
    {"core-ads", "enable_state_fetch_system", SGRuleForce, NO, NULL},
    {"core-ad-detection", "use_ad_placements_beta", SGRuleForce, NO, NULL},
    // Both scopes on: the settings the player reads crossfade from, and the flag that says to read them. Forced off
    // before, which is a silent crossfade on a build that honours it (device report, 2026-11-10: Spotify's own
    // crossfade at 12 s did nothing with AutoMix off, and AutoMix's fallback is that same preference).
    {"ios-feature-settings", "use_playback_settings_crossfade", SGRuleForce, YES, NULL},
    {"playback-settings", "use_playback_settings_crossfade", SGRuleForce, YES, NULL},
    {"ios-feature-settings", "use_playback_settings_gapless", SGRuleForce, NO, NULL},
    {NULL, "enable_common_capping", SGRuleRemove, NO, NULL},
    {NULL, "enable_pns_common_capping", SGRuleRemove, NO, NULL},
    {NULL, "enable_pick_and_shuffle_common_capping", SGRuleRemove, NO, NULL},
    {NULL, "enable_pick_and_shuffle_dynamic_cap", SGRuleRemove, NO, NULL},
    {NULL, "pick_and_shuffle_timecap", SGRuleRemove, NO, NULL},
    {"ios-feature-queue", NULL, SGRuleRemove, NO, NULL},
    {NULL, "enable_free_on_demand_experiment", SGRuleRemove, NO, NULL},
    {NULL, "enable_free_on_demand_context_menu_experiment", SGRuleRemove, NO, NULL},
    {NULL, "enable_mft_plus_queue", SGRuleRemove, NO, NULL},
    {NULL, "enable_mft_plus_extended_queue", SGRuleRemove, NO, NULL},
    {NULL, "enable_playback_timeout_service", SGRuleSet, NO, NULL},
    {NULL, "enable_playback_timeout_error_ui", SGRuleSet, NO, NULL},
    {NULL, "playback_timeout_action", SGRuleEnum, NO, "Nothing"},
    {NULL, "is_remove_from_queue_enabled_for_mft_plus", SGRuleRemove, NO, NULL},
    {NULL, "is_reordering_for_mft_plus_allowed", SGRuleRemove, NO, NULL},
    {NULL, "ads", SGRuleSet, NO, NULL},
    {NULL, "ad_metadata", SGRuleRemove, NO, NULL},
    {NULL, "ad_slots", SGRuleRemove, NO, NULL},
    {NULL, "enable_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_audio_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_display_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_video_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_premium_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_upsell", SGRuleSet, NO, NULL},
    {NULL, "show_upsell", SGRuleSet, NO, NULL},
    {NULL, "show_premium_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_campaigns", SGRuleSet, NO, NULL},
    {NULL, "enable_promotions", SGRuleSet, NO, NULL},
    {NULL, "enable_search_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_search_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_search_banner_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_search_banner_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_search_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_search_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_search_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_home_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_home_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_home_banner_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_home_banner_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_home_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_home_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_home_upsell", SGRuleSet, NO, NULL},
    {"ios-feature-shuffletoggleupsell", "is_enabled_pt2", SGRuleForce, NO, NULL},
    {"ios-feature-shuffletoggleupsell", "linear_upsell_new_style_experiment_enabled", SGRuleForce, NO, NULL},
    {"ios-feature-shuffletoggleupsell", "play_modes_upsell_new_style_experiment_enabled", SGRuleForce, NO, NULL},
    {"ios-jam-freeusershuffleupsellsheetpage-impl", "free_user_shuffle_upsell_sheet_enabled", SGRuleForce, NO, NULL},
    {"ios-jam-freeuserskipupsellpage-impl", "free_user_skip_upsell_sheet_enabled", SGRuleForce, NO, NULL},
    {"ios-jam-freehostedjamsupsell-impl", "free_hosted_jams_upsell_enabled", SGRuleForce, NO, NULL},
    {"ios-jam-adsdisclaimersheetpage-impl", "ads_disclaimer_sheet_enabled", SGRuleForce, NO, NULL},
    {"ios-sociallistening-configuration-impl", "free_user_enabled_to_host_in_person_jam", SGRuleForce, YES, NULL},
    {"ios-sociallistening-configuration-impl", "is_nearby_jam_invite_deeplink_enabled", SGRuleForce, YES, NULL},
    {"ios-sociallistening-configuration-impl", "join_sheet_from_join_options_enabled", SGRuleForce, YES, NULL},
    {"ios-sociallistening-configuration-impl", "nearby_session_invitation_enabled", SGRuleForce, YES, NULL},
    {"ios-reinventfree-contextualupsellpremiumpromo-impl", "is_promo_cta_enabled", SGRuleForce, NO, NULL},
    {"ios-reinventfree-contextualupsellpremiumpromo-impl", "show_time_cap_upsell_with_premium_badge", SGRuleForce, NO, NULL},
    {"ios-reinventfree-controllerui-impl", "enable_video_time_cap_upsell", SGRuleForce, NO, NULL},
    {"ios-reinventfree-controllerui-impl", "enable_video_time_cap_upsell_on_search", SGRuleForce, NO, NULL},
    {"ios-reinventfree-timecappivot-impl", "music_video_upsell_enabled", SGRuleForce, NO, NULL},
    {"ios-settings-mediaqualitypageplugin-impl", "is_gbb_upsell_enabled", SGRuleForce, NO, NULL},
    {"ios-settings-mediaqualitypageplugin-impl", "should_show_pigeon_upsell", SGRuleForce, NO, NULL},
    {"ios-system-listeningparties", "preview_ended_upsell_enabled", SGRuleForce, NO, NULL},
    {NULL, "enable_now_playing_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_now_playing_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_now_playing_banner_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_now_playing_banner_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_now_playing_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_now_playing_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_now_playing_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_artist_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_artist_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_artist_banner_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_artist_banner_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_artist_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_artist_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_artist_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_playlist_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_playlist_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_playlist_banner_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_playlist_banner_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_playlist_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_playlist_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_playlist_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_album_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_album_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_album_banner_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_album_banner_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_album_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_album_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_album_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_library_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_library_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_library_banner_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_library_banner_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_library_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_library_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_library_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_audiobook_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_audiobook_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_audiobook_banner_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_audiobook_banner_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_audiobook_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_audiobook_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_audiobook_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_podcast_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_podcast_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_podcast_banner_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_podcast_banner_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_podcast_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_podcast_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_podcast_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_content", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_playlists", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_sessions", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_stories", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_videos", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_artist", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_artists", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_album", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_albums", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_track", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_tracks", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_show", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_shows", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_episode", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_episodes", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_audiobook", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_audiobooks", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_podcast", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_podcasts", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_search", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_search_results", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_search_banner", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_search_banners", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_home", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_home_banner", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_home_banners", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_now_playing", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_now_playing_banner", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_now_playing_banners", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_artist_banner", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_artist_banners", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_playlist_banner", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_playlist_banners", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_album_banner", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_album_banners", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_library_banner", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_library_banners", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_audiobook_banner", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_audiobook_banners", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_podcast_banner", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_podcast_banners", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_search_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_search_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_home_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_home_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_now_playing_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_now_playing_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_artist_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_artist_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_playlist_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_playlist_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_album_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_album_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_library_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_library_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_audiobook_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_audiobook_sponsored_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_podcast_sponsored_ad", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_podcast_sponsored_ads", SGRuleSet, NO, NULL},
    {"ios-ad-on-app-open", NULL, SGRuleRemove, NO, NULL},
    {"ios-feature-adonappopen", NULL, SGRuleRemove, NO, NULL},
    {"ios-feature-adonappopen", "enabled", SGRuleSet, NO, NULL},
    {"ios-feature-adonappopen", "background_refresh_frequency_seconds", SGRuleSet, NO, NULL},
    {NULL, "is_ad_on_app_open_enabled", SGRuleSet, NO, NULL},
    {NULL, "ad_on_app_open_enabled", SGRuleSet, NO, NULL},
    {NULL, "adonappopen_enabled", SGRuleSet, NO, NULL},
    {"marquee", NULL, SGRuleRemove, NO, NULL},
    {"ios-feature-marquee", NULL, SGRuleRemove, NO, NULL},
    {"leavebehindadsbase", NULL, SGRuleRemove, NO, NULL},
    {"ios-feature-leavebehindadsbase", NULL, SGRuleRemove, NO, NULL},
    {"ios-nowplaying-scroll-impl", "unified_leavebehind_npv_scroll_music_enabled", SGRuleForce, NO, NULL},
    {"ios-nowplaying-scroll-impl", "unified_leavebehind_npv_scroll_podcast_enabled", SGRuleForce, NO, NULL},
    {"ios-feature-embeddedplaylist", "use_unified_leavebehind_fetch", SGRuleForce, NO, NULL},
    {"ios-adsnowplaying-embeddednpv-impl", "foreground_enabled", SGRuleForce, NO, NULL},
    {"ios-adsnowplaying-embeddednpv-impl", "music_track_change_enabled", SGRuleForce, NO, NULL},
    {"ios-adsnowplaying-embeddednpv-impl", "enable_ads_on_podcast", SGRuleForce, NO, NULL},
    {"ios-feature-instreamads", NULL, SGRuleRemove, NO, NULL},
    {"ios-adsembedded-embeddedctaelements-impl", NULL, SGRuleRemove, NO, NULL},
    {"ios-adsnowplaying-embeddednpv-impl", NULL, SGRuleRemove, NO, NULL},
    {"ios-adsplatform-elementimpl", NULL, SGRuleRemove, NO, NULL},
    {"ios-system-adssponsoredcontext", NULL, SGRuleRemove, NO, NULL},
    {"ios-feature-adsbase", "enable_ads_connect_state_observer", SGRuleSet, NO, NULL},
    {"ios-feature-adsbase", "enable_minimal_preroll_management", SGRuleSet, NO, NULL},
    {"ios-feature-adsbase", "enable_swift_ads_base_movement_logger", SGRuleSet, NO, NULL},
    {"ios-feature-adsswift", NULL, SGRuleRemove, NO, NULL},
    {"ios-feature-adsnowplayingui", "embedded_npv_video_show_with_canvas", SGRuleForce, NO, NULL},
    {"ios-feature-adssponsoredcontext", "sponsored_context_mismatch_aderror_enabled", SGRuleSet, NO, NULL},
    {"ios-feature-adssponsoredcontext", "sponsored_playlist_v2_enabled", SGRuleSet, NO, NULL},
    {"ios-feature-adssponsoredcontextnpbattachment", "sponsored_npb_slot_fetch_enabled", SGRuleSet, NO, NULL},
    {"ios-feature-adsidentitytracking", NULL, SGRuleRemove, NO, NULL},
    {NULL, "enable_popups", SGRuleSet, NO, NULL},
    {NULL, "enable_leave_behind_ads_card_element", SGRuleSet, NO, NULL},
    {NULL, "music_npv_leavebehinds_enabled", SGRuleSet, NO, NULL},
    {NULL, "enable_ads_on_podcast", SGRuleSet, NO, NULL},
    {NULL, "enable_display_element", SGRuleSet, NO, NULL},
    {NULL, "enable_video_element", SGRuleSet, NO, NULL},
    {NULL, "is_promo_cta_enabled", SGRuleSet, NO, NULL},
    {NULL, "show_time_cap_upsell_with_premium_badge", SGRuleSet, NO, NULL},
    {NULL, "enable_video_time_cap_upsell", SGRuleSet, NO, NULL},
    {NULL, "enable_video_time_cap_upsell_on_search", SGRuleSet, NO, NULL},
    {NULL, "music_video_upsell_enabled", SGRuleSet, NO, NULL},
    {NULL, "is_gbb_upsell_enabled", SGRuleSet, NO, NULL},
    {NULL, "should_show_pigeon_upsell", SGRuleSet, NO, NULL},
    {NULL, "disable_suggested_tracks_upsell", SGRuleSet, YES, NULL},
    {NULL, "is_enabled_pt2", SGRuleSet, NO, NULL},
    {NULL, "show_skip_button_during_skippable_ads", SGRuleSet, YES, NULL},
    {NULL, "sponsored_playlist_v2_header_dismissible", SGRuleSet, YES, NULL},
    {NULL, "use_mock_sponsorship_endpoint", SGRuleSet, NO, NULL},
    {NULL, "enable_popup", SGRuleSet, NO, NULL},
    {NULL, "show_popups", SGRuleSet, NO, NULL},
    {NULL, "show_popup", SGRuleSet, NO, NULL},
    {NULL, "enable_interstitials", SGRuleSet, NO, NULL},
    {NULL, "enable_interstitial", SGRuleSet, NO, NULL},
    {NULL, "enable_overlays", SGRuleSet, NO, NULL},
    {NULL, "enable_overlay", SGRuleSet, NO, NULL},
    {NULL, "enable_promotions_on_home", SGRuleSet, NO, NULL},
    {NULL, "enable_promotions_on_search", SGRuleSet, NO, NULL},
    {NULL, "enable_search_page_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_home_page_ads", SGRuleSet, NO, NULL},
    {NULL, "enable_billboard", SGRuleSet, NO, NULL},
    {NULL, "enable_billboards", SGRuleSet, NO, NULL},
    {NULL, "enable_audio_ads_player", SGRuleSet, NO, NULL},
    {NULL, "enable_display_ads_player", SGRuleSet, NO, NULL},
    {NULL, "enable_video_ads_player", SGRuleSet, NO, NULL},
    {NULL, "enable_audio_ads_player_v2", SGRuleSet, NO, NULL},
    {NULL, "enable_display_ads_player_v2", SGRuleSet, NO, NULL},
    {NULL, "enable_video_ads_player_v2", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_search_results_v2", SGRuleSet, NO, NULL},
    {NULL, "enable_sponsored_home_results_v2", SGRuleSet, NO, NULL},
    {"ios-feature-search", "prompted_playlist_merchandizing_enabled", SGRuleSet, NO, NULL},
    {NULL, "should_nova_scroll_use_scrollsita", SGRuleRemove, NO, NULL},
};
static const size_t ruleCount = sizeof(rules) / sizeof(rules[0]);

static BOOL ruleMatches(const SGRule *rule, NSString *scope, NSString *name) {
    if (rule->scope && ![scope isEqualToString:@(rule->scope)]) return NO;
    return !rule->name || [name isEqualToString:@(rule->name)];
}

// A false BoolValue is an empty message, as protobuf writes it.
static NSData *boolValue(BOOL on) {
    return on ? SGPBSerialize(@[SGPBVarint(1, 1)]) : [NSData data];
}

static void setValue(NSMutableArray<SGPBField *> *value, SGPBField *replacement) {
    [value filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SGPBField *field, NSDictionary *bindings) {
        return field.number < 3 || field.number > 5;
    }]];
    [value addObject:replacement];
}

// The configuration as the server sent it, one "scope.name = value" a line, in Caches/spoti.pw/AdBlock/live-config.txt: what a
// Free account in this country is told, to set beside a Premium one when ads still play. Names and values only;
// replaced by each fetch.
static void keepLiveConfiguration(NSArray<SGPBField *> *fields) {
    NSMutableString *text = [NSMutableString string];
    for (SGPBField *field in fields) {
        NSArray<SGPBField *> *value = field.number == 3 && field.wire == 2 ? SGPBParse(field.payload) : nil;
        NSArray<SGPBField *> *parts = SGPBFirst(value, 1) ? SGPBParse(SGPBFirst(value, 1).payload) : nil;
        if (!parts) continue;
        NSString *shown = @"?";
        if (SGPBFirst(value, 3)) shown = SGPBFirst(SGPBParse(SGPBFirst(value, 3).payload), 1).varint ? @"true" : @"false";
        else if (SGPBFirst(value, 4)) shown = @(SGPBFirst(SGPBParse(SGPBFirst(value, 4).payload), 1).varint).stringValue;
        else if (SGPBFirst(value, 5)) shown = SGPBText(SGPBFirst(SGPBParse(SGPBFirst(value, 5).payload), 1)) ?: @"";
        [text appendFormat:@"%@.%@ = %@\n", SGPBText(SGPBFirst(parts, 1)) ?: @"", SGPBText(SGPBFirst(parts, 2)) ?: @"", shown];
    }
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *folder = [caches URLByAppendingPathComponent:@"spoti.pw/AdBlock" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToURL:[folder URLByAppendingPathComponent:@"live-config.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static NSData *patchConfiguration(NSData *configuration) {
    NSMutableArray<SGPBField *> *fields = SGPBParse(configuration);
    if (!fields) return nil;
    keepLiveConfiguration(fields);
    NSMutableArray<SGPBField *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *present = [NSMutableSet set];
    for (SGPBField *field in fields) {
        NSMutableArray<SGPBField *> *value = field.number == 3 && field.wire == 2 ? SGPBParse(field.payload) : nil;
        SGPBField *identifier = SGPBFirst(value, 1);
        NSArray<SGPBField *> *parts = identifier ? SGPBParse(identifier.payload) : nil;
        if (!parts) {
            [out addObject:field];
            continue;
        }
        NSString *scope = SGPBText(SGPBFirst(parts, 1)) ?: @"", *name = SGPBText(SGPBFirst(parts, 2)) ?: @"";
        BOOL removed = NO;
        for (size_t i = 0; i < ruleCount && !removed; i++) {
            if (!ruleMatches(&rules[i], scope, name)) continue;
            switch (rules[i].kind) {
                case SGRuleRemove: removed = YES; break;
                case SGRuleSet:
                    if (SGPBFirst(value, 3)) setValue(value, SGPBBytes(3, boolValue(rules[i].on)));
                    break;
                case SGRuleForce: setValue(value, SGPBBytes(3, boolValue(rules[i].on))); break;
                case SGRuleEnum: setValue(value, SGPBBytes(5, SGPBSerialize(@[SGPBString(1, @(rules[i].text))]))); break;
            }
        }
        if (removed) continue;
        [present addObject:[NSString stringWithFormat:@"%@.%@", scope, name]];
        field.payload = SGPBSerialize(value);
        [out addObject:field];
    }
    for (size_t i = 0; i < ruleCount; i++) {
        if (rules[i].kind != SGRuleForce || !rules[i].scope || !rules[i].name) continue;
        if ([present containsObject:[NSString stringWithFormat:@"%s.%s", rules[i].scope, rules[i].name]]) continue;
        NSData *identifier = SGPBSerialize(@[SGPBString(1, @(rules[i].scope)), SGPBString(2, @(rules[i].name))]);
        [out addObject:SGPBBytes(3, SGPBSerialize(@[SGPBBytes(1, identifier), SGPBBytes(3, boolValue(rules[i].on))]))];
    }
    return SGPBSerialize(out);
}

#pragma mark - the response

static NSData *patchUcs(NSData *ucs) {
    NSMutableArray<SGPBField *> *fields = SGPBParse(ucs);
    if (!fields) return nil;
    SGPBField *resolve = SGPBFirst(fields, 1);
    if (resolve.wire == 2) {
        NSData *edited = SGPBEdit(resolve.payload, @[@1], ^NSData *(NSData *configuration) {
            return patchConfiguration(configuration);
        });
        if (edited) resolve.payload = edited;
    }
    SGPBField *attributes = SGPBFirst(fields, 3);
    if (!attributes) [fields addObject:(attributes = SGPBBytes(3, nil))];
    if (attributes.wire == 2) attributes.payload = patchAttributes(attributes.payload, NO) ?: attributes.payload;
    return SGPBSerialize(fields);
}

NSData *SGPatchCustomize(NSData *body) {
    return SGPBEdit(body, @[@1], ^NSData *(NSData *ucs) { return patchUcs(ucs); });
}

NSData *SGPatchBootstrap(NSData *body) {
    return SGPBEdit(body, @[@2, @1, @1, @1], ^NSData *(NSData *ucs) { return patchUcs(ucs); });
}

#pragma mark - Spotify 9.2 product state

// On 9.2 the account attributes the core enforces arrive over HTTP at
// nebula/v1/configuration/attributes as an AccountAttributesResponse: a map of
// accountAttributes entries, the same shape patchAttributes already rewrites
// inside bootstrap/customize. Without this, the core reloads the Free
// attributes from its own cache and queue/on-demand stay Free even though the
// plan badge already reads Premium.
static BOOL hasAccountAttributes(NSData *body) {
    NSArray<SGPBField *> *fields = SGPBParse(body);
    for (SGPBField *field in fields) {
        if (field.number != 1 || field.wire != 2) continue;
        if (SGPBText(SGPBFirst(SGPBParse(field.payload), 1))) return YES;
    }
    return NO;
}

NSData *SGPatchAccountAttributes(NSData *body) {
    if (!hasAccountAttributes(body)) return nil;
    return patchAttributes(body, downloadsCompanionPresent());
}

// 9.2's remote configuration is a ResolveResponse wrapping the configuration
// patchConfiguration already rewrites, at field 1. It replaces the bootstrap
// and customize responses for feature flags, so it needs the same treatment.
static BOOL hasRemoteConfiguration(NSData *body) {
    SGPBField *configuration = SGPBFirst(SGPBParse(body), 1);
    if (!configuration || configuration.wire != 2) return NO;
    NSArray<SGPBField *> *inner = SGPBParse(configuration.payload);
    return SGPBFirst(inner, 3) != nil || SGPBFirst(inner, 1) != nil;
}

NSData *SGPatchRemoteConfiguration(NSData *body) {
    if (!hasRemoteConfiguration(body)) return nil;
    return SGPBEdit(body, @[@1], ^NSData *(NSData *configuration) { return patchConfiguration(configuration); });
}

NSString *SGPremiumProductStateValueForKey(NSString *key) {
    if (![key isKindOfClass:NSString.class] || !SGFlag(SGKeyFakePremium, YES)) return nil;
    static NSDictionary<NSString *, NSString *> *coreKeys;
    static NSDictionary<NSString *, NSString *> *identityKeys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        identityKeys = @{
            @"type": @"premium",
            @"catalogue": @"premium",
            @"product": @"premium",
            @"name": @"Spotify Premium",
            @"financial-product": @"pr:premium,tc:0",
        };
        coreKeys = @{
            @"player-license": @"premium",
            @"player-license-v2": @"premium",
            @"ads": @"0",
            @"ab-ad-player-targeting": @"0",
            @"allow-advertising-id-transmission": @"0",
            @"restrict-advertising-id-transmission": @"1",
            @"audio-ad-frequency": @"0",
            @"video-ad-frequency": @"0",
            @"ad-formats": @"",
            @"on-demand": @"1",
            @"unrestricted": @"1",
            @"shuffle-eligible": @"1",
            @"high-bitrate": @"1",
            @"streaming-rules": @"",
            @"previous-streaming-rules": @"",
            @"shuffle": @"0",
            @"shuffle-mode": @"0",
            @"pick-and-shuffle": @"0",
            @"forced_logout": @"",
            @"forced_logout_abroad_since": @"",
            @"force_logout": @"",
            @"logout_required": @"0",
            @"session_invalidated": @"0",
        };
    });
    if (!SGJamUsesAccountIdentity()) {
        NSString *identity = identityKeys[key];
        if (identity) return identity;
    }
    return coreKeys[key];
}

#pragma mark - plan badge, plan row, plan overview

// The badge's text: the same key and default as the sidebar badge setting (App/Pages.h), read here
// because Shared may not import App.
static NSString *planBadgeName(void) {
    NSString *text = [NSUserDefaults.standardUserDefaults stringForKey:@"spotifyglass.sidebarBadgeText"];
    return text.length ? text : @"Individual";
}

static NSString *const kPlanGreen = @"#1ED760";

// YourPremiumBadge: 1 name, 2 version, 3 colorCode. The drawer badge renders this from the network,
// so it says the plan name on the first frame — no free-plan text ever drawn, no flicker.
NSData *SGPatchPremiumBadge(NSData *body) {
    return SGPBSerialize(@[
        SGPBString(1, planBadgeName()),
        SGPBVarint(2, 2),
        SGPBString(3, kPlanGreen),
    ]);
}

// PremiumPlanRow: rewrite 3 planName, 4 colorCode, 18 planIdentifier; every other field as sent.
NSData *SGPatchPremiumPlanRow(NSData *body) {
    NSMutableArray<SGPBField *> *fields = SGPBParse(body);
    if (!fields) return nil;
    NSMutableArray<SGPBField *> *out = [NSMutableArray array];
    for (SGPBField *field in fields) {
        if (field.number == 3 || field.number == 4 || field.number == 18) continue;
        [out addObject:field];
    }
    NSString *name = planBadgeName();
    [out addObject:SGPBString(3, name)];
    [out addObject:SGPBString(4, kPlanGreen)];
    [out addObject:SGPBString(18, name)];
    return SGPBSerialize(out);
}

// One benefit of the plan overview's list: Feature 1 icon (1 = check), 2 description, 4 color.
static NSData *planFeature(NSString *description) {
    return SGPBSerialize(@[
        SGPBVarint(1, 1),
        SGPBString(2, description),
        SGPBString(4, kPlanGreen),
    ]);
}

// SpotifyPlan: 1 subscription, 2 notice, 3 actions. SubscriptionInfo: 1 planType, 2 planVariant,
// 3 planName, 4 planCategory, 5 colorCode, 20 features. Rewrites the subscription so the Your
// Premium page names the plan and lists its benefits; the notice and actions stay as sent.
NSData *SGPatchPlanOverview(NSData *body) {
    NSMutableArray<SGPBField *> *fields = SGPBParse(body);
    if (!fields) return nil;
    static NSString *const benefits[] = {
        @"Ad-free music listening",
        @"Download to listen offline",
        @"Play songs in any order",
        @"High audio quality",
        @"Listen with friends in real time",
        @"Organise listening queue",
    };
    NSString *name = planBadgeName();
    NSMutableArray<SGPBField *> *sub = [NSMutableArray array];
    [sub addObject:SGPBVarint(1, 2)];          // planType
    [sub addObject:SGPBVarint(2, 2)];          // planVariant: subscription
    [sub addObject:SGPBString(3, name)];       // planName
    [sub addObject:SGPBString(4, name)];       // planCategory
    [sub addObject:SGPBString(5, kPlanGreen)]; // colorCode
    for (size_t i = 0; i < sizeof(benefits) / sizeof(benefits[0]); i++)
        [sub addObject:SGPBBytes(20, planFeature(benefits[i]))];
    NSData *subscription = SGPBSerialize(sub);

    NSMutableArray<SGPBField *> *out = [NSMutableArray array];
    BOOL hasSubscription = NO;
    for (SGPBField *field in fields) {
        if (field.number == 1 && field.wire == 2) {
            if (!hasSubscription) {
                [out addObject:SGPBBytes(1, subscription)];
                hasSubscription = YES;
            }
            continue;
        }
        [out addObject:field];
    }
    if (!hasSubscription) [out addObject:SGPBBytes(1, subscription)];
    return SGPBSerialize(out);
}
