// The vertical mode's middle band (iOS, 2026-10-22): the game's minimap, mirrored from the game's view and enlarged, and
// a panel with what the HUD shows in its corners (health, armour, the special ability, the weapon and its ammo, the
// clock, the wanted stars). The game sends the values when they change (batch 73: compat_SetHudPanel,
// compat_SetHudMinimap; batch 75: compat_SetHudAbility) and draws its minimap opaque in this mode (batch 75).
#pragma once
#ifdef __OBJC__
#import <UIKit/UIKit.h>

// The band, created once over `parent` (main thread). `gameLayer` is the game's CAMetalLayer, which the minimap is
// mirrored from (Core Animation's portal layer: no copy of the frame, no GPU work of ours).
UIView *hudpanel_create(UIView *parent, CALayer *gameLayer);
// Where the minimap is shown, in the band's coordinates (empty without the portal layer): a tap there pauses, as on
// the minimap in the frame
CGRect hudpanel_map_frame(void);
#endif
