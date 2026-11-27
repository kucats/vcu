#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

BOOL VCUDisplayCreate(unsigned int width, unsigned int height, NSError **error);
void VCUDisplayRelease(void);
BOOL VCUDisplayIsOnline(void);
CGDirectDisplayID VCUDisplayID(void);
