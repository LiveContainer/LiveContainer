//
//  MultitaskTouchSignal.m
//  LiveContainer
//
//  Tells LiveContainer when a touch begins in an app running in a multitask
//  window. Those touches go straight to the app's own process (LiveProcess),
//  so LiveContainer never sees them; the glass dock's open keys close on
//  this signal, as they close on a touch anywhere in LiveContainer itself
//  (LiveContainerSwiftUI/MultitaskSupport/LiquidGlassDock.swift).
//
//  The touch is not changed or delayed: the app gets it as it would without
//  the hook. One Darwin notification is posted per event in which a touch
//  begins.
//

@import UIKit;
@import ObjectiveC;
#include <notify.h>

/// Keep in sync with `LCGlassDockController.guestTouchNotification`.
static const char *LCMultitaskGuestTouchNotification = "com.livecontainer.multitask.guestTouchBegan";

static void (*orig_sendEvent)(UIApplication *self, SEL _cmd, UIEvent *event);

static void hook_sendEvent(UIApplication *self, SEL _cmd, UIEvent *event) {
    if (event.type == UIEventTypeTouches) {
        for (UITouch *touch in event.allTouches) {
            if (touch.phase == UITouchPhaseBegan) {
                notify_post(LCMultitaskGuestTouchNotification);
                break;
            }
        }
    }
    orig_sendEvent(self, _cmd, event);
}

void MultitaskTouchSignalInit(void) {
    static BOOL installed = NO;
    if (installed) return;
    Method method = class_getInstanceMethod(UIApplication.class, @selector(sendEvent:));
    if (!method) return;
    orig_sendEvent = (void *)method_setImplementation(method, (IMP)hook_sendEvent);
    installed = YES;
}
