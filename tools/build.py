"""macOS arm64 build of the game from projects_release.json: on Windows with clang 19 + ld64.lld (cross), on a Mac
with Xcode's clang, libtool and ld.

  python build.py gen [--syntax] [--only PROJ ...]   write build/build.ninja
  python build.py build [ninja args...]              gen + run ninja
  python build.py tu FILE                            print the compile command for one TU

GTA_PLATFORM=ios builds the iPhone version instead (iPhoneOS SDK, MACPORT_IOS=1 on top of RSG_MACOS, build-ios/).
GTA_PLATFORM=android builds arm64 Android with the NDK (MACPORT_ANDROID=1 + MACPORT_IOS=1 on top of RSG_MACOS, build-android/);
see ANDROID.md.
GTA_RENDERER=metal builds the game with the native Metal renderer instead of DXMT (MACPORT_METAL=1, build-metal/; with
GTA_PLATFORM=ios build-ios-metal/); see NATIVE_METAL.md. Without it the build is the DXMT one, unchanged, for A/B tests.

The PC tree paths in projects_release.json are remapped to macport/src (the port's own copy).
Each project becomes a static library; `game` links them into build/GTA5 (Mach-O arm64).
"""
import argparse
import glob
import json
import ntpath
import os
import re
import shlex
import shutil
import subprocess
import sys

MAC_HOST = sys.platform == "darwin"     # building on the Mac itself (Xcode's toolchain) instead of cross from Windows
PORT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
# projects_release.json was generated from the PC tree: its paths are Windows paths under PC_SRC (read with ntpath)
PC_SRC = r"F:\gtav_lightbuild\gta v source code\gta5\src\dev_ng"
SRC = os.path.join(PORT, "src")
# GTA_PLATFORM=ios: the iPhone build, from the same sources (MACPORT_IOS=1 on top of RSG_MACOS; UIKit instead of AppKit;
# rage's own RSG_IOS stays 0: it selects iOS companion-app networking).
PLATFORM = os.environ.get("GTA_PLATFORM", "macos")
IOS = PLATFORM == "ios"
ANDROID = PLATFORM == "android"     # a phone build too (MACPORT_IOS=1 for the game), but with the NDK and without Apple's SDKs
# GTA_X86_MATH=1 (experiment): x86 float behaviour - sse2neon's exact SSE emulation (x86 NaN rules in min/max and
# masked dot products, refined rcp/rsqrt) and no multiply-add fusing (the x64 MSVC build has no FMA). Own build dir.
X86_MATH = os.environ.get("GTA_X86_MATH") == "1"
# 2026-11-10, NATIVE_METAL.md: GTA_RENDERER=metal, the native Metal renderer (Mac first; DXMT stays the default, for A/B tests)
RENDERER = os.environ.get("GTA_RENDERER", "dxmt")
if RENDERER not in ("dxmt", "metal"):
    sys.exit("GTA_RENDERER is dxmt (the default) or metal, not " + RENDERER)
METAL = RENDERER == "metal"
if METAL and ANDROID:
    sys.exit("GTA_RENDERER=metal is for the Apple builds (NATIVE_METAL.md); Android keeps DXVK")
# 2026-11-14, NATIVE_METAL.md "The native backend" N2: GTA_MRT=<n> builds the Metal flavour with RAGE's n sub-render
# threads (MULTIPLE_RENDER_THREADS, the consoles' 4; 0 on PC as shipped) into its own folder (build-metal-mrt /
# build-ios-metal-mrt), for testing beside the single-thread build
MRT = int(os.environ.get("GTA_MRT", "0") or "0")
if MRT and not METAL:
    sys.exit("GTA_MRT is for the Metal flavour (GTA_RENDERER=metal)")
# 2026-11-11: the iPhone's Metal flavour builds into build-ios-metal, never over the DXMT iPhone build's build-ios
BUILD = os.path.join(PORT, ("build-android" if ANDROID else ("build-ios-metal" if METAL else "build-ios") if IOS else "build-metal" if METAL else "build") + ("-mrt" if MRT else "") + ("-x86math" if X86_MATH else ""))
if ANDROID:
    sys.path.insert(0, os.path.join(PORT, "tools", "android"))
    import ndk_env
    import gen_touch_tables
    gen_touch_tables.generate()		# the iOS touch layouts, for compat/src/android/touch_core.cpp
    CLANG, CLANG_C, AR, SDK = ndk_env.CLANGXX, ndk_env.CLANG, ndk_env.AR, ndk_env.SYSROOT
elif MAC_HOST:
    def _xcrun(*a):
        return subprocess.check_output(["xcrun"] + list(a), universal_newlines=True).strip()
    CLANG = _xcrun("--find", "clang++")
    CLANG_C = _xcrun("--find", "clang")
    AR = _xcrun("--find", "libtool")
    SDK = _xcrun("--sdk", "iphoneos" if IOS else "macosx", "--show-sdk-path")
