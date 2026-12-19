// The launcher's, the trainer's and the character creator's text in another language (2026-10-30, testers: Chinese
// for the launcher; the user: "export the words as json, i send that over to the chinese community to translate it").
// tools/launcher_strings.py exports the English texts for translators; their file, filled in, is a translation:
// - the app's own launcher_<language>.json (ios/launcher/: the app bundle's, the Mac app's Resources, ~/gtamac/bin/launcher),
//   picked by the device's languages (zh-Hans-CN: launcher_zh-Hans-CN.json, launcher_zh-Hans.json, launcher_zh.json);
// - or Documents/Rockstar Games/GTA V/launcher_language.json (a translator's, tried without a new build; on iOS Files >
//   GTA V > Rockstar Games > GTA V), which wins; its "language": "en" turns translation off.
// 2026-10-31 (the user: "make an option for language change in the launcher - it will be its own folder On My
// iPhone/GTA V/launcherlang"): the launcher's Settings › Language lists Automatic (the above), English, the app's own
// translations and every file in the languages folder with a translation in it (iOS: Documents/launcherlang, Files › On
// My iPhone › GTA V › launcherlang; the Mac: ~/Documents/Rockstar Games/GTA V/launcherlang); the pick ("launcherLanguage"
// in the app's defaults) wins over the above and applies at once (compat_L10nChoose: the tables are made again, the
// launcher rebuilds its views). Automatic also takes a folder file in the device's language.
// Read as libgtacompat loads (before the launcher, the trainer or the creator shows anything). With one, the text
// views' setters are swapped for ones that show each text's translation: UILabel, UIButton,
// UITextView, UITextField's placeholder, navigation titles and prompts, alerts (NSTextField, NSButton, NSTextView,
// NSMenuItem, NSAlert on the Mac). A text the table has whole is its translation; one built from a key with %@, %d,
// %.1f... matches that key's pattern and gets its translation with the parts filled in translated in turn; one of
// several lines is translated line by line, one of parts joined by " · " part by part. Without a translation nothing is touched.
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import <AppKit/AppKit.h>
#endif
#import <objc/runtime.h>
#include <algorithm>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace {
struct L10nPattern
{
	NSRegularExpression *re;
	NSString *translation;
	NSUInteger literal;	// the key's length without its placeholders: the more of it, the surer the match
	std::vector<bool> suffix;	// by capture: the key's placeholder right after a letter (file%@): English's plural "s"
	bool lines;				// 2026-11-09: the key has line breaks of its own: only such a key takes text of several lines
};
}
static NSDictionary<NSString *, NSString *> *s_exact, *s_folded;	// whole texts; by their lower case (IMPORT MOD, Vehicles)
static std::vector<L10nPattern> *s_patterns;	// made on load: it runs before this file's static initializers
static NSCache<NSString *, NSString *> *s_cache;
static NSRegularExpression *s_placeholder;
static NSString *s_loaded;	// the id (L10nLanguages) of the translation in use, nil for English

static NSString *L10nText(NSString *s, int depth);
extern "C" int compat_FnSealedIn(NSString *s);	// freenotice.mm (2026-11-10): the sealed "free forever" words, never translated

// A translation's text with the captured parts in its placeholders' places (%2$@: the second one). An English plural's
// "s" (the key's "file%@" filled with "s") is left out: the translation has its own words for more than one.
static NSString *L10nFill(const L10nPattern &p0, NSTextCheckingResult *m, NSString *text, int depth)
{
	NSString *translation = p0.translation;
	NSMutableString *out = [NSMutableString string];
	NSUInteger at = 0, next = 1;
	for (NSTextCheckingResult *p in [s_placeholder matchesInString:translation options:0 range:NSMakeRange(0, translation.length)])
	{
		[out appendString:[translation substringWithRange:NSMakeRange(at, p.range.location - at)]];
		at = NSMaxRange(p.range);
		NSString *ph = [translation substringWithRange:p.range];
		if ([ph isEqualToString:@"%%"]) { [out appendString:@"%"]; continue; }
		NSUInteger n = next++;
		const NSRange dollar = [ph rangeOfString:@"$"];
		if (dollar.location != NSNotFound) n = (NSUInteger)[ph substringWithRange:NSMakeRange(1, dollar.location - 1)].integerValue;
		if (n >= 1 && n < m.numberOfRanges && [m rangeAtIndex:n].location != NSNotFound)
		{
			NSString *part = [text substringWithRange:[m rangeAtIndex:n]];
			if (n < p0.suffix.size() && p0.suffix[n] && ([part isEqualToString:@"s"] || [part isEqualToString:@"es"])) continue;
			[out appendString:L10nText(part, depth + 1)];
		}
	}
	[out appendString:[translation substringFromIndex:at]];
	return out;
}

