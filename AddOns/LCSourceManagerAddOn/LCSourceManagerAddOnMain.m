//
//  LCSourceManagerAddOnMain.m
//  LiveContainer
//
//  Created by s s on 2026/12/26.
//

@import Foundation;
@import ObjectiveC;
#import "../../LiveContainerSwiftUI/Utilities/LCUITweakHelper.h"

#import "LCSourceManagerAddOn-Swift.h"

@interface NSUserDefaults(LC)
+ (NSString *)lcAppUrlScheme;
@end

__attribute__((constructor))
static void constructor(void) {
    if(![[NSUserDefaults lcAppUrlScheme] isEqualToString:@"livecontainer"]) {
        return;
    }
    
    Class LCUITweakHelperClass = objc_getClass("LCUITweakHelper");
    [LCUITweakHelperClass registerURLHandlerForHost:@"source" handler:LCSourceURLHandler.shared];
    [LCUITweakHelperClass registerTabBarItem:^{
        return [LCSourceURLHandler.shared makeViewController];
    } tag:@"sources" tabBarText:NSLocalizedString(@"lc.tabView.sources", nil) tabBarSystemImage:@"books.vertical"];
}