else:
    LLVM = r"C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Tools\Llvm\x64\bin"
    CLANG = os.path.join(LLVM, "clang++.exe")
    CLANG_C = os.path.join(LLVM, "clang.exe")
    AR = os.path.join(LLVM, "llvm-ar.exe")
    SDK = os.path.join(PORT, "sdk", "iPhoneOS.sdk" if IOS else "MacOSX.sdk")
# Windows: LLVM's ld64.lld; on the Mac Apple's ld (which has no --error-limit)
LLD_FLAGS = ["-fuse-ld=lld", "-Wl,--error-limit=0"] if ANDROID or not MAC_HOST else []
# 2026-11-16 (the user: "also support for ios 15"): the iPhone build targets iOS 15.0 (was 16.3, for airconv's libc++; airconv
# lives in winemetal.dylib, which the native renderer loads only from iOS 16 on: mtl_core.mm OldOs)
TARGET = ndk_env.TARGET if ANDROID else "arm64-apple-ios15.0" if IOS else "arm64-apple-macos14.0"
SYSROOT_FLAGS = [f"--sysroot={SDK}"] if ANDROID else ["-isysroot", SDK]
# iOS 26+ SDKs keep UIKit's UIUtilities in System/Library/SubFrameworks, which only Apple's clang searches by itself.
PLATFORM_DEFINES = ["-DMACPORT_IOS=1", "-iframework", os.path.join(SDK, "System", "Library", "SubFrameworks")] if IOS else []
ANDROID_SHIM = os.path.join(PORT, "compat", "src", "android", "shim")      # <mach/mach.h> and friends for the shared compat code
if ANDROID:
    PLATFORM_DEFINES = ["-DMACPORT_IOS=1", "-DMACPORT_ANDROID=1", "-fPIC",
                        "-fsigned-char",   # plain char is signed on x86 and Apple arm64, unsigned on Android: atDataHash adds chars, so every PSO checksum came out wrong
                        "-include", os.path.join(PORT, "compat", "src", "android", "android_prefix.h"),
                        # 2026-11-25: no home folder in
                        # __FILE__ strings or line tables. The tree becomes "macport", anything else under the home (the NDK) "~".
                        # Clang 21 lets the later map win in debug info, so the tree's comes last. make_apk.py checks the result.
                        "-ffile-prefix-map=" + os.path.expanduser("~") + "=~", "-ffile-prefix-map=" + PORT + "=macport"]
if METAL:
    PLATFORM_DEFINES = PLATFORM_DEFINES + ["-DMACPORT_METAL=1"] + ([f"-DMACPORT_MRT={MRT}"] if MRT else [])

COMPAT_INC = [
    os.path.join(PORT, "compat", "include"),
    os.path.join(PORT, "external", "sse2neon"),
    os.path.join(PORT, "external", "dxmt", "include", "native", "windows"),
    os.path.join(PORT, "external", "dxmt", "include", "native", "directx"),
]

if ANDROID:
    COMPAT_INC.insert(0, ANDROID_SHIM)
# Windows-only defines from the vcxprojs that must not reach the macOS build.
DROP_DEFINES = {"WIN32", "WIN64", "_WINDOWS", "_WIN32", "_WIN64", "__VS2012"}
# Include dirs of Windows-only SDKs (the QuickTime SDK's strings.h etc. would shadow libc's).
DROP_INCLUDE_KEYS = ("qtsdk",)
# Sources not built for macOS: portcullis (PC anti-cheat client).
DROP_SOURCE_KEYS = ("portcullis", "_unity_ragesec_")   # + RageSec anti-cheat (USE_RAGESEC is 0 on macOS)
# macOS-only sources added to a project (paths relative to macport/src).
EXTRA_SOURCES = {
    "RageAudio": ["rage/base/src/audiohardware/device_macos.cpp", "rage/base/src/audiohardware/decoder_opus.cpp"],
    "RageFramework": ["rage/framework/src/video/mediadecoder_macos.cpp"],
    # batch 96: the system's glyphs for characters the game's fonts lack (FreeType's outline helper, no FreeType)
    "ScaleformGfx": ["rage/scaleform/Src/GKernel/GThreads_macos.cpp", "rage/scaleform/Src/GFxPlayer/GFxFT2Helper.cpp",
                     "rage/scaleform/Src/GFxPlayer/GFxFontFallbackMacport.cpp"],
}

if METAL:       # NATIVE_METAL.md: the D3D11 objects over Metal, in the renderer's own project (MACPORT_METAL builds only)
    EXTRA_SOURCES["RageGraphics"] = EXTRA_SOURCES.get("RageGraphics", []) + ["rage/base/src/grcore/metal/mtl_d3d11.cpp"]
if ANDROID:     # the exported entry point of libgta5.so
    EXTRA_SOURCES["RageCore"] = EXTRA_SOURCES.get("RageCore", []) + ["../compat/src/android/game/libgta5_entry.cpp"]
    EXTRA_SOURCES["RageAudio"] = EXTRA_SOURCES["RageAudio"] + ["../compat/src/android/game/asio_stub.cpp"]

