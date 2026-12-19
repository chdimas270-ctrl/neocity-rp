// The launcher (iOS): a Rockstar Games Launcher-style screen over the game's view before the game starts, which
// doubles as a pre-launch configurator. Play writes the options it changed into the game's own files
// (commandline.txt, macport.ini, settings.xml, pc_settings.bin), fades out, then calls onPlay.
// The Mac's (2026-10-28, launcher_mac.mm) is reached through macwin.h: macwin_launcher_wanted / macwin_launcher_run.
#pragma once
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>

// Whether to show it this time: MACPORT_LAUNCHER=0/1 in the environment (tools/ios_deploy.sh run/start pass 0),
// the home-screen quick actions "Launcher" / "Play", else the launcher's own "Show Launcher at Start" setting.
// Also undoes a one-run benchmark's launch options from the previous start.
bool launcher_wanted(UISceneConnectionOptions *options);

// Over the game's view controller (main thread, once). onPlay runs on the main thread after the launcher is gone.
void launcher_present(UIViewController *host, void (^onPlay)(void));
// Exit Game in the pause menu (game batch 73): the launcher again while the game waits behind it. Its Play button says
// Continue (onContinue, after the launcher is gone), "Quit the game" calls onQuit; settings are read only at the start,
// so the pages that change them say so instead. Main thread.
void launcher_present_resume(UIViewController *host, void (^onContinue)(void), void (^onQuit)(void));
// The game is about to start (user32_uikit.mm StartGame, with or without the launcher): settings.xml gets the Aspect
// Ratio and Resolution the Vertical Mode's style needs (Full Screen: Auto and the upright mode nearest the chosen one
// in pixels; Dual Screen: 16:9). The launcher itself shows the landscape ones. Main thread.
void launcher_apply_vertical(void);
#endif
