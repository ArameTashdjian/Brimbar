// Brimbar's now playing helper.
//
// Since macOS 15.4 only Apple's own programs may read the system Now Playing info
// (the one Control Center shows for any app, browsers included). This library is
// loaded by macOS's built-in /usr/bin/perl (see now-playing.pl), which is allowed.
//
// It writes one JSON object per line to stdout whenever what's playing changes, and
// reads commands from stdin: toggle, next, previous, seek <seconds>.
// It exits when stdin closes, so it never outlives Brimbar.

#import <Foundation/Foundation.h>
#include <dlfcn.h>

typedef void (*GetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*GetPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*GetClientFn)(dispatch_queue_t, void (^)(id));
typedef CFStringRef (*ClientBundleFn)(id);
typedef void (*RegisterFn)(dispatch_queue_t);
typedef Boolean (*SendCommandFn)(int, CFDictionaryRef);
typedef void (*SetElapsedFn)(double);

static GetInfoFn getInfo;
static GetPlayingFn getPlaying;
static GetClientFn getClient;
static ClientBundleFn clientBundle;
static SendCommandFn sendCommand;
static SetElapsedFn setElapsed;

static NSString *lastArtworkKey;
static NSString *lastLine;

static id value(NSDictionary *info, NSString *key) {
    id v = info[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:key]];
    return v ?: [NSNull null];
}

static void emit(NSDictionary *object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!data) return;
    NSString *line = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if ([line isEqualToString:lastLine]) return;
    lastLine = line;
    printf("%s\n", line.UTF8String);
    fflush(stdout);
}

static void report(void) {
    dispatch_queue_t queue = dispatch_get_main_queue();
    getClient(queue, ^(id client) {
        NSString *app = client ? (__bridge NSString *)clientBundle(client) : nil;
        getPlaying(queue, ^(Boolean playing) {
            getInfo(queue, ^(CFDictionaryRef raw) {
                NSDictionary *info = (__bridge NSDictionary *)raw;
                if (!app || !info[@"kMRMediaRemoteNowPlayingInfoTitle"]) {
                    lastArtworkKey = nil;
                    emit(@{ @"app": [NSNull null] });
                    return;
                }
                NSMutableDictionary *out = [@{
                    @"app": app,
                    @"playing": playing ? @YES : @NO,
                    @"title": value(info, @"Title"),
                    @"artist": value(info, @"Artist"),
                    @"album": value(info, @"Album"),
                    @"duration": value(info, @"Duration"),
                    @"elapsed": value(info, @"ElapsedTime"),
                    @"rate": value(info, @"PlaybackRate"),
                } mutableCopy];
                NSDate *timestamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                out[@"timestamp"] = timestamp ? @(timestamp.timeIntervalSince1970) : [NSNull null];

                // Send the picture only when it changes; it's the largest part.
                NSData *artwork = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                NSString *artworkKey = [NSString stringWithFormat:@"%@|%@|%@", app,
                    info[@"kMRMediaRemoteNowPlayingInfoArtworkIdentifier"] ?: info[@"kMRMediaRemoteNowPlayingInfoTitle"],
                    @(artwork.length)];
                if (artwork.length > 0 && ![artworkKey isEqualToString:lastArtworkKey]) {
                    out[@"artwork"] = [artwork base64EncodedStringWithOptions:0];
                    lastArtworkKey = artworkKey;
                    lastLine = nil;
                }
                emit(out);
            });
        });
    });
}

static void readCommands(void) {
    char buffer[256];
    while (fgets(buffer, sizeof buffer, stdin)) {
        NSString *line = [[NSString stringWithUTF8String:buffer]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        dispatch_async(dispatch_get_main_queue(), ^{
            // MediaRemote command numbers: 2 toggle play/pause, 4 next, 5 previous.
            if ([line isEqualToString:@"toggle"]) sendCommand(2, NULL);
            else if ([line isEqualToString:@"next"]) sendCommand(4, NULL);
            else if ([line isEqualToString:@"previous"]) sendCommand(5, NULL);
            else if ([line hasPrefix:@"seek "]) setElapsed([line substringFromIndex:5].doubleValue);
            else if ([line isEqualToString:@"refresh"]) { lastLine = nil; report(); }
        });
    }
    exit(0); // Brimbar quit or closed the pipe.
}

// Called by perl as an XSUB. The arguments are perl's and are not used.
void brimbar_now_playing(void *perl, void *cv) {
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!mr) { fprintf(stderr, "MediaRemote missing\n"); exit(2); }
    getInfo = dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
    getPlaying = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getClient = dlsym(mr, "MRMediaRemoteGetNowPlayingClient");
    clientBundle = dlsym(mr, "MRNowPlayingClientGetBundleIdentifier");
    sendCommand = dlsym(mr, "MRMediaRemoteSendCommand");
    setElapsed = dlsym(mr, "MRMediaRemoteSetElapsedTime");
    RegisterFn registerForNotifications = dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!getInfo || !getPlaying || !getClient || !clientBundle || !sendCommand || !setElapsed || !registerForNotifications) {
        fprintf(stderr, "MediaRemote functions missing\n");
        exit(2);
    }

    // Subscribing first is what makes artwork come through.
    registerForNotifications(dispatch_get_main_queue());
    const char *names[] = {
        "kMRMediaRemoteNowPlayingInfoDidChangeNotification",
        "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
        "kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
    };
    for (int i = 0; i < 3; i++) {
        CFStringRef *name = dlsym(mr, names[i]);
        if (!name) continue;
        [NSNotificationCenter.defaultCenter addObserverForName:(__bridge NSString *)*name object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { report(); }];
    }
    // Safety net in case a notification is missed.
    [NSTimer scheduledTimerWithTimeInterval:3 repeats:YES block:^(NSTimer *timer) { report(); }];

    [NSThread detachNewThreadWithBlock:^{ readCommands(); }];
    report();
    [NSRunLoop.mainRunLoop run];
}
