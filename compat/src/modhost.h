// The add-on host, libgtacompat's half (modhost.mm; macport_modhost.h): what the trainer, the launcher and the Win32
// layer ask of it.
#pragma once
#ifdef __OBJC__
#import <Foundation/Foundation.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif
// a key the game gets (a Win32 virtual-key code), handed to the add-on's listener (user32_window.cpp)
void modhost_key(int vk, bool down);
#ifdef __cplusplus
}
#endif

#ifdef __OBJC__
// the ScriptHook pack's folder in the mods folder (switched on or off), nil without one
NSString *modhost_pack_folder(void);
NSString *modhost_gtav_pack_folder(void);	// 2026-11-05: GTA V's, also while GTA VI is played
void modhost_repack(void);	// 2026-11-05: GTA VI's Play: the loaded add-on takes GTA VI's pack
// the add-on is loaded (compat_ModAddon opened it)
bool modhost_loaded(void);
// the add-on's trainer categories (cheatmenu.mm: after the trainer's own in the sidebar)
NSUInteger modhost_trainer_count(void);
NSString *modhost_trainer_title(NSUInteger i);
NSString *modhost_trainer_symbol(NSUInteger i);
id modhost_trainer_make(NSUInteger i);	// a UIViewController
// the add-on's buttons on the launcher's Mods page (launcher.mm)
NSUInteger modhost_mods_count(void);
NSString *modhost_mods_label(NSUInteger i);
void modhost_mods_tap(NSUInteger i, id viewController);
#endif
