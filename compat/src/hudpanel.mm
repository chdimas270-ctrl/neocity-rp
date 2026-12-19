// The vertical mode's middle band, see hudpanel.h. The minimap is the game's own, drawn in its frame (wherever the HUD
// puts it, -minimapTopLeft or not): a CAPortalLayer shows the game layer again, scaled so that the minimap's rectangle
// (fractions of the frame, from the game) fills the band's left half. Core Animation draws it from the layer the frame
// is presented to, so it costs nothing per frame here. Without the portal class (it's QuartzCore's, not public API) the
// left half stays empty and the rest works.
#import "hudpanel.h"
#import <QuartzCore/QuartzCore.h>
#include <string.h>
#include <string>
#include "utf.h"	// 2026-11-05: compat::utf8_repair (the game's text)

@interface MPHudPanel : UIView
- (instancetype)initWithFrame:(CGRect)frame source:(CALayer *)gameLayer;
- (void)setMap:(CGRect)fractions;
- (void)setAbility:(int)percent capacity:(int)capacity active:(bool)active;
- (void)setHealth:(int)health armour:(int)armour wanted:(int)wanted flash:(bool)flash hour:(int)hour minute:(int)minute
           weapon:(NSString *)weapon clip:(int)clip ammo:(int)ammo;
@property (nonatomic, readonly) CGRect mapFrame;
@end

// a bar with an icon in front: health, armour, the special ability
@interface MPHudBar : UIView
@property (nonatomic) CGFloat value;	// 0..1
@property (nonatomic) CGFloat capacity;	// 0..1: how much of the track is unlocked (the special ability grows with the skill)
@end
@implementation MPHudBar
{
	UIImageView *_icon;
	UIView *_track, *_fill;
}
- (instancetype)initWithSymbol:(NSString *)symbol color:(UIColor *)color
{
	if ((self = [super initWithFrame:CGRectZero]))
	{
		UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold];
		_icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:cfg]];
		_icon.tintColor = color;
		_icon.contentMode = UIViewContentModeCenter;
		_track = [UIView new];
		_track.backgroundColor = [color colorWithAlphaComponent:0.22];
		_track.layer.cornerRadius = 3;
		_fill = [UIView new];
		_fill.backgroundColor = color;
		_fill.layer.cornerRadius = 3;
		[_track addSubview:_fill];
		[self addSubview:_icon];
		[self addSubview:_track];
		_capacity = 1;
	}
	return self;
}
- (void)setValue:(CGFloat)value { _value = MAX(0, MIN(1, value)); [self setNeedsLayout]; }
- (void)setCapacity:(CGFloat)capacity { _capacity = MAX(0.05, MIN(1, capacity)); [self setNeedsLayout]; }
- (void)layoutSubviews
{
	const CGSize s = self.bounds.size;
	_icon.frame = CGRectMake(0, 0, 16, s.height);
	const CGFloat full = s.width - 20;
	_track.frame = CGRectMake(20, (s.height - 7) / 2, full * _capacity, 7);
	_fill.frame = CGRectMake(0, 0, MIN(full * _value, _track.bounds.size.width), 7);
}
@end

