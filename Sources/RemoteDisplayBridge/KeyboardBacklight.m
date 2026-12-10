#import "RemoteDisplayBridge.h"
#import <Foundation/Foundation.h>
#import <math.h>

@protocol APKeyboardBrightnessClient <NSObject>
- (NSArray<NSNumber *> *)copyKeyboardBacklightIDs;
- (BOOL)isKeyboardBuiltIn:(uint64_t)keyboard;
- (float)backlightLevelForKeyboard:(uint64_t)keyboard;
- (float)brightnessForKeyboard:(uint64_t)keyboard;
- (BOOL)setBrightness:(float)value fadeSpeed:(int)speed commit:(BOOL)commit forKeyboard:(uint64_t)keyboard;
@end

// The temporary watchdog owns this state and releases it before display recovery.
@interface APKeyboardBlackout : NSObject
@property(nonatomic, strong) id<APKeyboardBrightnessClient> client;
@property(nonatomic) uint64_t keyboard;
@property(nonatomic) float originalBrightness;
@end
@implementation APKeyboardBlackout
@end

void *APKeyboardBlackoutBegin(void) {
    NSBundle *framework = [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/CoreBrightness.framework"];
    if (![framework load]) return NULL;
    id<APKeyboardBrightnessClient> client = [NSClassFromString(@"KeyboardBrightnessClient") new];
    if (![client respondsToSelector:@selector(copyKeyboardBacklightIDs)] ||
        ![client respondsToSelector:@selector(isKeyboardBuiltIn:)] ||
        ![client respondsToSelector:@selector(backlightLevelForKeyboard:)] ||
        ![client respondsToSelector:@selector(brightnessForKeyboard:)] ||
        ![client respondsToSelector:@selector(setBrightness:fadeSpeed:commit:forKeyboard:)]) return NULL;

    for (NSNumber *identifier in [client copyKeyboardBacklightIDs]) {
        if (![identifier isKindOfClass:NSNumber.class]) continue;
        uint64_t keyboard = identifier.unsignedLongLongValue;
        if (![client isKeyboardBuiltIn:keyboard]) continue;
        float brightness = [client brightnessForKeyboard:keyboard];
        if (!isfinite(brightness) || brightness < 0 || brightness > 1) continue;
        if (![client setBrightness:0 fadeSpeed:0 commit:NO forKeyboard:keyboard]) continue;
        APKeyboardBlackout *state = [APKeyboardBlackout new];
        state.client = client;
        state.keyboard = keyboard;
        state.originalBrightness = brightness;
        return (__bridge_retained void *)state;
    }
    return NULL;
}

void APKeyboardBlackoutMaintain(void *handle) {
    APKeyboardBlackout *state = (__bridge APKeyboardBlackout *)handle;
    if ([state.client backlightLevelForKeyboard:state.keyboard] > 0) {
        [state.client setBrightness:0 fadeSpeed:0 commit:NO forKeyboard:state.keyboard];
    }
}

void APKeyboardBlackoutEnd(void *handle) {
    APKeyboardBlackout *state = (__bridge_transfer APKeyboardBlackout *)handle;
    if (!state || state.originalBrightness == 0) return;
    float current = [state.client brightnessForKeyboard:state.keyboard];
    if (current == 0 || current == state.originalBrightness) {
        [state.client setBrightness:state.originalBrightness fadeSpeed:0 commit:NO forKeyboard:state.keyboard];
    }
}
