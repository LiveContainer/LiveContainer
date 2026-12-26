//
//  LCUITweakHelper.m
//  LiveContainer
//
//  Created by s s on 2026/12/26.
//

#include "LCUITweakHelper.h"
@import UIKit;

static NSMutableDictionary<NSString*, NSObject<LCURLHandler>*>* handlers;
static NSMutableArray<LCUITweakTabBarItem*>* tabBarItems;

@implementation LCUITweakHelper

+ (void)registerURLHandlerForHost:(NSString*)host handler:(NSObject<LCURLHandler>*)handler {
    handlers[host.lowercaseString] = handler;
}

+ (void)handleURL:(NSURL*)url {
    NSString* host = url.host.lowercaseString;
    if (host) {
        [handlers[host] handleURL:url];
    }
}

+ (void)registerTabBarItem:(UIViewController* (^)(void))vcBuilder tag:(NSString*)tag tabBarText:(NSString*)tabBarText tabBarSystemImage:(NSString*)tabBarSystemImage {
    LCUITweakTabBarItem* item = [LCUITweakTabBarItem new];
    item.vcBuilder = vcBuilder;
    item.tag = tag;
    item.tabBarText = tabBarText;
    item.tabBarSystemImage = tabBarSystemImage;
    [tabBarItems addObject:item];
}

+ (NSArray<LCUITweakTabBarItem*>*)tabBarItems {
    return tabBarItems;
}

+ (void)load {
    handlers = [NSMutableDictionary new];
    tabBarItems = [NSMutableArray new];
}

@end

@implementation LCUITweakTabBarItem


@end