@implementation MPHudPanel
{
	__weak CALayer *_source;
	UIView *_mapClip;			// the left half
	UIView *_mapWindow;			// in it, the minimap's own shape: only the map shows, not the frame around it
	CALayer *_portal;
	CGRect _map;					// fractions of the frame; empty: none drawn
	UIView *_stats;
	UILabel *_clock, *_weapon, *_ammo;
	NSArray<UIImageView *> *_stars;
	MPHudBar *_health, *_armour, *_ability;
	bool _flash, _player, _abilityActive;
	int _abilityPercent;
}
static void SetIfItCan(CALayer *layer, NSString *key, id value)	// the portal's properties, only where this iOS has them
{
	NSString *setter = [NSString stringWithFormat:@"set%@%@:", [key substringToIndex:1].uppercaseString, [key substringFromIndex:1]];
	if ([layer respondsToSelector:NSSelectorFromString(setter)]) [layer setValue:value forKey:key];
}
- (instancetype)initWithFrame:(CGRect)frame source:(CALayer *)gameLayer
{
	if ((self = [super initWithFrame:frame]))
	{
		_source = gameLayer;
		self.userInteractionEnabled = NO;	// the touch controls take the touches (a tap on the map pauses)
		self.backgroundColor = UIColor.blackColor;
		_mapClip = [UIView new];
		_mapClip.clipsToBounds = YES;
		_mapClip.layer.cornerRadius = 10;
		_mapClip.layer.borderWidth = 1;
		_mapClip.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
		_mapClip.backgroundColor = [UIColor colorWithWhite:0.06 alpha:1];
		[self addSubview:_mapClip];
		Class portal = NSClassFromString(@"CAPortalLayer");
		if (portal && [portal isSubclassOfClass:CALayer.class] && gameLayer)
		{
			_portal = [portal layer];
			SetIfItCan(_portal, @"sourceLayer", gameLayer);
			SetIfItCan(_portal, @"hidesSourceLayer", @NO);
			SetIfItCan(_portal, @"matchesPosition", @NO);
			SetIfItCan(_portal, @"matchesTransform", @NO);
			SetIfItCan(_portal, @"matchesOpacity", @NO);
			_portal.anchorPoint = CGPointZero;
			_portal.hidden = YES;
			_mapWindow = [UIView new];
			_mapWindow.clipsToBounds = YES;
			_mapWindow.layer.cornerRadius = 4;
			[_mapClip addSubview:_mapWindow];
			[_mapWindow.layer addSublayer:_portal];
		}
		else
			fprintf(stderr, "[macport] vertical mode: no CAPortalLayer, the panel shows no minimap\n");

		_stats = [UIView new];
		_stats.backgroundColor = [UIColor colorWithWhite:0.06 alpha:1];
		_stats.layer.cornerRadius = 10;
		_stats.layer.borderWidth = 1;
		_stats.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
		[self addSubview:_stats];
		_clock = [UILabel new];
		_clock.font = [UIFont monospacedDigitSystemFontOfSize:26 weight:UIFontWeightBold];
		_clock.textColor = UIColor.whiteColor;
		_clock.text = @"--:--";
		NSMutableArray *stars = [NSMutableArray array];
		for (int i = 0; i < 5; i++)
		{
			UIImageView *s = [UIImageView new];
			s.contentMode = UIViewContentModeCenter;
			[stars addObject:s];
			[_stats addSubview:s];
		}
		_stars = stars;
		_health = [[MPHudBar alloc] initWithSymbol:@"heart.fill" color:[UIColor colorWithRed:0.36 green:0.78 blue:0.36 alpha:1]];
		_armour = [[MPHudBar alloc] initWithSymbol:@"shield.fill" color:[UIColor colorWithRed:0.33 green:0.62 blue:0.95 alpha:1]];
		// the HUD's yellow ability bar (HUD_COLOUR_ABILITY_BAR), under the armour as on the radar
		_ability = [[MPHudBar alloc] initWithSymbol:@"bolt.fill" color:[UIColor colorWithRed:0.98 green:0.80 blue:0.22 alpha:1]];
		_abilityPercent = -1;
		_weapon = [UILabel new];
		_weapon.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
		_weapon.textColor = UIColor.whiteColor;
		_weapon.adjustsFontSizeToFitWidth = YES;
		_weapon.minimumScaleFactor = 0.7;
		_ammo = [UILabel new];
		_ammo.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
		_ammo.textColor = [UIColor colorWithWhite:1 alpha:0.75];
		for (UIView *v in @[_clock, _health, _armour, _ability, _weapon, _ammo]) [_stats addSubview:v];
		[self setHealth:-1 armour:0 wanted:0 flash:false hour:-1 minute:0 weapon:@"" clip:-1 ammo:-1];
		[self setAbility:-1 capacity:0 active:false];
	}
	return self;
}
- (void)layoutSubviews
{
	[super layoutSubviews];
	const CGSize s = self.bounds.size;
	const CGFloat pad = 8, half = (s.width - 3 * pad) / 2;
	_mapClip.frame = CGRectMake(pad, pad, half, s.height - 2 * pad);
	_stats.frame = CGRectMake(2 * pad + half, pad, half, s.height - 2 * pad);
	const CGFloat w = _stats.bounds.size.width - 24, h = _stats.bounds.size.height;
	// the clock and the stars on top, health, armour and the ability in the middle, the weapon at the bottom (a 6.1"
	// phone's panel is 156 pt high inside: 6 + 30 + 20 on top, 3 bars of 14 every 16, 38 for the weapon)
	_clock.frame = CGRectMake(12, 6, w, 30);
	for (NSUInteger i = 0; i < _stars.count; i++) _stars[i].frame = CGRectMake(12 + i * 21, 37, 20, 20);
	const CGFloat bottom = h - 40, gap = MAX(0, (bottom - 60 - 3 * 14 - 2 * 2) / 2);
	const CGFloat barsY = 60 + MIN(gap, 10), step = 16 + MIN(gap / 3, 4);
	_health.frame = CGRectMake(12, barsY, w, 14);
	_armour.frame = CGRectMake(12, barsY + step, w, 14);
	_ability.frame = CGRectMake(12, barsY + 2 * step, w, 14);
	_weapon.frame = CGRectMake(12, h - 40, w, 20);
	_ammo.frame = CGRectMake(12, h - 21, w, 16);
	[self placeMap];
}
- (CGRect)mapFrame { return _portal ? _mapClip.frame : CGRectZero; }
// the special ability: charge and unlocked capacity in % of the full bar (-1: none), pulsing while in use
- (void)setAbility:(int)percent capacity:(int)capacity active:(bool)active
{
	_abilityPercent = percent;
	_ability.hidden = !_player || percent < 0;
	_ability.capacity = capacity / 100.0;
	_ability.value = MAX(0, percent) / 100.0;
	if (active == _abilityActive) return;
	_abilityActive = active;
	[_ability.layer removeAnimationForKey:@"active"];
	if (!active) return;
	CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
	a.fromValue = @1;
	a.toValue = @0.45;
	a.duration = 0.5;
	a.autoreverses = YES;
	a.repeatCount = HUGE_VALF;
	[_ability.layer addAnimation:a forKey:@"active"];
}	// the left half, map drawn or not
// The portal shows the whole game layer: scaled and moved so the minimap's rectangle fits the left half, centred
- (void)placeMap
{
	CALayer *src = _source;
	if (!_portal || !src || CGRectIsEmpty(_map)) { _portal.hidden = YES; return; }
	const CGSize g = src.bounds.size, c = _mapClip.bounds.size;
	const CGRect m = CGRectMake(_map.origin.x * g.width, _map.origin.y * g.height, _map.size.width * g.width, _map.size.height * g.height);
	if (m.size.width < 1 || m.size.height < 1 || c.width < 1) { _portal.hidden = YES; return; }
	const CGFloat k = MIN(c.width / m.size.width, c.height / m.size.height);
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	_mapWindow.frame = CGRectMake((c.width - m.size.width * k) / 2, (c.height - m.size.height * k) / 2, m.size.width * k, m.size.height * k);
	// a portal draws its source with the source's anchor point (its centre) at the portal's own origin: bounds that
	// start there put the source's top-left corner at the portal's (measured in the touch harness, 2026-10-22)
	const CGPoint a = src.anchorPoint;
	_portal.bounds = CGRectMake(-a.x * g.width, -a.y * g.height, g.width, g.height);
	_portal.transform = CATransform3DMakeScale(k, k, 1);
	_portal.position = CGPointMake(-m.origin.x * k, -m.origin.y * k);	// in the window, which has the map's place
	_portal.hidden = NO;
	[CATransaction commit];
}
- (void)setMap:(CGRect)fractions
{
	_map = fractions.size.width > 0.001 && fractions.size.height > 0.001 ? fractions : CGRectZero;
	[self placeMap];
}
- (void)setHealth:(int)health armour:(int)armour wanted:(int)wanted flash:(bool)flash hour:(int)hour minute:(int)minute
           weapon:(NSString *)weapon clip:(int)clip ammo:(int)ammo
{
	_clock.text = hour >= 0 ? [NSString stringWithFormat:@"%02d:%02d", hour, minute] : @"--:--";
	const bool player = health >= 0;
	_player = player;
	_health.hidden = _armour.hidden = !player;
	_ability.hidden = !player || _abilityPercent < 0;
	_health.value = health / 100.0;
	_armour.value = armour / 100.0;
	_armour.alpha = armour > 0 ? 1 : 0.45;
	UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightBold];
	for (NSUInteger i = 0; i < _stars.count; i++)
	{
		const bool on = (int)i < wanted;
		_stars[i].image = [UIImage systemImageNamed:on ? @"star.fill" : @"star" withConfiguration:cfg];
		_stars[i].tintColor = on ? UIColor.whiteColor : [UIColor colorWithWhite:1 alpha:0.25];
	}
	if (flash != _flash)	// the stars blink while the police search, as the HUD's do
	{
		_flash = flash;
		for (UIImageView *s in _stars)
		{
			[s.layer removeAnimationForKey:@"flash"];
			if (!flash) continue;
			CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
			a.fromValue = @1;
			a.toValue = @0.25;
			a.duration = 0.45;
			a.autoreverses = YES;
			a.repeatCount = HUGE_VALF;
			[s.layer addAnimation:a forKey:@"flash"];
		}
	}
	_weapon.hidden = _ammo.hidden = !player;
	_weapon.text = weapon.length ? weapon : @"Unarmed";
	// the clip and the rest, as the HUD shows them (NewHud: total minus clip); melee and thrown weapons have no clip
	_ammo.text = clip < 0 ? @"" : ammo >= 0 ? [NSString stringWithFormat:@"%d  /  %d", clip, MAX(0, ammo - clip)]
	                                       : [NSString stringWithFormat:@"%d  /  ∞", clip];
}
@end

