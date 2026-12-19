// neocity_rp.h
// Native NEOCITY RP Launcher Tab + FiveM-Style WKWebView NUI Overlay for libgtacompat.dylib
#pragma once

#if defined(MACPORT_IOS) && defined(__OBJC__)
#import <UIKit/UIKit.h>

UIImage *NeoCitySidebarIcon(void);
UIView *NeoCityBuildRoleplayPage(UIViewController *owner, void (^onLaunchRoleplay)(void));
void NeoCityLayoutRoleplayPage(UIView *page, CGRect bounds, UIEdgeInsets safe);
void NeoCityAttachInGameNUI(UIWindow *window);
void NeoCityDetachInGameNUI(void);
#endif
