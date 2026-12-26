//
//  LCUITweakHelper.h
//  LiveContainer
//
//  Created by s s on 2026/12/26.
//

@import Foundation;
@import UIKit;

NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_UI_ACTOR
@protocol LCURLHandler <NSObject>
- (void)handleURL:(NSURL*)url;
@end

// Implemented by LCUITweakHelper. AddOns can look up the class at runtime without linking the host.
NS_SWIFT_UI_ACTOR
@protocol LCUITabSelection <NSObject>
@property(class, nonatomic, readonly) NSString *selectedTab;
// Returns NO for unregistered or unavailable tabs.
+ (BOOL)selectTab:(NSString *)tag;
@end

// Posted on the main thread with the newly selected tag as the object.
static NSNotificationName const LCUITabSelectionDidChangeNotification = @"LCUITabSelectionDidChangeNotification";

@interface LCUITweakTabBarItem : NSObject
@property UIViewController* (^vcBuilder)(void);
@property (nonatomic, copy) NSString* tag;
@property NSString* tabBarText;
@property NSString* tabBarSystemImage;

@end

@interface LCUITweakHelper : NSObject

+ (void)registerURLHandlerForHost:(NSString*)host handler:(NSObject<LCURLHandler>*)handler;
+ (void)handleURL:(NSURL*)url;

+ (void)registerTabBarItem:(UIViewController* (^)(void))vcBuilder tag:(NSString*)tag tabBarText:(NSString*)tabBarText tabBarSystemImage:(NSString*)tabBarSystemImage;
+ (NSArray<LCUITweakTabBarItem*>*)tabBarItems;
@end

NS_ASSUME_NONNULL_END
