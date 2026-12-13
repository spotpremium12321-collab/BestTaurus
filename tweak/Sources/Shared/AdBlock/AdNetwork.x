// Spotify's responses on their way in, through the URLSession delegates it reads them by:
// SPTDataLoaderService and HttpClientURLSession for the app's own requests, and
// SPTCoreURLSessionDataDelegate for the C++ core's, which fetch the ad config (ads/v2/config and
// ad-logic/state/config, device 2026-10-10). A request for an ad is answered
// empty. With Spoof Premium on, the bootstrap and customize bodies are rewritten by Premium.m
// before the client sees them, the endpoints the server would use to log the account out are
// answered as if they succeeded, and past the first thirty seconds the re-fetches that could bring
// the real state back are canceled before they leave. Feeds go through Feeds.m. Everything here is
// EeveeSpotify's, less its Ably hooks, which it does not turn on for 9.1 either.
#import "Core/SGCore.h"
#import "Core/SGURLSession.h"
#import "AdBlock.h"
#import "Shared/Jam/Jam.h"

static BOOL ads, premium;
static NSDate *started;
static NSObject *cacheLock;
static NSData *cachedCustomize;     // the last rewritten customize body, for a 304 and the re-fetches
static NSData *cachedNebula;        // the last rewritten nebula/v1/configuration/attributes body
static NSData *cachedRemoteConfig;  // the last rewritten remote-config-resolver/v3/configuration body
static char kBufferKey, kServedKey, kPassKey, kCoreAdKey;

typedef NS_ENUM(NSInteger, SGNet) { SGNetPass, SGNetBlock, SGNetPatch };

static NSTimeInterval elapsed(void) {
    return -started.timeIntervalSinceNow;
}

static BOOL has(NSString *text, NSString *needle) {
    return [text containsString:needle];
}

static BOOL isBootstrap(NSString *path) { return has(path, @"v1/bootstrap"); }
static BOOL isCustomize(NSString *path) { return has(path, @"v1/customize"); }

// Spotify 9.2 carries the enforced product state and feature flags here instead
// of (only) in bootstrap/customize. Both answer 304 with no body once cached,
// so their requests also go out without cache validators (unconditional below).
static BOOL isNebulaAttributes(NSString *path) { return has(path, @"nebula/v1/configuration/attributes"); }
static BOOL isRemoteConfiguration(NSString *path) { return has(path, @"remote-config-resolver/v3/configuration"); }

// The plan endpoints: the drawer's badge, its plan row and the Your Premium page's data, rewritten
// by Premium.m so the badge reads the plan name on the first frame.
static BOOL isPlanBadge(NSString *path) { return has(path, @"getyourpremiumbadge"); }
static BOOL isPlanRow(NSString *path) { return has(path, @"getpremiumplanrow"); }
static BOOL isPlanOverview(NSString *path) { return has(path, @"getplanoverview"); }
static BOOL isPlan(NSString *path) { return isPlanBadge(path) || isPlanRow(path) || isPlanOverview(path); }

// The feeds Home, Search and the page under the player are built from. casita/v1/feeds is the flat
// list of tab chips, not sections.
static BOOL isFeed(NSString *path) {
    if (has(path, @"/casita/v1/feeds")) return NO;
    return has(path, @"/browsita/") || has(path, @"/casita/") || has(path, @"/scrollsita/");
}

static BOOL isLogout(NSString *path) {
    return has(path, @"logout") || has(path, @"sign-out") || has(path, @"session/purge") || has(path, @"token/revoke")
        || has(path, @"auth/expire") || (has(path, @"melody") && has(path, @"check")) || has(path, @"product-state")
        || (has(path, @"license") && has(path, @"check")) || has(path, @"deletetoken");
}