static NSString *L10nText(NSString *s, int depth)
{
	if (!s.length || depth > 3 || !s_patterns) return s;	// English (none loaded, or switched back to it)
	if (compat_FnSealedIn(s)) return s;	// 2026-11-10: the note, the launcher's reminder: as sealed, whatever a file says
	if (NSString *t = s_exact[s]) return t;
	if (NSString *t = s_folded[s.lowercaseString])	// shown in capitals (Spaced(...uppercaseString)) or in another case
		return [s isEqualToString:s.uppercaseString] ? t.uppercaseString : t;
	if (NSString *t = [s_cache objectForKey:s]) return t;
	NSString *out = nil;
	const bool severalLines = [s rangeOfString:@"\n"].location != NSNotFound;
	for (const L10nPattern &p : *s_patterns)
	{
		if (severalLines && !p.lines) continue;	// its placeholders would swallow whole lines: each line on its own, below
		if (NSTextCheckingResult *m = [p.re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)])
		{
			out = L10nFill(p, m, s, depth);
			break;
		}
	}
	if (!out && [s rangeOfString:@"\n"].location != NSNotFound)	// several lines (a message, a list): each one
	{
		NSMutableArray<NSString *> *lines = [NSMutableArray array];
		for (NSString *line in [s componentsSeparatedByString:@"\n"]) [lines addObject:L10nText(line, depth + 1)];
		out = [lines componentsJoinedByString:@"\n"];
	}
	if (!out && [s hasPrefix:@"• "]) out = [@"• " stringByAppendingString:L10nText([s substringFromIndex:2], depth + 1)];	// a list's line
	if (!out && [s rangeOfString:@" · "].location != NSNotFound)	// parts put together with " · " (a row's size · what it holds)
	{
		NSMutableArray<NSString *> *parts = [NSMutableArray array];
		for (NSString *part in [s componentsSeparatedByString:@" · "]) [parts addObject:L10nText(part, depth + 1)];
		out = [parts componentsJoinedByString:@" · "];
	}
	out = out ?: s;
	if (depth == 0) [s_cache setObject:out forKey:s];
	return out;
}
static NSString *L10n(NSString *s) { return s ? L10nText(s, 0) : s; }

// An attributed text with pictures in it (Play's triangle, a link's arrow): the text between them, each piece trimmed and
// translated in the look it starts with, the pictures and the spaces around kept
static NSAttributedString *L10nAroundPictures(NSAttributedString *a)
{
	NSString *s = a.string;
	NSMutableAttributedString *out = [a mutableCopy];
	NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
	for (NSInteger end = (NSInteger)s.length; end > 0;)	// from the end, so the pieces still to do keep their places
	{
		NSInteger start = end;
		while (start > 0 && [s characterAtIndex:start - 1] != NSAttachmentCharacter) start--;
		NSInteger b = start, e = end;
		while (b < e && [space characterIsMember:[s characterAtIndex:b]]) b++;
		while (e > b && [space characterIsMember:[s characterAtIndex:e - 1]]) e--;
		if (e > b)
		{
			NSString *text = [s substringWithRange:NSMakeRange(b, e - b)];
			NSString *t = L10n(text);
			if (![t isEqualToString:text])
				[out replaceCharactersInRange:NSMakeRange(b, e - b) withAttributedString:
					[[NSAttributedString alloc] initWithString:t attributes:[a attributesAtIndex:b effectiveRange:NULL]]];
		}
		end = start - 1;	// past the picture
	}
	return out;
}

