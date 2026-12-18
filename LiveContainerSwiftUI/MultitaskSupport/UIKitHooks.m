//
//  UIKitHooks.m
//  LiveContainer
//
//  Created by Duy Tran on 25/6/26.
//
@import ObjectiveC;
#import "utils.h"
#import "UIKitPrivate+MultitaskSupport.h"

static BOOL LCHasRemoteSheetProviderSelector;

UIEdgeInsets LCUIEdgeInsetsRotateToOrientation(UIEdgeInsets insets, UIInterfaceOrientation orientation) {
    switch(orientation) {
        case UIInterfaceOrientationLandscapeLeft:
            return UIEdgeInsetsMake(insets.left, 0, insets.right, insets.bottom);
        case UIInterfaceOrientationLandscapeRight:
            return UIEdgeInsetsMake(insets.left, insets.bottom, insets.right, 0);
        default:
            return insets;
    }
}

// Fix _UIPrototypingMenuSlider not continually updating its value on iOS 17+
API_AVAILABLE(ios(17.0))
@implementation _UIFluidSliderInteraction(Hook)
- (NSInteger)_state {
    return 2;
}
@end

@interface FBScene(hooks)
- (void)hook__performUpdateWithoutActivation:(void (^)(UIMutableApplicationSceneSettings *settings, FBSSceneTransitionContext *context))updateBlock;
@end

API_AVAILABLE(ios(27.0))
static CGFloat LCWindowTopInsetForHostedView(UIView *view, UIWindow *window) {
    CGRect frame = [view convertRect:view.bounds toView:window];
    CGFloat windowTop = CGRectGetMinY(window.bounds);
    CGFloat safeTop = windowTop + window.safeAreaInsets.top;
    UIWindowScene *scene = window.windowScene;
    UIStatusBarManager *statusBar = scene.statusBarManager;
    if (statusBar && !CGRectIsEmpty(statusBar.statusBarFrame)) {
        CGRect statusFrame = [window convertRect:statusBar.statusBarFrame fromCoordinateSpace:scene.effectiveGeometry.coordinateSpace];
        if (CGRectIntersectsRect(frame, statusFrame)) {
            safeTop = MAX(safeTop, CGRectGetMaxY(statusFrame));
        }
    }
    if (safeTop <= windowTop) return 0;
    CGFloat frameTop = CGRectGetMinY(frame);
    CGFloat overlap = MAX(0, MIN(CGRectGetHeight(frame), safeTop - frameTop));
    CGPoint top = CGPointMake(CGRectGetMidX(frame), frameTop);
    CGPoint bottom = CGPointMake(top.x, frameTop + overlap);
    UIView *parent = view.superview;
    // Match the parent's safe-area coordinates before the caller applies the guest's scale.
    return MAX(0, [parent convertPoint:bottom fromView:window].y - [parent convertPoint:top fromView:window].y);
}

/// Hook to fix safe area scaling and orientation. We use superview's safeAreaInsets because self one tends to bug out with certain scaling, and also allows us to customize safe area while in PiP mode later on.
/// This hook applies across 18.0-27.0. 17.4+ is uncertain.
API_AVAILABLE(ios(17.0))
void hook_FBScene_performUpdateWithoutActivation(FBScene* self, SEL _cmd, void (^updateBlock)(UIMutableApplicationSceneSettings *, FBSSceneTransitionContext *)) {
    // We don't wanna mess up system extensions on iOS 26+
    if(LCHasRemoteSheetProviderSelector && self.ui_viewServiceComponent) {
        [self hook__performUpdateWithoutActivation:updateBlock];
        return;
    }
    
    _UISceneHostingController *controller = self.delegate;
    _UISceneHostingView *view = controller.sceneView;
    id wrappedBlock = ^(UIMutableApplicationSceneSettings *settings, FBSSceneTransitionContext *context) {
        updateBlock(settings, context);
        if (!view.superview) return;
        CGAffineTransform transform = view.transform;
        UIEdgeInsets orig = view.superview.safeAreaInsets;
        if(LCHasRemoteSheetProviderSelector && UIInterfaceOrientationIsLandscape(settings.interfaceOrientation)) {
            // apps with glass has an extra top safe area space, so clear it (will it cause inconsistencies?)
            orig.top = 0;
        }
        if (@available(iOS 27.0, *)) {
            UIWindow *window = view.window;
            if (window.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad) {
                orig.top = MAX(orig.top, LCWindowTopInsetForHostedView(view, window));
            }
        }
        UIEdgeInsets insets = UIEdgeInsetsMake(orig.top / transform.d, orig.left / transform.a, orig.bottom / transform.d, orig.right / transform.a);
        if(@available(iOS 19.0, *)) {
            settings.safeAreaEdgeInsets = insets;
            // fix orientation
            settings.safeAreaInsetsPortrait = LCUIEdgeInsetsRotateToOrientation(insets, settings.interfaceOrientation);
        } else {
            settings.safeAreaInsetsPortrait = insets;
        }
    };
    [self hook__performUpdateWithoutActivation:wrappedBlock];
}

void UIKitFixesInit(void) {
    if (@available(iOS 17.0, *)) {
        Class FBSceneClass = PrivClass(FBScene);
        LCHasRemoteSheetProviderSelector = [FBSceneClass instancesRespondToSelector:@selector(ui_viewServiceComponent)];
        class_addMethod(FBSceneClass, @selector(hook__performUpdateWithoutActivation:), (IMP)hook_FBScene_performUpdateWithoutActivation, "v@:@");
        swizzle(FBSceneClass, @selector(_performUpdateWithoutActivation:), @selector(hook__performUpdateWithoutActivation:));
    }
}