COMMON_FLAGS = [
    f"--target={TARGET}",
] + SYSROOT_FLAGS + [
    "-fms-extensions",            # __declspec, __int64, __pragma, MS anonymous structs
    "-fms-volatile",              # MSVC /volatile:ms: volatile loads acquire, stores release (ldapr/stlr). rage's
                                  # lock-free code publishes data through volatile flags, which x86 gets for free
    "-fdelayed-template-parsing", # like MSVC: template bodies are checked when instantiated
    "-fshort-wchar",              # rage needs sizeof(wchar_t)==2 (as on Windows and Orbis); compat supplies 16-bit wcs*
    "-fno-exceptions",            # vcxproj ExceptionHandling=False
    "-fno-strict-aliasing",       # MSVC never relied on it; the code doesn't respect it
    "-fwrapv",
    "-fno-delete-null-pointer-checks",
    "-fno-math-errno",
    "-ffp-contract=off" if X86_MATH else "-ffp-contract=on",
    "-fvisibility=hidden",
    "-O2",
    "-gline-tables-only",
    "-Wno-everything",            # the PC code is /W4 MSVC-clean, not clang-clean; errors still stop us
    "-Werror=return-type",
    "-ferror-limit=50",
] + PLATFORM_DEFINES + ([f"-DSSE2NEON_PRECISE_{k}=1" for k in ("MINMAX", "DIV", "SQRT", "DP")] if X86_MATH else [])
CXX_FLAGS = ["-std=gnu++14", "-frtti"]
C_FLAGS = ["-std=gnu11"]

COMPAT_SRC = os.path.join(PORT, "compat", "src")
COMPAT_FLAGS = [
    f"--target={TARGET}"] + SYSROOT_FLAGS + [
    "-fms-extensions", "-fshort-wchar", "-fno-exceptions", "-fno-strict-aliasing",
    "-O2", "-gline-tables-only", "-std=gnu++17", "-DNOMINMAX",
    "-Wno-everything", "-Werror=return-type",
] + PLATFORM_DEFINES + ([f for i in (ANDROID_SHIM, os.path.join(PORT, "compat", "src", "android")) for f in ("-isystem", i)] if ANDROID else []) + [f for i in COMPAT_INC for f in ("-isystem", i)]
# The window/event backend: AppKit on macOS, UIKit on iOS (both behind macwin.h). 2026-10-28: the launcher and the
# trainer on the Mac too: launcher.mm and cheatmenu.mm keep their UIKit screens for iOS and #include their AppKit ones
# (launcher_mac.mm, cheatmenu_mac.mm) on macOS, so those two are never built on their own.
COMPAT_INCLUDED = {"launcher_mac.mm", "cheatmenu_mac.mm", "creator_mac.mm", "creator_ios.mm"}
COMPAT_SKIP = ({"user32_cocoa.mm"} if IOS else {"user32_uikit.mm", "touchpad.mm", "hudpanel.mm", "padfocus.mm"}) | COMPAT_INCLUDED
# Android: no Objective-C at all; the replacements live in compat/src/android (ANDROID.md). The .cpp files below use Core Audio / AudioToolbox.
ANDROID_COMPAT_SKIP = {"macaudio.cpp", "mediafile.cpp", "exceptions.cpp"}
COMPAT_FILE_FLAGS = {
    "wchar16.cpp": ["-fno-builtin"],    # its loops must not become calls to the functions they implement
    # 2026-10-27: DXMT's ETC2/EAC encoders and BC decoders for the launcher's IMPORT MOD (namespace renamed)
    "modtex.cpp": ["-I", os.path.join(PORT, "patches", "dxmt", "files")],
    "modtex_bcn.cpp": ["-I", os.path.join(PORT, "patches", "dxmt", "files")],
}
# AVFoundation, CoreMedia, CoreVideo: movie_apple.mm (the converted movies, batch 62); CoreText: fontfallback.mm (batch 96)
# CoreHaptics: macpad.mm's rumble (2026-11-05)
FRAMEWORKS = (["Foundation", "UIKit", "Metal", "QuartzCore", "AudioToolbox", "AVFoundation", "GameController", "CoreGraphics",
               "CoreFoundation", "IOKit", "CoreMedia", "CoreVideo", "CoreText", "CoreHaptics", "CoreMotion"] if IOS else
              ["Foundation", "AppKit", "Metal", "QuartzCore", "AudioToolbox", "CoreAudio", "GameController", "IOKit", "CoreFoundation",
               "AVFoundation", "CoreMedia", "CoreVideo", "CoreText", "CoreGraphics", "UniformTypeIdentifiers", "CoreHaptics"])	# UTType: the launcher's file pickers
# rage's replacement operator new/delete serve the game's code only (as with MSVC's per-module CRT):
# unexported, so dyld doesn't coalesce libc++, DXMT and the system frameworks onto rage's heap.
RAGE_ALLOC_SYMBOLS = ["__Znwm", "__Znam", "__ZdlPv", "__ZdaPv", "__ZdlPvm", "__ZdaPvm", "__Znwmm", "__Znamm",
                      "__ZnwmRKSt9nothrow_t", "__ZnamRKSt9nothrow_t", "__ZdlPvRKSt9nothrow_t", "__ZdaPvRKSt9nothrow_t"]
