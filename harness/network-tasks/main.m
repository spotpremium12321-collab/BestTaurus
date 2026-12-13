#import "Core/SGCore.h"
#import "Core/SGURLSession.h"
#import "Shared/AdBlock/AdBlock.h"

BOOL SGFlag(NSString *key, BOOL fallback) { return YES; }
void SGLogMessage(NSString *message) {}
void SGRequireClasses(NSArray *names) {}
void SGAdBlockSawOne(NSString *label) {}
void SGAdBlockCountOne(NSString *label) {}
NSData *SGPatchBootstrap(NSData *body) { return [@"bootstrap" dataUsingEncoding:NSUTF8StringEncoding]; }
NSData *SGPatchCustomize(NSData *body) { return [@"premium" dataUsingEncoding:NSUTF8StringEncoding]; }
NSData *SGPatchAccountAttributes(NSData *body) { return [@"nebula-premium" dataUsingEncoding:NSUTF8StringEncoding]; }
NSData *SGPatchRemoteConfiguration(NSData *body) { return [@"remote-premium" dataUsingEncoding:NSUTF8StringEncoding]; }
NSData *SGPatchPremiumBadge(NSData *body) { return body; }
NSData *SGPatchPremiumPlanRow(NSData *body) { return body; }
NSData *SGPatchPlanOverview(NSData *body) { return body; }
NSData *SGStripFeed(NSData *body) { return [@"feed" dataUsingEncoding:NSUTF8StringEncoding]; }
NSData *SGStripNowPlayingFeed(NSData *body) { return [@"now-playing-feed" dataUsingEncoding:NSUTF8StringEncoding]; }

@interface SGRequestTask : NSURLSessionTask
@property(nonatomic) NSURLRequest *current;
@property(nonatomic) NSURLRequest *original;
@property(nonatomic) BOOL throwsCurrent;
@property(nonatomic) BOOL throwsOriginal;
@property(nonatomic) NSUInteger resumes;
@property(nonatomic) NSUInteger cancels;
@end
@implementation SGRequestTask
- (NSURLRequest *)currentRequest {
    if (self.throwsCurrent) [NSException raise:NSInternalInconsistencyException format:@"unsupported currentRequest"];
    return self.current;
}
- (NSURLRequest *)originalRequest {
    if (self.throwsOriginal) [NSException raise:NSInternalInconsistencyException format:@"unsupported originalRequest"];
    return self.original;
}
- (void)cancel { self.cancels++; }
@end

static NSUInteger assetGetterCalls;
@interface SGAggregateTask : AVAggregateAssetDownloadTask @end
@implementation SGAggregateTask
- (NSURLRequest *)currentRequest { assetGetterCalls++; [NSException raise:NSInternalInconsistencyException format:@"aggregate currentRequest"]; return nil; }
- (NSURLRequest *)originalRequest { assetGetterCalls++; [NSException raise:NSInternalInconsistencyException format:@"aggregate originalRequest"]; return nil; }
@end
@interface SGAssetTask : AVAssetDownloadTask @end
@implementation SGAssetTask
- (NSURLRequest *)currentRequest { assetGetterCalls++; [NSException raise:NSInternalInconsistencyException format:@"asset currentRequest"]; return nil; }
- (NSURLRequest *)originalRequest { assetGetterCalls++; [NSException raise:NSInternalInconsistencyException format:@"asset originalRequest"]; return nil; }
@end

@interface SGDelegate : NSObject <NSURLSessionDataDelegate>
@property(nonatomic) NSMutableData *received;
@end
@implementation SGDelegate
- (instancetype)init { if ((self = [super init])) _received = [NSMutableData data]; return self; }
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    [self.received appendData:data];
}
@end

#include "AdNetwork.m"

static void require(BOOL condition, NSString *message) {
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}
static void originalResume(id task, SEL selector) { ((SGRequestTask *)task).resumes++; }
static SGRequestTask *requestTask(NSString *address) {
    SGRequestTask *task = class_createInstance(SGRequestTask.class, 0);
    task.current = [NSURLRequest requestWithURL:[NSURL URLWithString:address]];
    task.original = task.current;
    return task;
}