static NSString *const adPaths[] = {
    @"/ads/", @"/ad-logic/", @"/dac/view/v1/", @"/ad-slot/", @"/ad-inventory/", @"/ad-on-app-open", @"/sponsored/",
    @"/promoted/", @"/upsell/", @"/premium-upsell", @"/upsell-banner", @"/upsell-card", @"/referrals/upsell",
    @"/campaign/", @"/billboard/", @"/banner/", @"/interstitial/", @"/overlay/", @"/popup/", @"/pop-up/",
    @"/search-ad/", @"/home-ad/", @"/marquee/", @"/leavebehind", @"/leave-behind", @"/display-ad/", @"/fullbleed/",
    @"/leaderboard/", @"/ad-card/", @"/sponsored-content/", @"/sponsored-ad/", @"/native-ad/", @"/sponsored-shelf/",
    @"/sponsored-row/", @"/ad-shelf/", @"/ad-row/", @"/sponsored-item/", @"/ad-item/", @"/merchandising/",
    @"/upgrade-component/", @"/marketing/", @"/home-ads/", @"/search-ads/",
};

// Esperanto service names use dot/underscore-separated identifiers as well as URL
// path segments. A word-boundary regex alone would not split underscores. Match
// whole ad/slot tokens after /esperanto/, never the "ad" inside load or metadata.
static BOOL isEsperantoAd(NSString *path) {
    NSRange marker = [path rangeOfString:@"/esperanto/"];
    if (marker.location == NSNotFound) return NO;
    static NSRegularExpression *tokens;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tokens = [NSRegularExpression regularExpressionWithPattern:@"(?:^|[/._-])(?:ads?|slots?)(?=$|[/._-])"
                                                          options:0 error:NULL];
    });
    NSString *route = [path substringFromIndex:NSMaxRange(marker)];
    return [tokens firstMatchInString:route options:0 range:NSMakeRange(0, route.length)] != nil;
}

static BOOL isAd(NSURL *url, NSString *path) {
    for (size_t i = 0; i < sizeof(adPaths) / sizeof(adPaths[0]); i++) {
        if (has(path, adPaths[i])) return YES;
    }
    if (isEsperantoAd(path)) return YES;
    NSString *host = url.host.lowercaseString ?: @"";
    return has(host, @"doubleclick") || has(host, @"googlesyndication") || [host hasPrefix:@"aet."]
        || [@[@"ad.spotify.com", @"ads.spotify.com", @"aet.spotify.com"] containsObject:host];
}

// The first thirty seconds are a fresh login's: signup/public and customize are part of it, and
// answering them broke first launch.
static BOOL isRefetch(NSString *path) {
    return has(path, @"signup/public") || has(path, @"select-ondemand-set") || has(path, @"trials-facade/start-trial")
        // Client messaging uses FetchMessage and FetchMessageForPreview as well as the older
        // FetchMessageList; these routes can deliver Premium win-back banners.
        || has(path, @"premium-marketing/upselloffer") || (has(path, @"pendragon") && has(path, @"fetchmessage"))
        || has(path, @"pushka-tokens") || has(path, @"apresolve") || has(path, @"pses/screenconfig");
}

static SGNet classify(NSURL *url) {
    NSString *path = url.path.lowercaseString ?: @"";
    if (premium && isLogout(path)) return SGNetBlock;
    if (ads && isAd(url, path)) return SGNetBlock;
    if (premium && elapsed() > 30 && isRefetch(path)) return SGNetBlock;
    if (premium && (isBootstrap(path) || isCustomize(path) || isNebulaAttributes(path) || isRemoteConfiguration(path))) return SGNetPatch;
    if (premium && isPlan(path)) return SGNetPatch;
    if (ads && isFeed(path)) return SGNetPatch;
    return SGNetPass;
}

static NSData *cached(void) {
    @synchronized (cacheLock) { return cachedCustomize; }
}

static NSData *cachedConfigFor(NSString *path) {
    @synchronized (cacheLock) {
        if (isCustomize(path)) return cachedCustomize;
        if (isNebulaAttributes(path)) return cachedNebula;
        if (isRemoteConfiguration(path)) return cachedRemoteConfig;
        return nil;
    }
}

static void storeCachedConfigFor(NSString *path, NSData *data) {
    @synchronized (cacheLock) {
        if (isCustomize(path)) cachedCustomize = data;
        else if (isNebulaAttributes(path)) cachedNebula = data;
        else if (isRemoteConfiguration(path)) cachedRemoteConfig = data;
    }
}