LINK_FLAGS = [
    f"--target={TARGET}", "-isysroot", SDK,
] + (["-lcompression"] if METAL else []) + LLD_FLAGS + [   # 2026-11-14: the native renderer's shader pack (LZFSE, mtl_core.mm)
    "-Wl,-dead_strip",
    "-Wl,-rpath,@executable_path", "-Wl,-rpath,@executable_path/../Frameworks", "-Wl,-rpath,@executable_path/Frameworks",
] + [f"-Wl,-unexported_symbol,{s}" for s in RAGE_ALLOC_SYMBOLS]
if ANDROID:     # libgta5.so exports only its entry point (the version script also keeps rage's operator new to itself)
    LINK_FLAGS = [f"--target={TARGET}"] + SYSROOT_FLAGS + LLD_FLAGS + [
        "-shared", "-Wl,-soname,libgta5.so", "-Wl,--gc-sections", "-Wl,--no-undefined", "-Wl,-z,max-page-size=16384", "-Wl,--build-id=sha1", "-Wl,-u,macport_android_game_main", "-Wl,--no-dependent-libraries",
        "-Wl,--version-script=" + os.path.join(PORT, "compat", "src", "android", "libgta5.map")]
# libgtacompat.dylib: the Win32 layer, a library of its own like Windows' system DLLs (its C++ allocations
# use libc++/malloc, it runs its initializers before the game's, and DXMT binds user32 to its exports).
COMPAT_LINK_FLAGS = [
    f"--target={TARGET}", "-isysroot", SDK, "-dynamiclib",
    "-Wl,-install_name,@rpath/libgtacompat.dylib",
    "-lz",                          # datapatch.cpp
] + ["-larchive"] + LLD_FLAGS  # 2026-10-27: launcher.mm's IMPORT MOD unpacks .rar / .7z downloads (the Mac's too since 2026-10-28)
if ANDROID:
    COMPAT_LINK_FLAGS = [f"--target={TARGET}"] + SYSROOT_FLAGS + LLD_FLAGS + [
        "-shared", "-Wl,-soname,libgtacompat.so", "-Wl,--gc-sections", "-Wl,--no-undefined", "-Wl,-z,max-page-size=16384", "-Wl,--build-id=sha1", "-lz"]
# After the inputs: a symbol both libgtacompat and a framework define (GetCurrentProcess is also a Carbon
# API in HIServices) must bind to libgtacompat, and the linker takes the first library that has it.
POST_LINK = [f for fw in FRAMEWORKS for f in ("-framework", fw)]
if ANDROID:
    POST_LINK = ["-landroid", "-llog", "-laaudio", "-ldl", "-lm"]


# Libraries the PC solution links prebuilt (from their own .sln); built here from source.
WOLFSSL_SOURCES = """aes arc4 asm asn async blake2b blake2s camellia chacha chacha20_poly1305 cmac coding compress cpuid
cryptocb curve25519 curve448 des3 dh dsa ecc ecc_fp eccsi ed25519 ed448 error falcon fe_448 fe_low_mem fe_operations
ge_448 ge_low_mem ge_operations hash hmac integer kdf logging md2 md4 md5 memory pkcs12 pkcs7 poly1305 pwdbased
random rc2 ripemd rsa sakke sha sha256 sha3 sha512 signature siphash sp_arm64 sp_c32 sp_c64 sp_int srp tfm
wc_encrypt wc_port wolfcrypt_first wolfcrypt_last wolfevent wolfmath""".split()
WOLFSSL_SSL_SOURCES = "crl internal keys ocsp ssl tls tls13 wolfio".split()


def synthetic_projects():
    join = ntpath.join      # PC-tree paths, remapped like the ones in projects_release.json
    rage = join(PC_SRC, "rage")
    wolf = join(rage, "3rdParty", "wolfssl")
    return [{
        "name": "wolfssl",
        "vcxproj": join(wolf, "wolfssl_2012.vcxproj"),
        "dir": wolf,
        "includes": [join(wolf, "wolfssl", "openssl"), join(wolf, "wolfssl"), wolf,
                     join(rage, "base", "src"), join(rage, "suite", "src"),
                     join(rage, "naturalmotion", "include"), join(rage, "naturalmotion", "src"),
                     join(rage, "script", "src"), join(rage, "framework", "src")],
        "defines": ["WOLFSSL_USER_SETTINGS", "_LIB", "NDEBUG", "RSG_GEN9=0"],
        "forced": [join(rage, "base", "src", "forceinclude", "win64_release.h")],
        "options": [], "openmp": False, "rtti": True, "exceptions": False,
        "sources": [{"file": join(wolf, "wolfcrypt", "src", n + ".c")} for n in WOLFSSL_SOURCES]
                 + [{"file": join(wolf, "src", n + ".c")} for n in WOLFSSL_SSL_SOURCES],
    }]