// An attributed text: whole if the table has it (the first run's look), else line by line (each line's look)
static NSAttributedString *L10nAttributed(NSAttributedString *a)
{
	if (!a.length) return a;
	if ([a.string rangeOfString:[NSString stringWithFormat:@"%C", (unichar)NSAttachmentCharacter]].location != NSNotFound)
		return L10nAroundPictures(a);
	NSString *t = L10n(a.string);
	if ([t isEqualToString:a.string]) return a;
	NSString *whole = s_exact[a.string] ?: s_folded[a.string.lowercaseString];
	NSArray<NSString *> *lines = [a.string componentsSeparatedByString:@"\n"];
	if (whole || lines.count < 2)
		return [[NSAttributedString alloc] initWithString:t attributes:[a attributesAtIndex:0 effectiveRange:NULL]];
	NSMutableAttributedString *out = [NSMutableAttributedString new];
	NSUInteger at = 0;
	for (NSUInteger i = 0; i < lines.count; i++)
	{
		NSDictionary *look = [a attributesAtIndex:MIN(at, a.length - 1) effectiveRange:NULL];
		[out appendAttributedString:[[NSAttributedString alloc] initWithString:L10n(lines[i]) attributes:look]];
		at += lines[i].length;
		if (i + 1 < lines.count)
		{
			[out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:[a attributesAtIndex:MIN(at, a.length - 1) effectiveRange:NULL]]];
			at++;
		}
	}
	return out;
}