static NSData *json(NSString *text) {
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

// The body a blocked request is answered with: what its reader parses for, so that nothing is
// retried and no logout path taken.
static NSData *blockedReply(NSString *path) {
    if (has(path, @"signup/public")) return json(@"{\"status\":1,\"country\":\"US\",\"is_country_launched\":true}");
    if (has(path, @"trials-facade")) return json(@"{\"result\":\"NOT_ELIGIBLE\"}");
    if (has(path, @"premium-marketing") || has(path, @"pses/screenconfig")) return json(@"{}");
    if (isLogout(path) || has(path, @"apresolve")) return json(@"{\"status\":\"OK\"}");
    if (isCustomize(path) && cached()) return cached();
    return [NSData data];
}

static NSData *patched(NSURL *url, NSData *body) {
    NSString *path = url.path.lowercaseString ?: @"";
    if (isPlanBadge(path)) return SGPatchPremiumBadge(body);
    if (isPlanRow(path)) return SGPatchPremiumPlanRow(body);
    if (isPlanOverview(path)) return SGPatchPlanOverview(body);
    if (has(path, @"/scrollsita/")) return SGStripNowPlayingFeed(body);
    if (isFeed(path)) return SGStripFeed(body);
    SGAdBlockSawOne(@"Config rewrites");
    NSData *result = nil;
    if (isBootstrap(path)) result = SGPatchBootstrap(body);
    else if (isNebulaAttributes(path)) result = SGPatchAccountAttributes(body);
    else if (isRemoteConfiguration(path)) result = SGPatchRemoteConfiguration(body);
    else result = SGPatchCustomize(body);
    if (!result) {
        SGLog(@"could not rewrite %@, passed through", path);
        return nil;
    }
    storeCachedConfigFor(path, result);
    SGAdBlockCountOne(@"Config rewrites");
    SGLog(@"rewrote %@, %lu -> %lu bytes", path, (unsigned long)body.length, (unsigned long)result.length);
    return result;
}

#pragma mark - the delegate's three calls

// Data handed to the delegate by the mod goes through its hooked didReceiveData like Spotify's own,
// with the pass mark on the task so the hook lets it by.
static void deliver(id<NSURLSessionDataDelegate> delegate, NSURLSession *session, NSURLSessionTask *task, NSData *data) {
    objc_setAssociatedObject(task, &kPassKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [delegate URLSession:session dataTask:(NSURLSessionDataTask *)task didReceiveData:data];
    objc_setAssociatedObject(task, &kPassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// A config/customize the server says has not changed, answered with the rewritten one from last time.
static NSHTTPURLResponse *replayFor(NSURLSessionTask *task, NSURLResponse *response) {
    if (!premium || ![response isKindOfClass:NSHTTPURLResponse.class] || ((NSHTTPURLResponse *)response).statusCode != 304) return nil;
    NSURL *url = SGURLSessionTaskURL(task);
    NSString *path = url.path.lowercaseString ?: @"";
    if (!cachedConfigFor(path)) return nil;
    objc_setAssociatedObject(task, &kServedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:@"HTTP/2.0" headerFields:@{}];
}

// YES when the data is not the delegate's to see yet: dropped for a blocked request, kept back for
// one whose reply is rewritten when it finishes.
static BOOL holds(NSURLSessionTask *task, NSData *data) {
    if (objc_getAssociatedObject(task, &kPassKey)) return NO;
    switch (classify(SGURLSessionTaskURL(task))) {
        case SGNetBlock:
            return YES;
        case SGNetPatch: {
            NSMutableData *buffer = objc_getAssociatedObject(task, &kBufferKey);
            if (!buffer) objc_setAssociatedObject(task, &kBufferKey, (buffer = [NSMutableData data]), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [buffer appendData:data];
            return YES;
        }
        default:
            return NO;
    }
}

static void complete(id<NSURLSessionDataDelegate> delegate, NSURLSession *session, NSURLSessionTask *task, NSError *error, void (^finish)(NSError *)) {
    SGJamObserveError(task, error);
    NSURL *url = SGURLSessionTaskURL(task);
    NSString *path = url.path.lowercaseString ?: @"";
    NSMutableData *buffer = objc_getAssociatedObject(task, &kBufferKey);
    objc_setAssociatedObject(task, &kBufferKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (objc_getAssociatedObject(task, &kServedKey)) {
        finish(nil);
        return;
    }
    SGAdBlockSawOne(@"Requests");
    switch (classify(url)) {
        case SGNetBlock:
            SGAdBlockCountOne(@"Requests");
            SGLog(@"answered %@ empty", path);
            deliver(delegate, session, task, blockedReply(path));
            finish(nil);
            return;
        case SGNetPatch:
            if (error) {
                finish(error);
                return;
            }
            // Nothing to rewrite: a 304, or a body of no bytes. Replay the last rewritten copy when
            // available; never hand an empty body to nebula attributes or remote configuration, since
            // that clears the core's product state instead of letting it keep its own cache.
            if (!buffer) {
                NSData *replay = cachedConfigFor(path);
                if (replay) {
                    deliver(delegate, session, task, replay);
                    finish(nil);
                    return;
                }
                if (isNebulaAttributes(path) || isRemoteConfiguration(path)) {
                    SGLog(@"no body to rewrite for %@, left untouched", path);
                    finish(error);
                    return;
                }
                deliver(delegate, session, task, [NSData data]);
                finish(nil);
                return;
            }
            deliver(delegate, session, task, patched(url, buffer) ?: buffer);
            finish(nil);
            return;
        default:
            finish(error);
    }
}

%hook SPTDataLoaderService
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))handler {
    SGJamObserveResponse(task, response);
    NSHTTPURLResponse *replay = replayFor(task, response);
    %orig(session, task, replay ?: response, handler);
    if (replay) deliver((id)self, session, task, cachedConfigFor(SGURLSessionTaskURL(task).path.lowercaseString ?: @""));
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    SGJamObserveData(task, data);
    if (!holds(task, data)) %orig;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    complete((id)self, session, task, error, ^(NSError *passed) { %orig(session, task, passed); });
}
%end

%hook _TtC26Connectivity_HttpClientKit20HttpClientURLSession
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))handler {
    SGJamObserveResponse(task, response);
    NSHTTPURLResponse *replay = replayFor(task, response);
    %orig(session, task, replay ?: response, handler);
    if (replay) deliver((id)self, session, task, cachedConfigFor(SGURLSessionTaskURL(task).path.lowercaseString ?: @""));
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    SGJamObserveData(task, data);
    if (!holds(task, data)) %orig;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    complete((id)self, session, task, error, ^(NSError *passed) { %orig(session, task, passed); });
}
%end

// The C++ core's requests: most of Spotify's traffic, the access point lookup among it. Only its ad
// requests are touched. Each gets an empty 200 of the mod's own in place of the server's headers and
// body. Spoof Premium's rules stay off this path, and a failed request keeps its error.
%hook SPTCoreURLSessionDataDelegate
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))handler {
    SGJamObserveResponse(task, response);
    NSURL *url = SGURLSessionTaskURL(task);
    if (ads && isAd(url, url.path.lowercaseString ?: @"")) {
        objc_setAssociatedObject(task, &kCoreAdKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:@"HTTP/2.0" headerFields:@{}];
    }
    %orig(session, task, response, handler);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    SGJamObserveData(task, data);
    if (!objc_getAssociatedObject(task, &kCoreAdKey) || objc_getAssociatedObject(task, &kPassKey)) %orig;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (!error && objc_getAssociatedObject(task, &kCoreAdKey)) {
        SGAdBlockSawOne(@"Requests");
        SGAdBlockCountOne(@"Requests");
        SGLog(@"answered the core's %@ empty", SGURLSessionTaskURL(task).path);
        deliver((id)self, session, task, [NSData data]);
    }
    SGJamObserveError(task, error);
    %orig;
}
%end