// ---------------------------------------------------------------- the C interface
static MPHudPanel *s_panel;
static CGRect s_pendingMap;
static NSDictionary *s_pendingStats;
static int s_pendingAbility[3] = { -1, 0, 0 };

static void ApplyStats(NSDictionary *d)
{
	[s_panel setHealth:[d[@"health"] intValue] armour:[d[@"armour"] intValue] wanted:[d[@"wanted"] intValue]
	             flash:[d[@"flash"] boolValue] hour:[d[@"hour"] intValue] minute:[d[@"minute"] intValue]
	            weapon:d[@"weapon"] clip:[d[@"clip"] intValue] ammo:[d[@"ammo"] intValue]];
}

UIView *hudpanel_create(UIView *parent, CALayer *gameLayer)
{
	if (s_panel) return s_panel;
	s_panel = [[MPHudPanel alloc] initWithFrame:CGRectZero source:gameLayer];
	[parent addSubview:s_panel];
	[s_panel setMap:s_pendingMap];
	if (s_pendingStats) ApplyStats(s_pendingStats);
	[s_panel setAbility:s_pendingAbility[0] capacity:s_pendingAbility[1] active:s_pendingAbility[2] != 0];
	return s_panel;
}

CGRect hudpanel_map_frame(void) { return s_panel ? s_panel.mapFrame : CGRectZero; }