// ---- the translations there are (2026-10-31): the app's own and the languages folder's
static NSString *const kL10nChoice = @"launcherLanguage";	// the launcher's pick: absent or "" Automatic, "en", or an id below
static NSString *L10nFolder(void)
{
#if TARGET_OS_IPHONE
	return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/launcherlang"];	// Files › On My iPhone › GTA V › launcherlang
#else
	return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Rockstar Games/GTA V/launcherlang"];
#endif
}
static NSDictionary *L10nRead(NSString *path)
{
	NSData *d = [NSData dataWithContentsOfFile:path];
	id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
	return [j isKindOfClass:NSDictionary.class] ? j : nil;
}
static NSUInteger L10nCount(NSDictionary *file)	// its translated texts (a template, all "", has none)
{
	NSUInteger n = 0;
	for (NSString *section in @[@"launcher", @"trainer", @"creator", @"game"])	// game: 2026-11-02 (compat_L10nGame)
	{
		NSDictionary *texts = [file[section] isKindOfClass:NSDictionary.class] ? file[section] : @{};
		for (NSString *key in texts)
			if ([texts[key] isKindOfClass:NSString.class] && [texts[key] length] && ![texts[key] isEqualToString:key]) n++;
	}
	return n;
}
// Every translation: id ("app:launcher_zh-Hans.json", "folder:<file>"), path, name (its "name", else its language or
// file name), language, texts (translated), folder (YES: the languages folder's). The app's first, then the folder's by name.
static NSArray<NSDictionary *> *L10nLanguages(void)
{
	NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
	NSMutableSet<NSString *> *seen = [NSMutableSet set];
	NSFileManager *fm = NSFileManager.defaultManager;
	auto add = ^(NSString *dir, NSString *file, BOOL folder) {
		NSString *idText = [(folder ? @"folder:" : @"app:") stringByAppendingString:file];
		if ([seen containsObject:idText]) return;
		NSString *path = [dir stringByAppendingPathComponent:file];
		NSDictionary *j = L10nRead(path);
		const NSUInteger texts = j ? L10nCount(j) : 0;
		if (!texts) return;	// not a translation, or nothing in it yet
		[seen addObject:idText];
		NSString *language = [j[@"language"] isKindOfClass:NSString.class] ? j[@"language"] : @"";
		NSString *name = [j[@"name"] isKindOfClass:NSString.class] && [j[@"name"] length] ? j[@"name"]
		                 : language.length ? language : file.stringByDeletingPathExtension;
		[out addObject:@{@"id": idText, @"path": path, @"name": name, @"language": language, @"texts": @(texts), @"folder": @(folder)}];
	};
	// the app's: the bundle's resources (iOS, the Mac app), ~/gtamac/bin/launcher next to the game (tools/mac_deploy.sh)
	NSArray<NSString *> *appDirs = @[NSBundle.mainBundle.resourcePath ?: @"",
	                                 [[NSBundle.mainBundle.executablePath stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"launcher"]];
	for (NSString *dir in appDirs)
		for (NSString *file in [[fm contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)])
			if ([file hasPrefix:@"launcher_"] && [file.pathExtension.lowercaseString isEqualToString:@"json"]) add(dir, file, NO);
	for (NSString *file in [[fm contentsOfDirectoryAtPath:L10nFolder() error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
		if ([file.pathExtension.lowercaseString isEqualToString:@"json"] && ![file hasPrefix:@"."]) add(L10nFolder(), file, YES);
	return out;
}

// The translation to use, nil for English; *idOut: its id
static NSDictionary *L10nFile(NSString **idOut)
{
	*idOut = nil;
	if (const char *env = getenv("MACPORT_LAUNCHER_LANGUAGE"))	// the Mac's tests: that file
		if (NSDictionary *j = L10nRead(@(env)))
		{
			*idOut = [@"test:" stringByAppendingString:@(env).lastPathComponent];
			return [j[@"language"] isEqual:@"en"] ? nil : j;
		}
	NSArray<NSDictionary *> *languages = L10nLanguages();
	NSString *choice = [NSUserDefaults.standardUserDefaults stringForKey:kL10nChoice];
	if ([choice isEqualToString:@"en"]) return nil;
	if (choice.length)
		for (NSDictionary *l in languages)
			if ([l[@"id"] isEqualToString:choice])
				if (NSDictionary *j = L10nRead(l[@"path"]))
				{
					NSLog(@"[l10n] %@ (%@, picked in the launcher)", [l[@"path"] lastPathComponent], j[@"language"]);
					*idOut = choice;
					return j;
				}
	// Automatic (or the pick's file has gone): a translator's file to try, else the device's languages
	NSString *trial = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Rockstar Games/GTA V/launcher_language.json"];
	if (NSDictionary *j = L10nRead(trial))
	{
		NSLog(@"[l10n] %@ (%@)", trial.lastPathComponent, j[@"language"]);
		*idOut = @"trial";
		return [j[@"language"] isEqual:@"en"] ? nil : j;
	}
	for (NSString *lang in NSLocale.preferredLanguages)
	{
		NSMutableArray<NSString *> *parts = [[lang componentsSeparatedByString:@"-"] mutableCopy];
		while (parts.count)	// zh-Hans-CN: zh-Hans-CN, zh-Hans, zh
		{
			NSString *code = [parts componentsJoinedByString:@"-"];
			for (NSString *where in @[@"folder:", @"app:"])	// a player's own file of that language before the app's
				for (NSDictionary *l in languages)
					if ([l[@"id"] hasPrefix:where] &&
					    ([[l[@"language"] lowercaseString] isEqualToString:code.lowercaseString] ||
					     [[l[@"path"] lastPathComponent].lowercaseString isEqualToString:[NSString stringWithFormat:@"launcher_%@.json", code].lowercaseString]))
						if (NSDictionary *j = L10nRead(l[@"path"]))
						{
							NSLog(@"[l10n] %@ (%@, the device's language)", [l[@"path"] lastPathComponent], j[@"language"]);
							*idOut = l[@"id"];
							return j;
						}
			[parts removeLastObject];
		}
	}
	return nil;
}

// The tables made from the translation to use (again, after a pick); false for English
static bool L10nLoad(void)
{
	NSString *idText = nil;
	NSDictionary *file = L10nFile(&idText);
	delete s_patterns;	// the main thread's: a pick is made there, and the text views are set there
	s_patterns = nullptr;
	s_exact = s_folded = nil;
	[s_cache removeAllObjects];
	s_loaded = nil;
	if (!file) return false;
	s_patterns = new std::vector<L10nPattern>;
	s_placeholder = [NSRegularExpression regularExpressionWithPattern:@"%(?:[0-9]+\\$)?[-+ #0]*[0-9]*(?:\\.[0-9]+)?(?:ll|l|h|hh|z)?[@diouxXfFeEgGcsp%]"
	                                                          options:0 error:nil];
	NSMutableDictionary *exact = [NSMutableDictionary dictionary], *folded = [NSMutableDictionary dictionary];
	for (NSString *section in @[@"launcher", @"trainer", @"creator", @"game"])	// game: 2026-11-02 (compat_L10nGame)
	{
		NSDictionary *texts = [file[section] isKindOfClass:NSDictionary.class] ? file[section] : @{};
		for (NSString *key in texts)
		{
			NSString *t = texts[key];
			if (![t isKindOfClass:NSString.class] || !t.length || [t isEqualToString:key]) continue;
			NSArray<NSTextCheckingResult *> *phs = [s_placeholder matchesInString:key options:0 range:NSMakeRange(0, key.length)];
			bool any = false;
			for (NSTextCheckingResult *p in phs) any |= ![[key substringWithRange:p.range] isEqualToString:@"%%"];
			if (!any)
			{
				NSString *k = [key stringByReplacingOccurrencesOfString:@"%%" withString:@"%"];
				exact[k] = [t stringByReplacingOccurrencesOfString:@"%%" withString:@"%"];
				folded[k.lowercaseString] = exact[k];
				continue;
			}
			// the key as a pattern: its text as it is, each placeholder any text
			NSMutableString *re = [NSMutableString stringWithString:@"^"];
			NSUInteger at = 0, literal = 0;
			std::vector<bool> suffix(1, false);	// capture 0: the whole text
			for (NSTextCheckingResult *p in phs)
			{
				NSString *part = [key substringWithRange:NSMakeRange(at, p.range.location - at)];
				[re appendString:[NSRegularExpression escapedPatternForString:part]];
				literal += part.length;
				const bool percent = [[key substringWithRange:p.range] isEqualToString:@"%%"];
				[re appendString:percent ? @"%" : @"(.*?)"];	// may be empty: "player%@" for one, "GB%@" below 12 GB
				if (!percent)
					suffix.push_back(p.range.location > 0 && [NSCharacterSet.letterCharacterSet characterIsMember:[key characterAtIndex:p.range.location - 1]]);
				at = NSMaxRange(p.range);
			}
			[re appendString:[NSRegularExpression escapedPatternForString:[key substringFromIndex:at]]];
			literal += key.length - at;
			[re appendString:@"$"];
			if (literal < 2) continue;	// "%@ · %@" and the like: nothing of the key's own to tell it by
			if (NSRegularExpression *r = [NSRegularExpression regularExpressionWithPattern:re options:NSRegularExpressionDotMatchesLineSeparators error:nil])
				s_patterns->push_back({ r, t, literal, suffix, [key rangeOfString:@"\n"].location != NSNotFound });
		}
	}
	std::sort(s_patterns->begin(), s_patterns->end(), [](const L10nPattern &a, const L10nPattern &b) { return a.literal > b.literal; });
	s_exact = exact;
	s_folded = folded;
	if (!s_cache) s_cache = [NSCache new];
	s_cache.countLimit = 4000;
	s_loaded = idText;
	NSLog(@"[l10n] %lu texts, %zu patterns", (unsigned long)exact.count, s_patterns->size());
	return exact.count || !s_patterns->empty();
}

// A method of the class (its own or one it inherits) given a new implementation, made from the old one
static void L10nSwap(Class c, SEL sel, id (^make)(IMP old))
{
	Method m = class_getInstanceMethod(c, sel);
	if (!m) return;
	IMP old = method_getImplementation(m);
	IMP now = imp_implementationWithBlock(make(old));
	if (!class_addMethod(c, sel, now, method_getTypeEncoding(m)))	// the class's own: replaced; an inherited one: overridden
		method_setImplementation(m, now);
}
static void L10nSwapClass(Class c, SEL sel, id (^make)(IMP old))	// a class method
{
	L10nSwap(object_getClass(c), sel, make);
}
typedef void (*SetText)(id, SEL, id);
typedef void (*SetTextState)(id, SEL, id, NSUInteger);

static void L10nHookText(Class c, SEL sel)	// - (void)setX:(NSString *)text
{
	L10nSwap(c, sel, ^id(IMP old) { return ^(id self, NSString *text) { ((SetText)old)(self, sel, L10n(text)); }; });
}
static void L10nHookAttributed(Class c, SEL sel)	// - (void)setX:(NSAttributedString *)text
{
	L10nSwap(c, sel, ^id(IMP old) { return ^(id self, NSAttributedString *text) { ((SetText)old)(self, sel, L10nAttributed(text)); }; });
}

// The text views' setters swapped for translating ones: once, when a translation is first loaded (English needs none)
static void L10nHook(void)
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		@autoreleasepool {
#if TARGET_OS_IPHONE
			L10nHookText(UILabel.class, @selector(setText:));
			L10nHookAttributed(UILabel.class, @selector(setAttributedText:));
			L10nHookText(UITextView.class, @selector(setText:));
			L10nHookAttributed(UITextView.class, @selector(setAttributedText:));
			L10nHookText(UITextField.class, @selector(setPlaceholder:));
			L10nHookText(UIViewController.class, @selector(setTitle:));
			L10nHookText(UINavigationItem.class, @selector(setTitle:));
			L10nHookText(UINavigationItem.class, @selector(setPrompt:));
			L10nSwap(UIButton.class, @selector(setTitle:forState:), ^id(IMP old) {
				return ^(id self, NSString *t, NSUInteger state) { ((SetTextState)old)(self, @selector(setTitle:forState:), L10n(t), state); };
			});
			L10nSwap(UIButton.class, @selector(setAttributedTitle:forState:), ^id(IMP old) {
				return ^(id self, NSAttributedString *t, NSUInteger state) { ((SetTextState)old)(self, @selector(setAttributedTitle:forState:), L10nAttributed(t), state); };
			});
			typedef id (*AlertMake)(id, SEL, NSString *, NSString *, NSInteger);
			L10nSwapClass(UIAlertController.class, @selector(alertControllerWithTitle:message:preferredStyle:), ^id(IMP old) {
				return ^id(id self, NSString *t, NSString *m, NSInteger style) {
					return ((AlertMake)old)(self, @selector(alertControllerWithTitle:message:preferredStyle:), L10n(t), L10n(m), style);
				};
			});
			typedef id (*ActionMake)(id, SEL, NSString *, NSInteger, id);
			L10nSwapClass(UIAlertAction.class, @selector(actionWithTitle:style:handler:), ^id(IMP old) {
				return ^id(id self, NSString *t, NSInteger style, id handler) {
					return ((ActionMake)old)(self, @selector(actionWithTitle:style:handler:), L10n(t), style, handler);
				};
			});
#else
			L10nHookText(NSTextField.class, @selector(setStringValue:));
			L10nHookAttributed(NSTextField.class, @selector(setAttributedStringValue:));
			L10nHookText(NSTextField.class, @selector(setPlaceholderString:));
			L10nHookText(NSButton.class, @selector(setTitle:));
			L10nHookAttributed(NSButton.class, @selector(setAttributedTitle:));
			L10nHookText(NSTextView.class, @selector(setString:));
			L10nHookText(NSMenuItem.class, @selector(setTitle:));
			L10nHookText(NSAlert.class, @selector(setMessageText:));
			L10nHookText(NSAlert.class, @selector(setInformativeText:));
			typedef id (*AddButton)(id, SEL, NSString *);
			L10nSwap(NSAlert.class, @selector(addButtonWithTitle:), ^id(IMP old) {
				return ^id(id self, NSString *t) { return ((AddButton)old)(self, @selector(addButtonWithTitle:), L10n(t)); };
			});
			typedef id (*MenuItemInit)(id, SEL, NSString *, SEL, NSString *);
			L10nSwap(NSMenuItem.class, @selector(initWithTitle:action:keyEquivalent:), ^id(IMP old) {
				return ^id(id self, NSString *t, SEL action, NSString *key) {
					return ((MenuItemInit)old)(self, @selector(initWithTitle:action:keyEquivalent:), L10n(t), action, key);
				};
			});
#endif
		}
	});
}

extern "C" __attribute__((visibility("default"))) void compat_L10nInstall(void)
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		@autoreleasepool {
			if (L10nLoad()) L10nHook();
		}
	});
}