#pragma mark - before a request leaves

// The re-fetches that could put the real product state back, or drop the push token, use sessions
// of their own that the delegate hooks do not see; they are canceled at the task. login5 and the
// Google token stay: blocking those was a crash loop.
%group Premium
%hook NSURLSessionTask
- (void)resume {
    NSURL *url = SGURLSessionTaskURL(self);
    NSString *host = url.host.lowercaseString ?: @"", *path = url.path.lowercaseString ?: @"";
    BOOL spotify = has(host, @"spotify") || has(host, @"spclient");
    if (spotify && elapsed() > 30 && (has(path, @"deletetoken") || has(path, @"signup/public") || has(path, @"pses/screenconfig")
                                      || has(host, @"apresolve"))) {
        SGAdBlockSawOne(@"Requests");
        SGAdBlockCountOne(@"Requests");
        SGLog(@"canceled %@%@ before it left", host, path);
        [self cancel];
        return;
    }
    %orig;
}
%end
%end

// The config comes back 304 with no body when the app holds a copy of it and asks whether that is still
// current, and a copy taken while Spoof Premium was off is the server's own: the mod then has nothing to
// rewrite, and the account stays free until the server changes the config (device 2026-09-21). On 9.2
// nebula/v1/configuration/attributes and remote-config-resolver/v3/configuration behave the same way even
// before validators appear on the request, so URLCache must also be bypassed unconditionally on those two.
static NSURLRequest *unconditional(NSURLRequest *request) {
    NSString *host = request.URL.host.lowercaseString ?: @"", *path = request.URL.path.lowercaseString ?: @"";
    if (!(has(host, @"spotify") || has(host, @"spclient"))) return nil;
    BOOL isConfig92 = isNebulaAttributes(path) || isRemoteConfiguration(path);
    BOOL isLegacy = isBootstrap(path) || isCustomize(path);
    if (!isConfig92 && !isLegacy) return nil;
    BOOL hasValidators = [request valueForHTTPHeaderField:@"If-None-Match"] || [request valueForHTTPHeaderField:@"If-Modified-Since"];
    if (!isConfig92 && !hasValidators && request.cachePolicy == NSURLRequestReloadIgnoringLocalCacheData) return nil;
    NSMutableURLRequest *plain = [request mutableCopy];
    [plain setValue:nil forHTTPHeaderField:@"If-None-Match"];
    [plain setValue:nil forHTTPHeaderField:@"If-Modified-Since"];
    plain.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    SGLog(@"premium: %@ sent unconditionally", path);
    return plain;
}

