// The system's glyphs for characters the game's fonts lack (game batch 96, macOS and iOS).
//
// The game's Scaleform fonts cover Latin, Polish and Russian (font_lib_efigs: ~320 glyphs). A language mod's text in
// another script (Thai), or with letters the fonts lack (Romanian s and t with a comma, Vietnamese without its own
// fonts), drew empty boxes. GFx asks here for such a character (GFxFontFallbackMacport.cpp) and gets its outline from
// the font CoreText picks for it, as for any app (its cascade from the system font: Thonburi for Thai). Each character
// is shaped as a line of its own (CTLine): a font's character map gives a combining mark's stand-alone form (Thai
// vowels and tone marks over a dotted circle, with a full advance); shaped after a consonant it's the real mark, with
// no advance, placed from the end of the consonant as GFx's pen will be. A character the shaper draws as more than one
// glyph (Thai SARA AM: NIKHAHIT over the consonant, SARA AA after it) is one outline. Sizes are at 1024 units per em,
// as GFx's fonts; outlines go out in FreeType's form (26.6 fixed point, on / conic / cubic points, contour ends), which
// GFx's GFxFT2Helper turns into its glyph shapes.
#include <CoreText/CoreText.h>
#include <CoreFoundation/CoreFoundation.h>
#include <os/lock.h>
#include <stdlib.h>
#include <string.h>

struct compat_fallback_glyph
{
	void *font;					// the character's outline (Shape), kept for the process
	unsigned glyph;				// unused (0)
	float advance;
	float minX, minY, maxX, maxY;	// y up
};

namespace
{
struct Shape
{
	CGPathRef path;		// NULL: no system font has the character
	float advance;
	CGRect bounds;
};
}

static const CGFloat kEm = 1024;
static os_unfair_lock s_lock = OS_UNFAIR_LOCK_INIT;
static CTFontRef s_base[2];					// the system font, regular and bold
static CFMutableDictionaryRef s_shapes;		// (bold << 16 | code) -> Shape *

static CTFontRef BaseFont(bool bold)
{
	if (!s_base[bold])
		s_base[bold] = CTFontCreateUIFontForLanguage(bold ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem, kEm, NULL);
	return s_base[bold];
}

// What a character is shaped after, so it comes out as it is in text: a Thai vowel or tone mark (and SARA AM, which
// has one) after KO KAI, another script's combining mark after 'o'; 0 for a character that stands on its own
static UniChar Context(UniChar c)
{
	if (c >= 0x0E30 && c <= 0x0E4E)
		return c == 0x0E30 || c == 0x0E32 || (c >= 0x0E3F && c <= 0x0E46) ? 0 : 0x0E01;
	static CFCharacterSetRef s_marks = CFCharacterSetGetPredefined(kCFCharacterSetNonBase);
	return CFCharacterSetIsCharacterMember(s_marks, c) ? 'o' : 0;
}

static bool IsLastResort(CTFontRef font)
{
	CFStringRef name = CTFontCopyPostScriptName(font);
	const bool lastResort = name && CFStringCompare(name, CFSTR("LastResort"), 0) == kCFCompareEqualTo;
	if (name)
		CFRelease(name);
	return lastResort;
}

static CTLineRef Line(CTFontRef base, const UniChar *text, CFIndex n)
{
	CFStringRef str = CFStringCreateWithCharacters(NULL, text, n);
	const void *keys[] = { kCTFontAttributeName };
	const void *values[] = { base };
	CFDictionaryRef attributes = CFDictionaryCreate(NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFAttributedStringRef attributed = CFAttributedStringCreate(NULL, str, attributes);
	CTLineRef line = CTLineCreateWithAttributedString(attributed);
	CFRelease(attributed);
	CFRelease(attributes);
	CFRelease(str);
	return line;
}

static Shape *MakeShape(UniChar code, bool bold)
{
	Shape *shape = (Shape *)calloc(1, sizeof(Shape));
	CTFontRef base = BaseFont(bold);
	if (!base)
		return shape;
	UniChar text[2];
	CFIndex n = 0;
	const UniChar context = Context(code);
	if (context)
		text[n++] = context;
	text[n++] = code;
	const CFIndex at = n - 1;	// the character's index in the line
	// GFx draws the context's character on its own (its whole advance) and the pen is there: the shaper may narrow
	// it for the mark (KO KAI 620 -> 532, the mark 89) and the mark's place is measured from there
	CGFloat origin = 0;
	if (context)
	{
		CTLineRef alone = Line(base, text, 1);
		origin = CTLineGetTypographicBounds(alone, NULL, NULL, NULL);
		CFRelease(alone);
	}
	CTLineRef line = Line(base, text, n);
	const CGFloat width = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
	CFArrayRef runs = CTLineGetGlyphRuns(line);
	CGMutablePathRef path = CGPathCreateMutable();
	bool found = false, missing = false;
	for (CFIndex r = 0; r < CFArrayGetCount(runs); r++)
	{
		CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, r);
		CTFontRef font = (CTFontRef)CFDictionaryGetValue(CTRunGetAttributes(run), kCTFontAttributeName);
		const CFIndex count = CTRunGetGlyphCount(run);
		CGGlyph *glyphs = (CGGlyph *)malloc(count * sizeof(CGGlyph));
		CGPoint *positions = (CGPoint *)malloc(count * sizeof(CGPoint));
		CFIndex *indices = (CFIndex *)malloc(count * sizeof(CFIndex));
		CTRunGetGlyphs(run, CFRangeMake(0, 0), glyphs);
		CTRunGetPositions(run, CFRangeMake(0, 0), positions);
		CTRunGetStringIndices(run, CFRangeMake(0, 0), indices);
		for (CFIndex i = 0; i < count; i++)
		{
			if (indices[i] < at)
				continue;
			if (!font || !glyphs[i] || IsLastResort(font))
			{
				missing = true;
				continue;
			}
			found = true;
			const CGAffineTransform t = CGAffineTransformMakeTranslation(positions[i].x - origin, positions[i].y);
			CGPathRef glyphPath = CTFontCreatePathForGlyph(font, glyphs[i], &t);
			if (glyphPath)
			{
				CGPathAddPath(path, NULL, glyphPath);
				CGPathRelease(glyphPath);
			}
		}
		free(glyphs);
		free(positions);
		free(indices);
	}
	CFRelease(line);
	if (found && !missing)
	{
		shape->path = path;
		shape->advance = (float)(width - origin);	// a mark: none (rounding aside)
		if (shape->advance < 0.5f && shape->advance > -0.5f)
			shape->advance = 0.0f;
		shape->bounds = CGPathIsEmpty(path) ? CGRectZero : CGPathGetPathBoundingBox(path);
	}
	else
		CGPathRelease(path);
	return shape;
}

