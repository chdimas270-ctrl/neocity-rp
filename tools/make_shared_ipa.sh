#!/bin/bash
# The anonymous IPA for others to sign with their own account (first made by hand 2026-10-16, this script 2026-10-17):
# build-ios/GTA5 + a libgtacompat compiled without home folder paths + ~/gtamac/ios/dxmt, with none of the developer's
# identity in it (signatures, provisioning profile, team ID in the bundle ID, home folder paths, debug maps, image
# metadata; the launcher had no GitHub/Discord links 2026-10-26 to 11-03; its Discord link is back, kept scrambled in
# libgtacompat (launcher.mm CommunityLink), so the discord.gg scan below still finds no plain one). The app is signed ad hoc, only so that GTA5 carries the
# increased-memory-limit entitlement: signing tools that keep the app's own entitlements (AltStore/SideStore,
# Sideloadly) then ask for the higher memory limit, which a free account may have.
# Usage: [MIN_IOS=18.0] tools/make_shared_ipa.sh [out.ipa]   (default ~/gtamac/GTAV-unsigned.ipa; the old one is kept as .bak)
#   MIN_IOS: the bundle's MinimumOSVersion when DXMT was built for a later iOS than ios/Info.plist says
#   GTA5_BIN: the game binary to bundle instead of build-ios/GTA5 (a rollback: one taken out of an earlier IPA)
#   RELEASE_DATE: the release's day, YYYYMMDD (default: the day the newer of GTA5 and build-ios's libgtacompat was built)
#   METAL=1: the native Metal renderer's build (NATIVE_METAL.md, 2026-11-11): build-ios-metal's GTA5 and libgtacompat
#     (compiled from its build.ninja, -DMACPORT_METAL=1) and only DXMT's winemetal.dylib (its shader converter). A test IPA:
#     give it an out.ipa of its own, so the release's GTAV-unsigned.ipa isn't moved to .bak. Also libgtamsl.dylib, the MSL
#     route's converter for iOS 16/17 (tools/build_gtamsl.sh ios; NATIVE_METAL.md "The MSL route")
set -euo pipefail
P=$(cd "$(dirname "$0")/.." && pwd)
OUT=${1:-$HOME/gtamac/GTAV-unsigned.ipa}
DXMT=${DXMT_DIR:-$HOME/gtamac/ios/dxmt}
BUILD=build-ios
[ -z "${METAL:-}" ] || BUILD=build-ios-metal
export BUILD
ME=$(basename "$HOME")
W=$(mktemp -d "${TMPDIR:-/tmp}/sharedipa.XXXXXX")
echo "work in $W"

# ---- libgtacompat compiled as build-ios's build.ninja does, with the source and home paths mapped away
cp -R "$P/compat/src" "$W/compat_src"
python3 - "$P" "$W" <<'EOF'
import os, re, shlex, subprocess, sys
P, W = sys.argv[1], sys.argv[2]
nin = open(os.path.join(P, os.environ.get("BUILD", "build-ios"), "build.ninja")).read()
objs = []
for m in re.finditer(r"build (\S*/obj/compat/(\S+)\.o): (cxx|cc) (\S+)[^\n]*\n((?:  [^\n]+\n)*)", nin):
    src = os.path.join(W, "compat_src", os.path.basename(m.group(4)))
    flags = shlex.split(re.search(r"flags = ([^\n]+)", m.group(5)).group(1))
    obj = os.path.join(W, m.group(2) + ".o")
    cc = "clang++" if m.group(3) == "cxx" else "clang"
    home = os.path.expanduser("~")
    cmd = ["xcrun", cc] + flags + ["-ffile-prefix-map=%s=/src" % W, "-ffile-prefix-map=%s=/src" % P,
                                   "-ffile-prefix-map=%s=/Users/user" % home, "-c", src, "-o", obj]
    subprocess.run(cmd, check=True)
    objs.append(obj)
m = re.search(r"build \S*/libgtacompat\.dylib: link [^\n]*\n((?:  [^\n]+\n)*)", nin)
flags = shlex.split(re.search(r"flags = ([^\n]+)", m.group(1)).group(1))
post = shlex.split(re.search(r"post = ([^\n]+)", m.group(1)).group(1))
subprocess.run(["xcrun", "clang++"] + flags + objs + post + ["-o", os.path.join(W, "libgtacompat.dylib")], check=True)
print("compat:", len(objs), "objects")
EOF

