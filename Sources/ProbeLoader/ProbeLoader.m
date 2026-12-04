#import <Foundation/Foundation.h>

// Defined in the Swift `Probe` target (@_cdecl). Both targets are linked into
// the same dylib, so the symbol resolves at link time.
extern void scout_probe_start(void);

__attribute__((constructor)) static void scout_probe_ctor(void) {
    @autoreleasepool {
        @try {
            scout_probe_start();
        } @catch (NSException *e) {
            NSLog(@"[ScoutProbe] start failed: %@", e);
        }
    }
}
