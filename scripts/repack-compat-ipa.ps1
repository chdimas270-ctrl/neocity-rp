param(
    [Parameter(Mandatory=$true)]
    [string]$CompatDylibPath,

    [string]$BaseIpa = "J:\GTA 5 RP\GTA5_final_fix.ipa",
    [string]$OutputIpa = "J:\GTA 5 RP\neocity-ios-compat\build\NEOCITY-RP-unsigned.ipa",
    [string]$AppName = "NEOCITY RP",
    [string]$BundleId = "com.neocity.rp.launcher"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $CompatDylibPath)) {
    throw "libgtacompat.dylib not found at: $CompatDylibPath"
}
if (-not (Test-Path $BaseIpa)) {
    throw "Base IPA not found at: $BaseIpa"
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$projectDir = Split-Path -Parent $scriptDir
$workDir = Join-Path $projectDir "build\win_ipa_work"

if (Test-Path $workDir) { Remove-Item -Recurse -Force $workDir }
New-Item -ItemType Directory -Force -Path $workDir | Out-Null

Write-Host "[1/4] Extracting base engine IPA: $BaseIpa"
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::ExtractToDirectory($BaseIpa, $workDir)
$macosTrash = Join-Path $workDir "__MACOSX"
if (Test-Path $macosTrash) { Remove-Item -Recurse -Force $macosTrash }

$appDir = Join-Path $workDir "Payload\GTAV.app"
if (-not (Test-Path $appDir)) { throw "Payload\GTAV.app not found in $BaseIpa" }

Write-Host "[2/4] Replacing Frameworks/libgtacompat.dylib & bundling custom-nui (NO GTA5 binary patching!)"
Copy-Item -Force $CompatDylibPath (Join-Path $appDir "Frameworks\libgtacompat.dylib")
$nuiSrc = Join-Path $projectDir "nui"
$nuiDst = Join-Path $appDir "custom-nui"
if (Test-Path $nuiSrc) {
    if (Test-Path $nuiDst) { Remove-Item -Recurse -Force $nuiDst }
    Copy-Item -Recurse -Force $nuiSrc $nuiDst
}

Write-Host "[3/4] Updating Info.plist ($AppName / $BundleId)"
$plistPath = Join-Path $appDir "Info.plist"
python -c @"
import plistlib
p = r'$plistPath'
with open(p, 'rb') as f:
    pl = plistlib.load(f)
pl['CFBundleDisplayName'] = '$AppName'
pl['CFBundleName'] = '$AppName'
pl['CFBundleIdentifier'] = '$BundleId'
pl['UIFileSharingEnabled'] = True
pl['LSSupportsOpeningDocumentsInPlace'] = True
with open(p, 'wb') as f:
    plistlib.dump(pl, f, fmt=plistlib.FMT_BINARY)
print('[plist] Updated Info.plist successfully.')
"@

$sigDir = Join-Path $appDir "_CodeSignature"
if (Test-Path $sigDir) { Remove-Item -Recurse -Force $sigDir }

Write-Host "[4/4] Packaging unsigned IPA -> $OutputIpa"
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputIpa) | Out-Null
if (Test-Path $OutputIpa) { Remove-Item -Force $OutputIpa }

python -c @"
import os, zipfile
work = r'$workDir'
out = r'$OutputIpa'
payload = os.path.join(work, 'Payload')
with zipfile.ZipFile(out, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
    for root, dirs, files in os.walk(payload):
        rel_dir = os.path.relpath(root, work).replace('\\', '/') + '/'
        di = zipfile.ZipInfo(rel_dir)
        di.create_system = 3
        di.external_attr = (0o040755 << 16)
        zf.writestr(di, b'')
        for fn in files:
            full = os.path.join(root, fn)
            rel = os.path.relpath(full, work).replace('\\', '/')
            zi = zipfile.ZipInfo(rel)
            zi.create_system = 3
            is_exec = (rel == 'Payload/GTAV.app/GTA5') or rel.endswith('.dylib')
            zi.external_attr = ((0o100755 if is_exec else 0o100644) << 16)
            with open(full, 'rb') as fp:
                zf.writestr(zi, fp.read(), compress_type=zipfile.ZIP_DEFLATED)
print(f'[zip] Wrote {out}')
"@

Write-Host "[DONE] Unsigned IPA ready: $OutputIpa"