// the game, batch 73: health and armour 0..100 (-1: no player), wanted 0..5, the clock, the weapon's name ("" none),
// the clip and all the ammo (-1: none, or infinite)
extern "C" __attribute__((visibility("default"))) void compat_SetHudPanel(int health, int armour, int wanted, int wantedFlash,
                                                                          int hour, int minute, const char *weapon, int clip, int ammo)
{
	NSString *w = @"";	// 2026-11-05: a character cut short left out, not the whole name read as Latin-1 (utf8_repair)
	if (weapon)
	{
		const std::string whole = compat::utf8_repair(weapon, strlen(weapon));
		w = [[NSString alloc] initWithBytes:whole.data() length:whole.size() encoding:NSUTF8StringEncoding] ?: @"";
	}
	NSDictionary *d = @{@"health": @(health), @"armour": @(armour), @"wanted": @(wanted), @"flash": @(wantedFlash != 0),
	                    @"hour": @(hour), @"minute": @(minute), @"weapon": w ?: @"", @"clip": @(clip), @"ammo": @(ammo)};
	dispatch_async(dispatch_get_main_queue(), ^{
		s_pendingStats = d;
		ApplyStats(d);
	});
}

// the game, batch 73: where its minimap is drawn, fractions of the frame (w 0: none drawn); batch 76 sends it in the
// full-screen vertical mode too, where the touch controls' minimap tap follows it (user32_uikit.mm)
extern "C" void uikit_minimap_moved(CGRect fraction);
extern "C" __attribute__((visibility("default"))) void compat_SetHudMinimap(float x, float y, float w, float h)
{
	const CGRect r = CGRectMake(x, y, w, h);
	dispatch_async(dispatch_get_main_queue(), ^{
		s_pendingMap = r;
		[s_panel setMap:r];
		uikit_minimap_moved(r);
	});
}

// the game, batch 75: the special ability bar, charge and unlocked capacity in % of the full bar (-1: none), in use
extern "C" __attribute__((visibility("default"))) void compat_SetHudAbility(int percent, int capacity, int active)
{
	dispatch_async(dispatch_get_main_queue(), ^{
		s_pendingAbility[0] = percent;
		s_pendingAbility[1] = capacity;
		s_pendingAbility[2] = active;
		[s_panel setAbility:percent capacity:capacity active:active != 0];
	});
}
