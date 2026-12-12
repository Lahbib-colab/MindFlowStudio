#import <Cocoa/Cocoa.h>
#import "AppDelegate.h"

// Référence forte : NSApplication ne retient pas son delegate.
static AppDelegate *gDelegate;

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        gDelegate = [[AppDelegate alloc] init];
        app.delegate = gDelegate;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app run];
    }
    return 0;
}