extern "C" __attribute__((visibility("default"))) bool compat_FallbackGlyph(unsigned short code, bool bold, compat_fallback_glyph *out)
{
	memset(out, 0, sizeof(*out));
	if (code < 0x20 || (code >= 0xD800 && code <= 0xDFFF))
		return false;
	os_unfair_lock_lock(&s_lock);
	if (!s_shapes)
		s_shapes = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
	const void *key = (const void *)(uintptr_t)((bold ? 0x10000u : 0u) | code);
	Shape *shape = (Shape *)CFDictionaryGetValue(s_shapes, key);
	if (!shape)
	{
		shape = MakeShape(code, bold);
		CFDictionarySetValue(s_shapes, key, shape);
	}
	os_unfair_lock_unlock(&s_lock);
	if (!shape->path)
		return false;
	out->font = shape;
	out->advance = shape->advance;
	out->minX = (float)CGRectGetMinX(shape->bounds);
	out->minY = (float)CGRectGetMinY(shape->bounds);
	out->maxX = (float)CGRectGetMaxX(shape->bounds);
	out->maxY = (float)CGRectGetMaxY(shape->bounds);
	return true;
}

namespace
{
struct Outline
{
	int *xy;
	char *tags;
	short *ends;
	int maxPoints, maxContours;
	int points, contours;
	int first;		// the open contour's first point, -1 if none
};
}

static void Add(Outline &o, CGPoint p, char tag)
{
	if (o.points < o.maxPoints)
	{
		o.xy[2 * o.points] = (int)lround(p.x * 64);
		o.xy[2 * o.points + 1] = (int)lround(p.y * 64);
		o.tags[o.points] = tag;
	}
	o.points++;
}

static void Close(Outline &o)
{
	if (o.first < 0)
		return;
	// FreeType's contours close themselves: a last on-curve point on the first one is dropped
	if (o.points - o.first > 1 && o.points <= o.maxPoints && o.tags[o.points - 1] == 1 &&
		o.xy[2 * (o.points - 1)] == o.xy[2 * o.first] && o.xy[2 * (o.points - 1) + 1] == o.xy[2 * o.first + 1])
		o.points--;
	if (o.points - o.first < 2)
		o.points = o.first;	// a lone move: no contour
	else
	{
		if (o.contours < o.maxContours)
			o.ends[o.contours] = (short)(o.points - 1);
		o.contours++;
	}
	o.first = -1;
}

static void Element(void *info, const CGPathElement *e)
{
	Outline &o = *(Outline *)info;
	switch (e->type)
	{
	case kCGPathElementMoveToPoint:
		Close(o);
		o.first = o.points;
		Add(o, e->points[0], 1);
		break;
	case kCGPathElementAddLineToPoint:
		Add(o, e->points[0], 1);
		break;
	case kCGPathElementAddQuadCurveToPoint:
		Add(o, e->points[0], 0);
		Add(o, e->points[1], 1);
		break;
	case kCGPathElementAddCurveToPoint:
		Add(o, e->points[0], 2);
		Add(o, e->points[1], 2);
		Add(o, e->points[2], 1);
		break;
	case kCGPathElementCloseSubpath:
		Close(o);
		break;
	}
}

// The character's outline (font: compat_FallbackGlyph's): points (x, y pairs, 26.6 fixed point at 1024 units per em,
// y up, from the pen), their tags (1 on the curve, 0 a quadratic control point, 2 a cubic one) and each contour's last
// point. Returns the number of points and sets *contours; when they don't fit in maxPoints / maxContours nothing past
// those is written, and the call is made again with room for the counts returned.
extern "C" __attribute__((visibility("default"))) int compat_FallbackOutline(void *font, unsigned glyph, int *xy, char *tags, short *ends,
	int maxPoints, int maxContours, int *contours)
{
	(void)glyph;
	*contours = 0;
	const Shape *shape = (const Shape *)font;
	if (!shape || !shape->path)
		return 0;
	Outline o = { xy, tags, ends, maxPoints, maxContours, 0, 0, -1 };
	CGPathApply(shape->path, &o, Element);	// a CGPath is immutable: safe from any thread
	Close(o);
	*contours = o.contours;
	return o.points;
}