int main(void) {
    @autoreleasepool {
        method_setImplementation(class_getInstanceMethod(NSURLSessionTask.class, @selector(resume)), (IMP)originalResume);
        SGTestInstallHooks();
        started = [NSDate dateWithTimeIntervalSinceNow:-60];

        SGRequestTask *media = requestTask(@"https://audio.example.test/song");
        [media resume];
        require(media.resumes == 1 && media.cancels == 0, @"Media tasks still resume");

        SGRequestTask *refetch = requestTask(@"https://spclient.wg.spotify.com/v1/customize");
        [refetch resume];
        require(refetch.cancels == 1 && refetch.resumes == 0, @"Premium refetch protection still cancels after login");
        // The client messaging service renamed FetchMessageList in newer versions.
        // Keep unrelated endpoints and the initial login grace period unchanged.
        for (NSString *method in @[@"FetchMessageList", @"FetchMessage", @"FetchMessageForPreview"]) {
            NSURL *url = [NSURL URLWithString:[@"https://spclient.wg.spotify.com/pendragon/" stringByAppendingString:method]];
            require(classify(url) == SGNetBlock, @"Pendragon message fetch is blocked after login");
        }
        require(classify([NSURL URLWithString:@"https://spclient.wg.spotify.com/other/FetchMessage"]) == SGNetPass,
                @"Other messaging endpoints are not blocked");
        require(classify([NSURL URLWithString:@"https://spclient.wg.spotify.com/pendragon/SendFeedback"]) == SGNetPass,
                @"Other Pendragon actions are not blocked");
        started = NSDate.date;
        require(classify([NSURL URLWithString:@"https://spclient.wg.spotify.com/pendragon/FetchMessage"]) == SGNetPass,
                @"Client messaging retains the login grace period");
        SGRequestTask *login = requestTask(@"https://spclient.wg.spotify.com/v1/customize");
        [login resume];
        require(login.resumes == 1 && login.cancels == 0, @"Initial login stays allowed");

        SGRequestTask *unsupported = class_createInstance(SGRequestTask.class, 0);
        unsupported.throwsCurrent = unsupported.throwsOriginal = YES;
        [unsupported resume];
        require(unsupported.resumes == 1, @"Tasks with unsupported request getters still resume");
        SGRequestTask *fallback = requestTask(@"https://audio.example.test/original");
        fallback.current = nil;
        require([SGURLSessionTaskURL(fallback) isEqual:fallback.original.URL], @"Original request remains the fallback");
        fallback.throwsCurrent = YES;
        require([SGURLSessionTaskURL(fallback) isEqual:fallback.original.URL], @"A throwing current getter does not hide a valid original");

        NSArray *assets = @[class_createInstance(SGAggregateTask.class, 0),
                            class_createInstance(SGAssetTask.class, 0), unsupported];
        for (NSURLSessionTask *task in assets) {
            require(!SGURLSessionTaskURL(task), @"Asset tasks are not classified as HTTP config");
            require(!holds(task, [NSData data]), @"Asset data is passed through");
            NSError *failure = [NSError errorWithDomain:@"fixture" code:7 userInfo:nil];
            __block BOOL forwarded = NO;
            complete(nil, nil, task, failure, ^(NSError *error) { forwarded = error == failure; });
            require(forwarded, @"Asset completion preserves the original error");
        }
        require(assetGetterCalls == 0, @"AVFoundation request getters are never invoked");

        SGDelegate *delegate = [SGDelegate new];
        SGRequestTask *ad = requestTask(@"https://spclient.wg.spotify.com/ads/v2/config");
        require(holds(ad, [@"ad" dataUsingEncoding:NSUTF8StringEncoding]), @"Ad response remains blocked");
        __block BOOL ended = NO;
        complete(delegate, nil, ad, nil, ^(NSError *error) { ended = !error; });
        require(ended && delegate.received.length == 0, @"Ad requests still finish with an empty successful reply");

        started = NSDate.date;
        SGRequestTask *customize = requestTask(@"https://spclient.wg.spotify.com/v1/customize");
        require(holds(customize, [@"original" dataUsingEncoding:NSUTF8StringEncoding]), @"Config body is buffered");
        complete(delegate, nil, customize, nil, ^(NSError *error) {});
        require([delegate.received isEqual:json(@"premium")], @"Buffered config still reaches the Premium transform");
        NSHTTPURLResponse *notModified = [[NSHTTPURLResponse alloc] initWithURL:customize.current.URL statusCode:304 HTTPVersion:nil headerFields:nil];
        require(replayFor(customize, notModified).statusCode == 200, @"Cached Premium config still replays for 304");

        // Spotify 9.2 product state: account attributes and remote configuration
        // are patched like bootstrap/customize, never deliver empty bytes when
        // uncached without a body, and their requests bypass URLCache and
        // validators unconditionally.
        SGDelegate *emptyNebulaDelegate = [SGDelegate new];
        SGRequestTask *emptyNebula = requestTask(@"https://spclient.wg.spotify.com/nebula/v1/configuration/attributes");
        __block BOOL emptyFinished = NO;
        complete(emptyNebulaDelegate, nil, emptyNebula, nil, ^(NSError *error) { emptyFinished = (error == nil); });
        require(emptyFinished && emptyNebulaDelegate.received.length == 0,
                @"Uncached empty account attributes do not deliver synthetic empty bytes");

        SGDelegate *nebulaDelegate = [SGDelegate new];
        SGRequestTask *nebula = requestTask(@"https://spclient.wg.spotify.com/nebula/v1/configuration/attributes");
        require(classify(nebula.current.URL) == SGNetPatch, @"9.2 account attributes are patched");
        require(holds(nebula, [@"original" dataUsingEncoding:NSUTF8StringEncoding]), @"Account attributes body is buffered");
        complete(nebulaDelegate, nil, nebula, nil, ^(NSError *error) {});
        require([nebulaDelegate.received isEqual:json(@"nebula-premium")], @"Account attributes reach the Premium transform");
        NSHTTPURLResponse *nebula304 = [[NSHTTPURLResponse alloc] initWithURL:nebula.current.URL statusCode:304 HTTPVersion:nil headerFields:nil];
        require(replayFor(nebula, nebula304).statusCode == 200, @"Cached account attributes replay for 304");

        SGDelegate *remoteDelegate = [SGDelegate new];
        SGRequestTask *remote = requestTask(@"https://spclient.wg.spotify.com/remote-config-resolver/v3/configuration");
        require(classify(remote.current.URL) == SGNetPatch, @"9.2 remote configuration is patched");
        require(holds(remote, [@"original" dataUsingEncoding:NSUTF8StringEncoding]), @"Remote configuration body is buffered");
        complete(remoteDelegate, nil, remote, nil, ^(NSError *error) {});
        require([remoteDelegate.received isEqual:json(@"remote-premium")], @"Remote configuration reaches the Premium transform");
        NSHTTPURLResponse *remote304 = [[NSHTTPURLResponse alloc] initWithURL:remote.current.URL statusCode:304 HTTPVersion:nil headerFields:nil];
        require(replayFor(remote, remote304).statusCode == 200, @"Cached remote configuration replays for 304");

        for (NSString *address in @[@"https://spclient.wg.spotify.com/nebula/v1/configuration/attributes",
                                    @"https://spclient.wg.spotify.com/remote-config-resolver/v3/configuration"]) {
            NSMutableURLRequest *conditional = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:address]];
            [conditional setValue:@"abc" forHTTPHeaderField:@"If-None-Match"];
            [conditional setValue:@"yesterday" forHTTPHeaderField:@"If-Modified-Since"];
            NSURLRequest *plain = unconditional(conditional);
            require(plain && ![plain valueForHTTPHeaderField:@"If-None-Match"]
                    && ![plain valueForHTTPHeaderField:@"If-Modified-Since"]
                    && plain.cachePolicy == NSURLRequestReloadIgnoringLocalCacheData,
                    @"9.2 product-state requests are sent without cache validators");

            NSURLRequest *clean = [NSURLRequest requestWithURL:[NSURL URLWithString:address]];
            NSURLRequest *bypass = unconditional(clean);
            require(bypass && bypass.cachePolicy == NSURLRequestReloadIgnoringLocalCacheData,
                    @"9.2 product-state requests bypass URLCache even without prior validators");
        }
        puts("PASS: unsupported and aggregate task passthrough; media resume; login/refetch rules; ad blocking; config rewrite and 304 replay; 9.2 account attributes and remote configuration");
    }
    return 0;
}