# libopus for audDecoderOpus (tools/patches_opus.py): external/opus at this tag, float build, plain C (no SIMD
# paths: decoding a few mono streams is cheap), sources as its makefiles list them.
OPUS_DIR = os.path.join(PORT, "external", "opus")
OPUS_TAG = "v1.3.1"     # the version of the opus.dll the PC game ships


def opus_projects():
    if not os.path.isdir(OPUS_DIR):
        sys.exit("external/opus is missing: run install_opus.sh (clones libopus %s)" % OPUS_TAG)
    lists = {}
    for mk in ("celt_sources.mk", "silk_sources.mk", "opus_sources.mk"):
        text = open(os.path.join(OPUS_DIR, mk)).read().replace("\\\n", " ")
        lists.update({m.group(1): m.group(2).split() for m in re.finditer(r"^(\w+)\s*=\s*(.*)$", text, re.M)})
    files = [f for key in ("CELT_SOURCES", "SILK_SOURCES", "SILK_SOURCES_FLOAT", "OPUS_SOURCES", "OPUS_SOURCES_FLOAT")
             for f in lists.get(key, [])]
    names = [os.path.basename(f) for f in files]
    if not files or len(set(names)) != len(names):     # objects are named after the file (objname)
        sys.exit("external/opus: unexpected source lists (%d files, duplicate names?)" % len(files))
    inc = [os.path.join(OPUS_DIR, *d.split("/")) for d in ("include", "celt", "silk", "silk/float", "src", "dnn")
           if os.path.isdir(os.path.join(OPUS_DIR, *d.split("/")))]
    return [{
        "name": "opus",
        "vcxproj": "",
        "dir": OPUS_DIR,
        "includes": inc,
        "defines": ["OPUS_BUILD", "VAR_ARRAYS", "HAVE_LRINT", "HAVE_LRINTF", 'PACKAGE_VERSION="%s"' % OPUS_TAG[1:]],
        "forced": [], "options": [], "openmp": False, "rtti": False, "exceptions": False,
        "sources": [{"file": os.path.join(OPUS_DIR, *f.split("/"))} for f in files],
    }]


# zstd's decoder for the resources tools/zstd_convert.py recompresses (zlib/inflateClient.cpp, tools/patches_zstd.py):
# external/zstd at this tag, the decompression sources only, plain C (huf_decompress_amd64.S is x86-64).
ZSTD_DIR = os.path.join(PORT, "external", "zstd")
ZSTD_TAG = "v1.5.7"
ZSTD_SOURCES = ["common/debug.c", "common/entropy_common.c", "common/error_private.c", "common/fse_decompress.c",
                "common/xxhash.c", "common/zstd_common.c", "decompress/huf_decompress.c", "decompress/zstd_ddict.c",
                "decompress/zstd_decompress.c", "decompress/zstd_decompress_block.c"]


def zstd_projects():
    lib = os.path.join(ZSTD_DIR, "lib")
    if not os.path.isdir(lib):
        sys.exit("external/zstd is missing: git clone --depth 1 --branch %s https://github.com/facebook/zstd.git external/zstd" % ZSTD_TAG)
    return [{
        "name": "zstd",
        "vcxproj": "",
        "dir": lib,
        "includes": [lib, os.path.join(lib, "common")],
        "defines": ["ZSTD_DISABLE_ASM", "ZSTD_LEGACY_SUPPORT=0", "XXH_NAMESPACE=ZSTD_", "DEBUGLEVEL=0"],
        "forced": [], "options": [], "openmp": False, "rtti": False, "exceptions": False,
        "sources": [{"file": os.path.join(lib, *f.split("/"))} for f in ZSTD_SOURCES],
    }]


def metal_projects():
    """GTA_RENDERER=metal (NATIVE_METAL.md): the Objective-C++ side of the native renderer. Its own flags replace the
    game's ("flags"): no forced include and no Win32 headers, so Apple's headers never meet the game's."""
    if not METAL:
        return []
    d = os.path.join(SRC, "rage", "base", "src", "grcore", "metal")
    return [{
        "name": "RageMetal",
        "vcxproj": "",
        "dir": d,
        "includes": [], "defines": [], "forced": [], "options": [], "openmp": False, "rtti": False, "exceptions": False,
        "sources": [{"file": os.path.join(d, "mtl_core.mm")},
                    {"file": os.path.join(d, "mtl_etc.cpp")}],     # DXMT's BC -> ETC2/EAC transcoder (GPUs without BC sampling)
        "flags": [f"--target={TARGET}"] + SYSROOT_FLAGS + [
            "-fobjc-arc", "-std=gnu++17", "-O2", "-gline-tables-only", "-fvisibility=hidden", "-fno-exceptions",
            "-Wno-everything", "-Werror=return-type", "-DMACPORT_METAL=1",
            "-isystem", os.path.join(PORT, "external", "dxmt", "include", "native", "directx"),    # dxgiformat.h only
            "-isystem", os.path.join(PORT, "external", "dxmt", "src", "airconv"),                  # airconv_public.h (the shader converter's API)
            "-I", os.path.join(PORT, "patches", "dxmt", "files"),                                   # dxmt_etc.cpp / dxmt_bcn.cpp (mtl_etc.cpp)
            "-isystem", os.path.join(ZSTD_DIR, "lib")],                                             # zstd.h: the shader pack's libraries (17 Nov)
    }]