// ---- for the launcher's Settings › Language (2026-10-31)
extern "C" NSArray<NSDictionary *> *compat_L10nLanguages(void) { return L10nLanguages(); }
// 2026-11-02 (game batch 120; the user: Chinese "for online map blips and online work stuff"): the game's own texts (the
// sandbox's objectives, feed lines, bars, blip names: cheat.cpp MacportL10n) in the translation in use, from its "game"
// texts as the launcher's are matched; the text itself without one. The game's thread asks; answers are kept (5000 at
// most: a caller uses the pointer before it asks again)
extern "C" __attribute__((visibility("default"))) const char *compat_L10nGame(const char *text)
{
	if (!s_loaded || !text || !text[0]) return text;
	static std::mutex s_gameLock;
	static std::unordered_map<std::string, std::string> *s_game = new std::unordered_map<std::string, std::string>;
	std::lock_guard<std::mutex> hold(s_gameLock);
	auto it = s_game->find(text);
	if (it == s_game->end())
	{
		if (s_game->size() > 5000) s_game->clear();
		@autoreleasepool
		{
			NSString *s = [NSString stringWithUTF8String:text];
			NSString *t = s ? L10nText(s, 0) : nil;
			it = s_game->emplace(text, t && ![t isEqualToString:s] ? std::string(t.UTF8String ?: "") : std::string()).first;
		}
	}
	return it->second.empty() ? text : it->second.c_str();
}
extern "C" NSString *compat_L10nFolder(void) { return L10nFolder(); }
extern "C" NSString *compat_L10nChoice(void) { return [NSUserDefaults.standardUserDefaults stringForKey:kL10nChoice] ?: @""; }
extern "C" NSString *compat_L10nInUse(void) { return s_loaded; }	// what Automatic came to (nil: English)
// 2026-11-08 (the user: the free-forever note in Chinese only when the language is Chinese, and "should not be changable via the
// community translations cause of ill intent"): whether the text in use is Chinese, judged by its words. What a translation file
// says about its own language isn't trusted, so a fake one can't choose which of the two sealed notes shows (freenotice.mm).
extern "C" int compat_L10nShowsChinese(void)
{
	int total = 0, han = 0, kana = 0;
	for (NSString *text in s_exact.allValues)
	{
		bool hasHan = false, hasKana = false;
		for (NSUInteger i = 0; i < text.length; i++)
		{
			const unichar c = [text characterAtIndex:i];
			hasHan |= c >= 0x4E00 && c <= 0x9FFF;
			hasKana |= c >= 0x3040 && c <= 0x30FF;
		}
		total++;
		han += hasHan;
		kana += hasKana;
	}
	return total >= 8 && han * 2 >= total && kana * 10 < han;
}
// "" Automatic, "en" English, or a language's id: kept, and the tables made again (the main thread's; views already
// shown keep their text: the launcher makes its own again)
extern "C" void compat_L10nChoose(NSString *choice)
{
	if (choice.length) [NSUserDefaults.standardUserDefaults setObject:choice forKey:kL10nChoice];
	else [NSUserDefaults.standardUserDefaults removeObjectForKey:kL10nChoice];
	@autoreleasepool {
		if (L10nLoad()) L10nHook();
	}
	NSLog(@"[l10n] launcher's pick: %@ -> %@", choice.length ? choice : @"Automatic", s_loaded ?: @"English");
}
// The folder in Files with the English texts to translate in it (the app's launcher_template.json, made by
// tools/launcher_strings.py export --template): written when it's missing or the app's has changed
extern "C" void compat_L10nPrepareFolder(void)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	[fm createDirectoryAtPath:L10nFolder() withIntermediateDirectories:YES attributes:nil error:nil];
	NSString *mine = [NSBundle.mainBundle pathForResource:@"launcher_template" ofType:@"json"];
	if (!mine) mine = [[NSBundle.mainBundle.executablePath stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"launcher/launcher_template.json"];
	NSData *d = [NSData dataWithContentsOfFile:mine];
	if (!d.length) return;
	NSString *dst = [L10nFolder() stringByAppendingPathComponent:@"English texts to translate.json"];
	if (![[NSData dataWithContentsOfFile:dst] isEqualToData:d]) [d writeToFile:dst atomically:YES];
}

__attribute__((constructor)) static void L10nAtLoad(void)
{
	compat_L10nInstall();
}