# ---- the bundle
A="$W/Payload/GTAV.app"
mkdir -p "$A/Frameworks"
cp "${GTA5_BIN:-$P/$BUILD/GTA5}" "$A/GTA5"
chmod +x "$A/GTA5"
cp "$P/ios/Info.plist" "$A/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.macport.gtav" "$A/Info.plist"
[ -z "${MIN_IOS:-}" ] || /usr/libexec/PlistBuddy -c "Set :MinimumOSVersion $MIN_IOS" "$A/Info.plist"
# 2026-10-31: the release's day: the library's own
# file date came out a day off on phones in other time zones (the zip keeps times without one)
RELEASE_DATE=${RELEASE_DATE:-$(date -r "$(stat -f %m "${GTA5_BIN:-$P/$BUILD/GTA5}" "$P/$BUILD/libgtacompat.dylib" | sort -n | tail -1)" +%Y%m%d)}
/usr/libexec/PlistBuddy -c "Add :MacportBuildDate string $RELEASE_DATE" "$A/Info.plist"
echo "release date $RELEASE_DATE"
cp "$P"/ios/icon/* "$A/"
# 2026-11-13 (batch 153): the pictures must be as compat's seal has them, or the release refuses to Play
python3 "$P/tools/make_launcher_seal.py" --check || { echo "the launcher seal is out of date: python3 tools/make_launcher_seal.py, rebuild compat"; exit 1; }
cp "$P"/ios/launcher/* "$A/"
printf "APPL????" > "$A/PkgInfo"
if [ -n "${METAL:-}" ]; then	# DXMT's shader converter (winemetal) and the MSL route's; 2026-11-14 (the launcher's
	# Renderer row, DXMT / Metal (BETA)): DXMT itself too, so DXMT_DIR needs all four of its dylibs
	[ -f "$P/$BUILD/libgtamsl.dylib" ] || { echo "no $BUILD/libgtamsl.dylib (tools/build_gtamsl.sh ios)"; exit 1; }
	for f in d3d11 dxgi d3d10core winemetal; do
		[ -f "$DXMT/$f.dylib" ] || { echo "no $DXMT/$f.dylib: the Metal build carries DXMT too (DXMT_DIR with all four)"; exit 1; }
	done
	cp "$W/libgtacompat.dylib" "$DXMT/d3d11.dylib" "$DXMT/dxgi.dylib" "$DXMT/d3d10core.dylib" "$DXMT/winemetal.dylib" \
	   "$P/$BUILD/libgtamsl.dylib" "$A/Frameworks/"
	# the pipeline warm-up's list (NATIVE_METAL.md "Shaders ahead of time"): hashes and pipeline states, no game bytes
	if [ -f "$P/ios/metal_pipelines.txt" ]; then cp "$P/ios/metal_pipelines.txt" "$A/"; else echo "no ios/metal_pipelines.txt: no pipeline warm-up"; fi
	# 2026-11-16 (iOS 15, NATIVE_METAL.md "iOS 15"): the shader pack (the game's programs as SPIR-V, tools/dxbc2msl --pack):
	# below iOS 16 the MSL route takes every shader from it (airconv's winemetal.dylib can't load there); on iOS 16-17 it
	# spares the route converting and keeping the DXBC. PACK=<file> (default build-ios-metal/metal_shaders.pack: since 17 Nov
	# with the MSL route's functions precompiled for iOS (tools/dxbc2msl --ios --precompile, NATIVE_METAL.md "Precompiled
	# shaders"); else build-metal/metal_shaders.pack, whose SPIR-V is the same); a MinimumOSVersion below 16 needs it
	if [ -z "${PACK:-}" ]; then PACK=$P/build-ios-metal/metal_shaders.pack; [ -f "$PACK" ] || PACK=$P/build-metal/metal_shaders.pack; fi
	if [ -f "$PACK" ]; then cp "$PACK" "$A/metal_shaders.pack"; echo "shader pack: $(stat -f %z "$PACK") bytes"
	else
		minos0=$(/usr/libexec/PlistBuddy -c "Print :MinimumOSVersion" "$A/Info.plist")
		[ "${minos0%%.*}" -ge 16 ] || { echo "no shader pack ($PACK): iOS $minos0 needs it (tools/dxbc2msl --pack)"; exit 1; }
		echo "no shader pack: the MSL route converts the DXBC (airconv parses it)"
	fi
else cp "$W/libgtacompat.dylib" "$DXMT/d3d11.dylib" "$DXMT/dxgi.dylib" "$DXMT/d3d10core.dylib" "$DXMT/winemetal.dylib" "$A/Frameworks/"; fi
# 2026-11-03 (game batch 123): the ScriptHook add-on (ScriptHookV.dylib, Menyoo.shv.dylib, the .NET runtime's libraries:
# addons/scripthook/build.py ios stages them), loaded only when the ScriptHook pack is imported; NO_ADDON=1 leaves it out
ADDON=${ADDON_DIR:-$P/addons/scripthook/out/ios/frameworks}
if [ -z "${NO_ADDON:-}" ]; then
	[ -f "$ADDON/ScriptHookV.dylib" ] && [ -f "$ADDON/libmonosgen-2.0.dylib" ] || { echo "no add-on in $ADDON (build it: python3 addons/scripthook/build.py ios; or NO_ADDON=1)"; exit 1; }
	cp "$ADDON"/*.dylib "$A/Frameworks/"
	echo "add-on: $(ls "$ADDON" | tr '\n' ' ')"
fi

# ---- scrub: signatures and debug maps, home folder paths (same length), image metadata
for f in "$A/GTA5" "$A"/Frameworks/*.dylib; do
	codesign --remove-signature "$f" 2>/dev/null || true
	strip -S "$f"
done
python3 - "$A" "$ME" <<'EOF'
import os, struct, sys
A, me = sys.argv[1], sys.argv[2]
old, new = ("/Users/%s/" % me).encode(), ("/Users/%s/" % ("u" * len(me) if me != "user" else "x" * len(me))).encode()
for root, _, files in os.walk(A):
    for n in files:
        p = os.path.join(root, n)
        d = open(p, "rb").read()
        out = d
        if n.lower().endswith((".jpg", ".jpeg")) and d[:2] == b"\xff\xd8":	# drop APP1 (EXIF/XMP) and APP13 (Photoshop)
            o, i = bytearray(d[:2]), 2
            while i + 4 <= len(d) and d[i] == 0xFF and d[i + 1] not in (0xDA, 0xD9):
                seg = struct.unpack(">H", d[i + 2:i + 4])[0]
                if d[i + 1] not in (0xE1, 0xED): o += d[i:i + 2 + seg]
                i += 2 + seg
            out = bytes(o) + d[i:]
        elif n.lower().endswith(".png") and d[:8] == b"\x89PNG\r\n\x1a\n":	# drop eXIf, tEXt, iTXt, zTXt
            o, i = bytearray(d[:8]), 8
            while i + 8 <= len(d):
                ln = struct.unpack(">I", d[i:i + 4])[0]
                typ = d[i + 4:i + 8]
                if typ not in (b"eXIf", b"tEXt", b"iTXt", b"zTXt"): o += d[i:i + 12 + ln]
                i += 12 + ln
            out = bytes(o)
        out = out.replace(old, new)
        if out != d:
            open(p, "wb").write(out)
            print("scrubbed", os.path.relpath(p, A), len(d) - len(out), "bytes less" if len(out) != len(d) else "(paths)")
EOF

# ---- ad-hoc signature: the frameworks, then the app with only the memory entitlement
cat > "$W/entitlements.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.developer.kernel.increased-memory-limit</key>
	<true/>
</dict>
</plist>
EOF
for f in "$A"/Frameworks/*.dylib; do codesign -s - -f "$f"; done
codesign -s - -f --entitlements "$W/entitlements.plist" "$A"

# ---- checks: nothing personal left, shaders loadable on the minimum iOS, the entitlement there
minos=$(/usr/libexec/PlistBuddy -c "Print :MinimumOSVersion" "$A/Info.plist")
bad=0
for pat in "/Users/$ME" "$(id -F 2>/dev/null || echo __none__)" discord.gg \
           "$(git -C "$P" config user.email 2>/dev/null || echo __none__)"; do
	[ -n "$pat" ] || continue
	if grep -rl -a -i -F -- "$pat" "$A" >/dev/null 2>&1; then echo "FOUND '$pat' in:"; grep -rl -a -i -F -- "$pat" "$A"; bad=1; fi
done
for f in "$A"/Frameworks/*.dylib; do
	floor=${minos%%.*}
	# 2026-11-16: DXMT's libraries (and airconv's winemetal) are loaded only from iOS 16 on (the launcher's Renderer row and
	# mtl_core.mm OldOs keep iOS 15 on the native renderer's MSL route), so their shaders may be iOS 16's
	case "$(basename "$f")" in d3d11.dylib|dxgi.dylib|d3d10core.dylib|winemetal.dylib) [ "$floor" -ge 16 ] || floor=16;; esac
	for t in $(strings -a "$f" | grep -o 'air64_v[0-9]*-apple-ios[0-9.]*' | sort -u); do
		v=${t##*ios}; [ "${v%%.*}" -le "$floor" ] || { echo "$(basename "$f"): $t is newer than iOS $floor"; bad=1; }
	done
done
codesign -d --entitlements - "$A" 2>&1 | grep -q increased-memory-limit || { echo "entitlement missing"; bad=1; }
[ $bad = 0 ] || { echo "not packed: see above ($W)"; exit 1; }

# ---- pack
[ -f "$OUT" ] && mv -f "$OUT" "$OUT.bak"
(cd "$W" && zip -qrX "$OUT" Payload)
ls -la "$OUT"
echo "minimum iOS $minos; GTA5 entitlements:"
codesign -d --entitlements - "$A/GTA5" 2>&1 | grep -A1 "Key\]" || true
rm -rf "$W"
