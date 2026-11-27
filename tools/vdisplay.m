// vcu-vdisplay: an agent-only virtual display (CoreGraphics' private CGVirtualDisplay, declared here from public
// knowledge of its interface, as DeskPad-like open-source tools do). Placed to the right of every display, never main,
// never mirrored; released on exit.
//   vcu-vdisplay list
//   vcu-vdisplay create <name> <width> <height> [--hidpi] [--seconds N]
// Build: clang -fobjc-arc -framework Foundation -framework CoreGraphics tools/vdisplay.m -o ~/opt/vcu/vcu-vdisplay
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <signal.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nonatomic) dispatch_queue_t queue;
@property (retain, nonatomic) NSString *name;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int vendorID;
@property (copy, nonatomic) void (^terminationHandler)(id, id);
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end
@interface CGVirtualDisplaySettings : NSObject
@property (retain, nonatomic) NSArray *modes;
@property (nonatomic) unsigned int hiDPI;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property (readonly, nonatomic) unsigned int displayID;
@end

static volatile sig_atomic_t stop = 0;
static void onSignal(int s) { (void)s; stop = 1; }

static NSArray *rows(void) {
    CGDirectDisplayID ids[16]; uint32_t n = 0; CGGetOnlineDisplayList(16, ids, &n);
    NSMutableArray *out = [NSMutableArray array];
    for (uint32_t i = 0; i < n; i++) {
        CGRect b = CGDisplayBounds(ids[i]);
        [out addObject:@{@"id": @(ids[i]), @"main": @(ids[i] == CGMainDisplayID()), @"builtin": @(CGDisplayIsBuiltin(ids[i]) != 0),
                         @"mirrorOf": @(CGDisplayMirrorsDisplay(ids[i])),
                         @"bounds": @{@"x": @(b.origin.x), @"y": @(b.origin.y), @"width": @(b.size.width), @"height": @(b.size.height)}}];
    }
    return out;
}
static void emit(NSDictionary *d) {
    NSData *j = [NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingSortedKeys error:nil];
    printf("%s\n", [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding].UTF8String); fflush(stdout);
}
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc >= 2 && strcmp(argv[1], "list") == 0) { emit(@{@"displays": rows()}); return 0; }
        if (argc < 5 || strcmp(argv[1], "create") != 0) { fprintf(stderr, "usage: list | create <name> <w> <h> [--hidpi] [--seconds N]\n"); return 2; }
        unsigned int w = (unsigned)atoi(argv[3]), h = (unsigned)atoi(argv[4]); BOOL hidpi = NO; int seconds = 0;
        for (int i = 5; i < argc; i++) {
            if (!strcmp(argv[i], "--hidpi")) hidpi = YES;
            else if (!strcmp(argv[i], "--seconds") && i + 1 < argc) seconds = atoi(argv[++i]);
        }
        if (!NSClassFromString(@"CGVirtualDisplay")) { emit(@{@"error": @"CGVirtualDisplay not available"}); return 1; }
        CGVirtualDisplayDescriptor *d = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
        d.queue = dispatch_get_main_queue();
        d.name = [NSString stringWithUTF8String:argv[2]];
        d.maxPixelsWide = hidpi ? w * 2 : w; d.maxPixelsHigh = hidpi ? h * 2 : h;
        d.sizeInMillimeters = CGSizeMake(w * 25.4 / 110.0, h * 25.4 / 110.0);   // ~110 ppi
        d.vendorID = 0x7663; d.productID = 0x0001; d.serialNum = 0x0001;            // 'vc'
        d.terminationHandler = ^(id a, id b) { (void)a; (void)b; stop = 1; };
        CGVirtualDisplay *display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
        if (!display) { emit(@{@"error": @"initWithDescriptor returned nil"}); return 1; }
        CGVirtualDisplaySettings *s = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
        s.hiDPI = hidpi ? 1 : 0;
        CGVirtualDisplayMode *m = [[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:w height:h refreshRate:60];
        s.modes = @[m];
        if (![display applySettings:s]) { emit(@{@"error": @"applySettings failed"}); return 1; }
        CGDirectDisplayID vid = display.displayID;
        // wait until it is online, then place it right of everything else, unmirrored, never main
        for (int t = 0; t < 50; t++) { CGDirectDisplayID ids[16]; uint32_t n = 0; CGGetOnlineDisplayList(16, ids, &n);
            BOOL on = NO; for (uint32_t i = 0; i < n; i++) if (ids[i] == vid) on = YES; if (on) break; usleep(100000); }
        CGFloat right = 0, top = 0; CGDirectDisplayID ids[16]; uint32_t n = 0; CGGetOnlineDisplayList(16, ids, &n);
        for (uint32_t i = 0; i < n; i++) if (ids[i] != vid) { CGRect b = CGDisplayBounds(ids[i]); if (CGRectGetMaxX(b) > right) { right = CGRectGetMaxX(b); top = b.origin.y; } }
        CGDisplayConfigRef cfg; CGBeginDisplayConfiguration(&cfg);
        CGConfigureDisplayMirrorOfDisplay(cfg, vid, kCGNullDirectDisplay);
        CGConfigureDisplayOrigin(cfg, vid, (int32_t)right, (int32_t)top);
        CGError ce = CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession);
        CGRect vb = CGDisplayBounds(vid);
        emit(@{@"event": @"created", @"displayID": @(vid), @"configError": @(ce), @"isMain": @(vid == CGMainDisplayID()),
               @"bounds": @{@"x": @(vb.origin.x), @"y": @(vb.origin.y), @"width": @(vb.size.width), @"height": @(vb.size.height)}, @"displays": rows()});
        signal(SIGINT, onSignal); signal(SIGTERM, onSignal); signal(SIGHUP, onSignal);
        NSDate *end = seconds > 0 ? [NSDate dateWithTimeIntervalSinceNow:seconds] : [NSDate distantFuture];
        while (!stop && [end timeIntervalSinceNow] > 0) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
        display = nil;                                       // releases the display
        emit(@{@"event": @"released", @"displayID": @(vid)});
    }
    return 0;
}