def remap(path):
    """A PC-tree path from projects_release.json -> the same file in macport/src (on either host)."""
    p = ntpath.normpath(path)
    if ntpath.normcase(p).startswith(ntpath.normcase(PC_SRC) + "\\"):
        rel = ntpath.relpath(p, PC_SRC)
        return os.path.normpath(os.path.join(SRC, *rel.split("\\")))
    return p.replace("\\", "/") if MAC_HOST else p


def forced_include(f, proj_dir):
    name = ntpath.basename(f).lower()
    if name.startswith(("win64_", "win32_")) and name.endswith(".h"):
        return os.path.join(SRC, "rage", "base", "src", "forceinclude", "macos_release.h")
    return remap(f)


def project_flags(proj, override=None):
    inc = override.get("includes") if override and "includes" in override else proj["includes"]
    defs = override.get("defines") if override and "defines" in override else proj["defines"]
    forced = override.get("forced") if override and "forced" in override else proj["forced"]
    flags = []
    for d in defs:
        if d.split("=")[0] in DROP_DEFINES or d.startswith("__DXSDK"):
            continue
        flags.append("-D" + d)
    for i in inc:
        if any(k in i.lower() for k in DROP_INCLUDE_KEYS):
            continue
        flags += ["-I", remap(i)]
    for i in COMPAT_INC:
        flags += ["-isystem", i]
    for f in forced:
        fi = forced_include(f, proj["dir"])
        flags += ["-include", fi]
    return flags


def ninja_escape(s):
    return s.replace("$", "$$").replace(" ", "$ ").replace(":", "$:")


def q(s):
    if MAC_HOST:            # ninja runs commands through /bin/sh
        return shlex.quote(s)
    # ninja runs commands through CreateProcess on Windows: quote args with spaces
    if any(c in s for c in ' "'):
        return '"' + s.replace('"', '\\"') + '"'
    return s


def objname(proj, src):
    rel = os.path.relpath(src, SRC) if os.path.normcase(src).startswith(os.path.normcase(SRC)) else os.path.basename(src)
    return os.path.join(BUILD, "obj", proj, rel.replace("\\", "_").replace("/", "_").replace(":", "") + ".o")


INCLUDE_RE = re.compile(r'^\s*#\s*include\s*"([^"]+\.(?:cpp|c))"', re.M)
INIT_SEG_RE = re.compile(r'^\s*#\s*pragma\s+init_seg\s*\(\s*(compiler|lib)\s*\)', re.M)


def init_segment(src):
    """MSVC runs `#pragma init_seg(compiler)` initializers first, then `init_seg(lib)`, then the rest; Mach-O
    runs them in link order. Returns 0/1 for a TU (or a unity TU including a file) with such a pragma."""
    try:
        text = open(src, encoding="latin-1").read()
    except OSError:
        return None
    found = [m.group(1) for m in INIT_SEG_RE.finditer(text)]
    if "main.h" in text and re.search(r'#\s*include\s*"system/main\.h"', text):
        found.append("compiler")     # system/main.h has init_seg(compiler) (the game heap)
    for inc in INCLUDE_RE.findall(text):
        path = os.path.normpath(os.path.join(os.path.dirname(src), inc))
        try:
            found += [m.group(1) for m in INIT_SEG_RE.finditer(open(path, encoding="latin-1").read())]
        except OSError:
            pass
    if not found:
        return None
    return 0 if "compiler" in found else 1


