#import "VDisplay.h"
#import <dispatch/dispatch.h>
#import <unistd.h>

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

static CGVirtualDisplay *gDisplay;
static volatile BOOL gTerminated;
BOOL VCUDisplayCreate(unsigned int w, unsigned int h, NSError **error) {
    if (!NSClassFromString(@"CGVirtualDisplay")) { if (error) *error = [NSError errorWithDomain:@"vcud" code:1 userInfo:@{NSLocalizedDescriptionKey:@"CGVirtualDisplay unavailable"}]; return NO; }
    CGVirtualDisplayDescriptor *d = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    d.queue = dispatch_get_main_queue(); d.name = @"vcu Agent Display"; d.maxPixelsWide = w; d.maxPixelsHigh = h;
    d.sizeInMillimeters = CGSizeMake(w * 25.4 / 110.0, h * 25.4 / 110.0);
    d.vendorID = 0x7663; d.productID = 1; d.serialNum = 1; d.terminationHandler = ^(id a, id b) { (void)a; (void)b; gTerminated = YES; };
    gDisplay = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
    if (!gDisplay) return NO;
    CGVirtualDisplaySettings *s = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init]; s.hiDPI = 0;
    s.modes = @[[[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:w height:h refreshRate:60]];
    if (![gDisplay applySettings:s]) { gDisplay = nil; return NO; }
    CGDirectDisplayID vid = gDisplay.displayID;
    for (int n = 0; n < 50; ++n) { CGDirectDisplayID ids[16]; uint32_t count=0; CGGetOnlineDisplayList(16, ids, &count); BOOL on=NO; for(uint32_t i=0;i<count;i++) if(ids[i]==vid) on=YES; if(on) break; usleep(100000); }
    CGFloat right=0, top=0; CGDirectDisplayID ids[16]; uint32_t count=0; CGGetOnlineDisplayList(16,ids,&count);
    for(uint32_t i=0;i<count;i++) if(ids[i]!=vid) { CGRect b=CGDisplayBounds(ids[i]); if(CGRectGetMaxX(b)>right){right=CGRectGetMaxX(b);top=b.origin.y;} }
    CGDisplayConfigRef cfg; if(CGBeginDisplayConfiguration(&cfg)==kCGErrorSuccess){ CGConfigureDisplayMirrorOfDisplay(cfg,vid,kCGNullDirectDisplay); CGConfigureDisplayOrigin(cfg,vid,(int32_t)right,(int32_t)top); CGCompleteDisplayConfiguration(cfg,kCGConfigureForSession); }
    return YES;
}
void VCUDisplayRelease(void) { gDisplay = nil; }
BOOL VCUDisplayIsOnline(void) { if(!gDisplay || gTerminated) return NO; CGDirectDisplayID ids[16]; uint32_t n=0; CGGetOnlineDisplayList(16,ids,&n); for(uint32_t i=0;i<n;i++) if(ids[i]==gDisplay.displayID) return YES; return NO; }
CGDirectDisplayID VCUDisplayID(void) { return gDisplay ? gDisplay.displayID : 0; }
