//
//  LCUITweakHelper.m
//  LiveContainer
//
//  Created by s s on 2026/12/26.
//

#include "LCUITweakHelper.h"
#include <dlfcn.h>
@import UIKit;

static NSMutableDictionary<NSString *, LCUISettingsPageBuilder> *settingsPages;

static NSMutableDictionary<NSString*, NSObject<LCURLHandler>*>* handlers;
static NSMutableArray<LCUITweakTabBarItem*>* tabBarItems;

@implementation LCUITweakHelper

+ (void)registerSettingsPage:(LCUISettingsPageBuilder)builder {
    // Global blocks live in the AddOn image. For captured blocks, use the caller.
    Dl_info info;
    if (!builder || (!dladdr((__bridge const void *)builder, &info) && !dladdr(__builtin_return_address(0), &info))) {
        return;
    }
    NSString *path = @(info.dli_fname);
    NSString *parent = path.stringByDeletingLastPathComponent.lastPathComponent;
    NSString *identifier;
    if ([parent.pathExtension isEqualToString:@"framework"]) {
        identifier = [@"external." stringByAppendingString:parent];
    } else if ([parent isEqualToString:@"UIAddOns"]) {
        identifier = [@"external." stringByAppendingString:path.lastPathComponent];
    } else {
        identifier = [@"builtin." stringByAppendingString:path.lastPathComponent.stringByDeletingPathExtension];
    }
    settingsPages[identifier] = [builder copy];
}

+ (LCUISettingsPageBuilder)settingsPageForAddOn:(NSString *)identifier {
    return settingsPages[identifier];
}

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
    if (!tag.length || !vcBuilder || [@[@"apps", @"tweaks", @"settings"] containsObject:tag]) {
        return;
    }
    for (LCUITweakTabBarItem *existing in tabBarItems) {
        if ([existing.tag isEqualToString:tag]) {
            return;
        }
    }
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
    settingsPages = [NSMutableDictionary new];
    handlers = [NSMutableDictionary new];
    tabBarItems = [NSMutableArray new];
}

@end

@implementation LCUITweakTabBarItem


@end
