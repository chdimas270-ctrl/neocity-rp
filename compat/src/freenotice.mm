// The "free forever" note for the game's loading screen (bootlogo.mm; macport/free_notice.h): opened once, kept in memory only.
// 2026-11-08 (the user): the loading screen only, not the launcher; Chinese when the language in use is Chinese, English otherwise.
// Community translations can't touch it: the words are sealed in the binary and aren't in any translation table, the loading screen
// draws them on a CATextLayer (the translation hooks are on the text views), and which of the two shows is decided from the words of
// the translation in use, not from what its file claims to be (compat_L10nShowsChinese).
// 2026-11-10 (the user, from a Chinese player: a "free forever" reminder with the project's page, the first time the launcher opens):
// the sealed text also has the reminder's title and the words before its link (make_free_notice.py's TEXT: pairs of English and
// Chinese lines), and l10n.mm leaves any text with sealed words in it as it is (compat_FnSealedIn), so the launcher can show them in
// its own text views.
#import <Foundation/Foundation.h>
#include <macport/free_notice.h>

#define HIDDEN extern "C" __attribute__((visibility("hidden")))
extern "C" int compat_L10nShowsChinese(void);	// l10n.mm

static NSArray<NSString *> *s_lines;	// the sealed text's lines
static int s_ok;
static void OpenNow()
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		char text[MPFN_LEN + 1];
		s_ok = mpfn_open(text, sizeof text);
		s_lines = [(@(text) ?: @"") componentsSeparatedByString:@"\n"];
	});
}
// A pair's line in the language in use: 0 the note, 1 the reminder's title, 2 the words before its link. "" when the text has no
// such pair (a reserve copy that was altered too); the note's English line when it has no Chinese one.
static NSString *Part(int part)
{
	OpenNow();
	const NSUInteger at = (NSUInteger)part * 2 + (compat_L10nShowsChinese() ? 1 : 0);
	if (at < s_lines.count) return s_lines[at];
	return part == 0 && s_lines.count ? s_lines[0] : @"";
}
HIDDEN NSString *compat_FnLine(void) { return Part(0); }
HIDDEN NSString *compat_FnPart(int part) { return Part(part); }	// 2026-11-10: the launcher's reminder
HIDDEN int compat_FnOk(void) { OpenNow(); return s_ok; }
// 2026-11-10: whether a text has sealed words in it, in any case (the launcher shows some texts in capitals). l10n.mm then leaves it as
// it is: a translation file can't reword the note or the reminder, not even one that has their words as its keys.
HIDDEN int compat_FnSealedIn(NSString *s)
{
	if (!s.length) return 0;
	OpenNow();
	for (NSString *line in s_lines)
		if (line.length && [s rangeOfString:line options:NSCaseInsensitiveSearch].location != NSNotFound) return 1;
	return 0;
}