def gen(args):
    projects = json.load(open(os.path.join(PORT, "projects_release.json"))) + synthetic_projects() + opus_projects() + zstd_projects() + metal_projects()
    for p in projects:
        if p["name"] == "RageCore":     # zstd.h for zlib/inflateClient.cpp
            p["includes"] = p["includes"] + [os.path.join(ZSTD_DIR, "lib")]
    if args.only:
        projects = [p for p in projects if p["name"] in args.only]
    os.makedirs(BUILD, exist_ok=True)
    out = []
    out.append("ninja_required_version = 1.10")
    out.append(f"rule cxx\n  command = {q(CLANG)} $flags -MD -MF $out.d -c $in -o $out\n  depfile = $out.d\n  deps = gcc\n  description = CXX $in")
    out.append(f"rule cc\n  command = {q(CLANG_C)} $flags -MD -MF $out.d -c $in -o $out\n  depfile = $out.d\n  deps = gcc\n  description = CC $in")
    if ANDROID:
        out.append(f"rule syntax\n  command = {q(CLANG)} $flags -fsyntax-only -MD -MF $out.d $in && touch $out\n  depfile = $out.d\n  deps = gcc\n  description = CHECK $in")
        out.append(f"rule syntax_c\n  command = {q(CLANG_C)} $flags -fsyntax-only -MD -MF $out.d $in && touch $out\n  depfile = $out.d\n  deps = gcc\n  description = CHECK $in")
        out.append(f"rule ar\n  command = rm -f $out && {q(AR)} rcs $out @$out.rsp\n  rspfile = $out.rsp\n  rspfile_content = $in\n  description = AR $out")
    elif MAC_HOST:    # ninja runs commands through /bin/sh; Apple's libtool takes a file list (its ar has no @rsp)
        out.append(f"rule syntax\n  command = {q(CLANG)} $flags -fsyntax-only -MD -MF $out.d $in && touch $out\n  depfile = $out.d\n  deps = gcc\n  description = CHECK $in")
        out.append(f"rule syntax_c\n  command = {q(CLANG_C)} $flags -fsyntax-only -MD -MF $out.d $in && touch $out\n  depfile = $out.d\n  deps = gcc\n  description = CHECK $in")
        out.append(f"rule ar\n  command = rm -f $out && {q(AR)} -static -no_warning_for_no_symbols -o $out -filelist $out.rsp\n  rspfile = $out.rsp\n  rspfile_content = $in_newline\n  description = AR $out")
    else:
        # ninja runs commands without a shell on Windows: chain through cmd /s /c "..."
        out.append(f"rule syntax\n  command = cmd /s /c \"{q(CLANG)} $flags -fsyntax-only -MD -MF $out.d $in && type nul > $out\"\n  depfile = $out.d\n  deps = gcc\n  description = CHECK $in")
        out.append(f"rule syntax_c\n  command = cmd /s /c \"{q(CLANG_C)} $flags -fsyntax-only -MD -MF $out.d $in && type nul > $out\"\n  depfile = $out.d\n  deps = gcc\n  description = CHECK $in")
        out.append(f"rule ar\n  command = cmd /s /c \"del /q $out 2>nul & {q(AR)} rcs $out @$out.rsp\"\n  rspfile = $out.rsp\n  rspfile_content = $in\n  description = AR $out")
    post = " ".join(q(f) for f in POST_LINK)
    libs = []
    early = []      # (segment, order, object): MSVC #pragma init_seg translation units
    for p in projects:
        objs = []
        for extra in EXTRA_SOURCES.get(p["name"], []):
            p["sources"].append({"file": os.path.normpath(os.path.join(SRC, extra))})
        for s in p["sources"]:
            if any(k in s["file"].lower() for k in DROP_SOURCE_KEYS):
                continue
            src = remap(s["file"])
            ext = os.path.splitext(src)[1].lower()
            is_c = ext == ".c"
            # MSVC also searches the directories of the files that opened the current include chain
            # (e.g. "../../shader_source/..." relative to a unity file); give clang the main file's dir.
            if "flags" in p:    # a project with its own complete flags (metal_projects)
                flags = p["flags"] + ["-iquote", os.path.dirname(src)]
            else:
                flags = COMMON_FLAGS + (C_FLAGS if is_c else CXX_FLAGS) + project_flags(p, s.get("override")) + ["-iquote", os.path.dirname(src)]
            obj = objname(p["name"], src)
            rule = ("syntax_c" if is_c else "syntax") if args.syntax else ("cc" if is_c else "cxx")
            if args.syntax:
                obj += ".ok"
            flagstr = " ".join(q(f) for f in flags).replace("$", "$$")
            out.append(f"build {ninja_escape(obj)}: {rule} {ninja_escape(src)}\n  flags = {flagstr}")
            objs.append(obj)
            seg = init_segment(src)
            if seg is not None:
                early.append((seg, len(early), obj))
        if not objs:
            continue
        lib = os.path.join(BUILD, "lib", p["name"] + (".ok" if args.syntax else ".a"))
        if args.syntax:
            out.append(f"build {ninja_escape(lib)}: phony {' '.join(ninja_escape(o) for o in objs)}")
        else:
            out.append(f"build {ninja_escape(lib)}: ar {' '.join(ninja_escape(o) for o in objs)}")
        out.append(f"build {p['name']}: phony {ninja_escape(lib)}")
        libs.append(lib)
    # compat runtime (Win32 on macOS): default visibility, so GetProcAddress can find its exports
    if not args.only or "compat" in args.only:
        objs = []
        compat_sources = glob.glob(os.path.join(COMPAT_SRC, "*.cpp")) + glob.glob(os.path.join(COMPAT_SRC, "*.mm"))
        if ANDROID:
            compat_sources = [f for f in compat_sources if f.endswith(".cpp") and os.path.basename(f) not in ANDROID_COMPAT_SKIP]
            compat_sources += glob.glob(os.path.join(COMPAT_SRC, "android", "*.cpp"))
        for src in sorted(compat_sources):
            if os.path.basename(src) in COMPAT_SKIP:
                continue
            flags = COMPAT_FLAGS + COMPAT_FILE_FLAGS.get(os.path.basename(src), []) + (["-fobjc-arc"] if src.endswith(".mm") else [])
            obj = os.path.join(BUILD, "obj", "compat", os.path.basename(src) + (".ok" if args.syntax else ".o"))
            rule = "syntax" if args.syntax else "cxx"
            flagstr = " ".join(q(f) for f in flags).replace("$", "$$")
            out.append(f"build {ninja_escape(obj)}: {rule} {ninja_escape(src)}\n  flags = {flagstr}")
            objs.append(obj)
        rsp_quoting = "" if MAC_HOST else " --rsp-quoting=windows"
        out.append(f"rule link\n  command = {q(CLANG)} $flags{rsp_quoting} @$out.rsp $post -o $out\n  rspfile = $out.rsp\n  rspfile_content = $in\n  description = LINK $out")
        if args.syntax:
            lib = os.path.join(BUILD, "lib", "compat.ok")
            out.append(f"build {ninja_escape(lib)}: phony {' '.join(ninja_escape(o) for o in objs)}")
        else:
            lib = os.path.join(BUILD, "libgtacompat.so" if ANDROID else "libgtacompat.dylib")
            flagstr = " ".join(q(f) for f in COMPAT_LINK_FLAGS).replace("$", "$$")
            out.append(f"build {ninja_escape(lib)}: link {' '.join(ninja_escape(o) for o in objs)}\n  flags = {flagstr}\n  post = {post}")
        out.append(f"build compat: phony {ninja_escape(lib)}")
        libs.append(lib)
    out.append(f"build all: phony {' '.join(ninja_escape(l) for l in libs)}")
    if not args.syntax and not args.only:
        exe = os.path.join(BUILD, "libgta5.so" if ANDROID else "GTA5")
        linkflags = " ".join(q(f) for f in LINK_FLAGS).replace("$", "$$")
        # init_seg TUs first, as loose objects, so their initializers run first (they're also in the
        # archives; the linker then never pulls those members)
        def layer(obj):     # MSVC links the rage libraries before the game's: core, rest of rage, framework, game
            proj = os.path.basename(os.path.dirname(obj))
            return 0 if proj == "RageCore" else 2 if proj == "RageFramework" else 1 if proj.startswith(("Rage", "Scaleform", "Natural")) else 3
        first = [o for _, _, o in sorted(early, key=lambda e: (e[0], layer(e[2]), e[1]))]
        out.append(f"build {ninja_escape(exe)}: link {' '.join(ninja_escape(l) for l in first + libs)}\n  flags = {linkflags}\n  post = {post}")
        out.append(f"build link: phony {ninja_escape(exe)}")
    out.append("default all")
    with open(os.path.join(BUILD, "build.ninja"), "w", newline="\n") as f:
        f.write("\n".join(out) + "\n")
    print(f"wrote {os.path.join(BUILD, 'build.ninja')}: {len(projects)} projects")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    g = sub.add_parser("gen")
    g.add_argument("--syntax", action="store_true")
    g.add_argument("--only", nargs="*")
    b = sub.add_parser("build")
    b.add_argument("--syntax", action="store_true")
    b.add_argument("--only", nargs="*")
    t = sub.add_parser("tu")
    t.add_argument("file")
    t.add_argument("--run", action="store_true", help="run clang (-fsyntax-only unless -c is given)")
    t.add_argument("extra", nargs=argparse.REMAINDER)
    args, unknown = ap.parse_known_args()
    if args.cmd == "build":
        args.ninja_args = unknown
    elif unknown and args.cmd != "tu":
        ap.error("unrecognized arguments: " + " ".join(unknown))
    if args.cmd == "gen":
        gen(args)
    elif args.cmd == "build":
        gen(args)
        try:
            import ninja
            exe = os.path.join(ninja.BIN_DIR, "ninja" if MAC_HOST else "ninja.exe")
        except ImportError:
            exe = shutil.which("ninja")
        sys.exit(subprocess.call([exe, "-C", BUILD] + args.ninja_args))
    elif args.cmd == "tu":
        projects = json.load(open(os.path.join(PORT, "projects_release.json")))
        want = os.path.normcase(os.path.abspath(args.file))
        for p in projects:
            for s in p["sources"]:
                if os.path.normcase(remap(s["file"])) == want or os.path.normcase(s["file"]) == want:
                    src = remap(s["file"])
                    is_c = src.lower().endswith(".c")
                    flags = COMMON_FLAGS + (C_FLAGS if is_c else CXX_FLAGS) + project_flags(p, s.get("override")) + ["-iquote", os.path.dirname(src)]
                    cmd = [CLANG_C if is_c else CLANG] + flags + [src]
                    if not args.run:
                        print(" ".join(q(x) for x in cmd + ["-c"]))
                        return
                    extra = args.extra or ["-fsyntax-only"]
                    sys.exit(subprocess.call(cmd + extra))
        print("not found", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