%group PremiumRequests
%hook NSURLSession
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request {
    return %orig(unconditional(request) ?: request);
}
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))handler {
    return %orig(unconditional(request) ?: request, handler);
}
%end
%end

// The sessions Spotify makes are __NSURLSessionLocal; hooked as well only when that class answers
// the method itself, since a hook on an inherited method would sit on NSURLSession's twice.
%group PremiumLocalRequests
%hook __NSURLSessionLocal
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request {
    return %orig(unconditional(request) ?: request);
}
%end
%end

%group PremiumLocalRequestsCompletion
%hook __NSURLSessionLocal
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))handler {
    return %orig(unconditional(request) ?: request, handler);
}
%end
%end

static void installAdsProductStateHook(void) {
    Class cls = objc_getClass("SPTAdsProductState") ?: objc_getClass("_TtC18AdsPlatform_AdsAPI15AdsProductState");
    if (!cls) return;
    SEL sel = NSSelectorFromString(@"adsEnabled");
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    method_setImplementation(method, imp_implementationWithBlock(^BOOL(id self) { return NO; }));
}

%ctor {
    ads = SGFlag(SGKeyHideAds, YES);
    premium = SGFlag(SGKeyFakePremium, YES);
    if (!ads && !premium) return;
    started = NSDate.date;
    cacheLock = [NSObject new];
    %init;
    installAdsProductStateHook();
    if (premium) {
        %init(Premium);
        %init(PremiumRequests);
        Class local = objc_getClass("__NSURLSessionLocal");
        if (local) {
            SEL sel1 = @selector(dataTaskWithRequest:);
            Method own1 = class_getInstanceMethod(local, sel1);
            if (own1 && own1 != class_getInstanceMethod(NSURLSession.class, sel1)) %init(PremiumLocalRequests);
            SEL sel2 = @selector(dataTaskWithRequest:completionHandler:);
            Method own2 = class_getInstanceMethod(local, sel2);
            if (own2 && own2 != class_getInstanceMethod(NSURLSession.class, sel2)) %init(PremiumLocalRequestsCompletion);
        }
    }
    SGRequireClasses(@[@"SPTDataLoaderService", @"_TtC26Connectivity_HttpClientKit20HttpClientURLSession",
                       @"SPTCoreURLSessionDataDelegate"]);
}
