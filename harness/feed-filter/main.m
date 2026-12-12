#import "Core/SGCore.h"
#import "Shared/AdBlock/AdBlock.h"
#import "Shared/AdBlock/Protobuf.h"

void SGAdBlockSawOne(NSString *label) {}
void SGAdBlockCountOne(NSString *label) {}
void SGLogMessage(NSString *message) {}

static void check(BOOL condition, const char *message) {
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message); exit(1); }
}

int main(void) {
    @autoreleasepool {
        NSData *lyrics = SGPBSerialize(@[SGPBString(1, @"Lyrics"), SGPBString(2, @"A song line")]);
        NSData *ad = SGPBSerialize(@[SGPBString(1, @"Hollister"), SGPBString(2, @"https://aet.spotify.com/view")]);
        NSData *artist = SGPBSerialize(@[SGPBString(1, @"About the artist")]);
        for (NSArray *entries in @[@[SGPBBytes(3, lyrics), SGPBBytes(3, ad), SGPBBytes(3, artist)],
                                    @[SGPBBytes(3, ad), SGPBBytes(3, lyrics), SGPBBytes(3, artist)]]) {
            NSData *wrapper = SGPBSerialize(entries);
            NSData *input = SGPBSerialize(@[SGPBBytes(1, wrapper), SGPBVarint(2, 42)]);
            NSData *output = SGStripNowPlayingFeed(input);
            NSArray *outer = SGPBParse(output);
            NSArray *kept = SGPBParse(SGPBFirst(outer, 1).payload);
            check(output && kept.count == 2, "drop only the ad above or below lyrics");
            check([((SGPBField *)kept[0]).payload isEqual:lyrics] && [((SGPBField *)kept[1]).payload isEqual:artist], "preserve lyrics and artist entries");
            check(SGPBFirst(outer, 2).varint == 42, "preserve other fields");
        }
        NSData *single = SGPBSerialize(@[SGPBBytes(1, ad)]);
        check(!SGStripNowPlayingFeed(single), "do not remove unverified singleton wrappers");
        NSData *clean = SGPBSerialize(@[SGPBBytes(3, lyrics), SGPBBytes(3, artist)]);
        check(!SGStripNowPlayingFeed(clean), "leave clean content alone");
        uint8_t malformed[] = {0x0a, 0xff};
        check(!SGStripNowPlayingFeed([NSData dataWithBytes:malformed length:sizeof(malformed)]), "leave malformed data alone");
        puts("PASS: Now Playing feed ad entries");
    }
    return 0;
}
