<#
    deploy.ps1 - Copy GlassUI (and optionally SkinProbe) into the Forever AddOns folder.

    The repo keeps "## Version: @project-version@" for the packager; the deployed
    copy gets "dev". The repo copy is never modified.

    The glass material is the embedded LibGlass-1.0. The packager fetches it
    into Libs\LibGlass-1.0 (.pkgmeta externals); for a dev copy this script
    hands that job to the LibGlass checkout's own deploy.ps1, which checks the
    checkout, copies only the shipped files and prints its commit.

    Which checkout (#224): LibGlass at its .pkgmeta pin, what the release ships.
    The shared Use-LibAt.ps1 -Pin -KeepSet makes a clean cached copy at the pin
    (References\Tools; wow-dev-tools#79, #131) and prints its commit; with
    -PassThru it returns the path and sets nothing in the session. A variable
    already set wins ($env:LIBGLASS), so Use-LibAt.ps1 -Lib LibGlass -PR <n>
    -Deploy deploys that pull request. If the pin can't be resolved (no network
    for a pin not cached yet, an external missing from .pkgmeta), nothing is
    deployed. -SiblingLibs skips the pin, to try local library work: LibGlass is
    then $env:LIBGLASS, else ..\LibGlass, on whatever branch it is.

    SkinProbe is a ForeverProbe module: -Probe deploys it too, -ProbeOnly only
    it, through the ForeverProbe checkout's own deploy.ps1 -Module
    ($env:FOREVERPROBE, else ..\ForeverProbe, #220). That deploys the host first
    (a probe without it doesn't load), refuses a module that doesn't depend on
    it, lists a missing file or fails luac -p (copying nothing, the host
    included), lints its globals, stamps the copied TOC with ## X-FP-Commit and
    removes files the module no longer lists.

    Usage:
        pwsh Tools/deploy.ps1               # GlassUI, LibGlass at its pin
        pwsh Tools/deploy.ps1 -SiblingLibs  # ...with ..\LibGlass as it is
        pwsh Tools/deploy.ps1 -Probe        # ...and SkinProbe
        pwsh Tools/deploy.ps1 -ProbeOnly    # just SkinProbe
        pwsh Tools/deploy.ps1 -AddOnsPath "D:\...\_forever_\Interface\AddOns"
#>

param(
    [string]$AddOnsPath = "C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns",
    [switch]$Probe,
    [switch]$ProbeOnly,
    [switch]$SiblingLibs
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path $AddOnsPath)) { Write-Error "AddOns path not found: $AddOnsPath"; exit 1 }
# Absolute, as LibGlass's deploy does: the stale-file sweep compares against
# Get-ChildItem's absolute FullName, and a relative $dest made it delete
# everything it had just copied, the library included (Codex, PR #8).
$AddOnsPath = (Resolve-Path -LiteralPath $AddOnsPath).ProviderPath

$ForeverProbe = if ($env:FOREVERPROBE) { $env:FOREVERPROBE } else { Join-Path (Split-Path -Parent $RepoRoot) "ForeverProbe" }

# Before anything is copied: a probe switch that can't succeed must not leave
# the addon or the library half-deployed (Codex, PR #14). ForeverProbe's
# -Module checks the module too, but only after the addon is deployed.
$ProbeDir = Join-Path $RepoRoot "Tools\SkinProbe"
$hostDeploy = Join-Path $ForeverProbe "Tools\deploy.ps1"
if ($Probe -or $ProbeOnly) {
    $probeToc = Join-Path $ProbeDir "SkinProbe.toc"
    if (-not (Test-Path -LiteralPath $probeToc)) {
        Write-Host "Tools\SkinProbe\SkinProbe.toc not found. Nothing was deployed." -ForegroundColor Red
        exit 1
    }
    $missing = @(Get-Content -LiteralPath $probeToc | ForEach-Object { $_.Trim() } |
        Where-Object { $_ -notmatch "^#" -and $_ -match "[.]lua$" } |
        Where-Object { -not (Test-Path -LiteralPath (Join-Path $ProbeDir $_)) })
    if ($missing.Count -gt 0) {
        Write-Host "SkinProbe.toc lists files that don't exist: $($missing -join ', '). Nothing was deployed." -ForegroundColor Red
        exit 1
    }
    if (-not (Test-Path -LiteralPath $hostDeploy)) {
        Write-Host "ForeverProbe checkout not found at $ForeverProbe (clone github.com/Spotnick2/ForeverProbe there, or set `$env:FOREVERPROBE). Nothing was deployed." -ForegroundColor Red
        exit 1
    }
    # A checkout from before ForeverProbe#47 has no -Module: PowerShell would put
    # the argument in $args, deploy only the host and exit 0 (GlassPanel#191's
    # review; WowTestKit's tools\deploy-probe.ps1 has the same guard).
    if (-not (Get-Command -Name $hostDeploy).Parameters.ContainsKey("Module")) {
        Write-Host "ForeverProbe at $ForeverProbe has no deploy.ps1 -Module (ForeverProbe#47): update that checkout. Nothing was deployed." -ForegroundColor Red
        exit 1
    }
    # ForeverProbe's own checks (the module's dependency, the host checkout,
    # luac -p) run only inside its deploy, which comes after GlassUI's. So with
    # -Probe that whole deploy runs first into a throwaway folder: a refusal
    # there stops before anything reaches $AddOnsPath (Codex on #229).
    # -ProbeOnly needs no trial: its deploy is the first copy, and a refused
    # module copies nothing.
    if ($Probe -and -not $ProbeOnly) {
        $trial = Join-Path ([IO.Path]::GetTempPath()) ("GlassUI-probe-trial-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $trial | Out-Null
        try {
            $out = & pwsh -NoProfile -File $hostDeploy -AddOnsPath $trial -Module $ProbeDir -NoLint 2>&1
            $refused = $LASTEXITCODE -ne 0
        } finally {
            Remove-Item -LiteralPath $trial -Recurse -Force -ErrorAction SilentlyContinue
        }
        if ($refused) {
            $out | ForEach-Object { Write-Host "  $_" }
            Write-Host "ForeverProbe refuses SkinProbe (above). Nothing was deployed." -ForegroundColor Red
            exit 1
        }
    }
}

function Deploy-Probe {
    & pwsh -NoProfile -File $hostDeploy -AddOnsPath $AddOnsPath -Module $ProbeDir
    if ($LASTEXITCODE -ne 0) { Write-Error "probe deploy refused (SkinProbe)"; exit 1 }
}

function Write-Done {
    Write-Host ""
    Write-Host "Changed or new files, a brand-new addon folder included: /reload is enough (porting guide, 2026-10-09)." -ForegroundColor Yellow
    $probeHint = if ($Probe -or $ProbeOnly) { "   (probe: /fp skin, its lines in /fp)" } else { "" }
    Write-Host "In game:  /console scriptErrors 1   then   /glassui help$probeHint" -ForegroundColor Green
}

if ($ProbeOnly) {
    Deploy-Probe
    Write-Done
    exit 0
}

# LibGlass at its .pkgmeta pin (#224), before any library path is read.
# Use-LibAt.ps1 -PassThru returns the path (a variable already set is kept and
# returned as it is) and sets nothing, so the caller's session is untouched.
# It must come back from it: no path stops the deploy here, never a silent
# sibling (Codex on GlassPanel#199). Only -SiblingLibs reads the sibling.
if ($SiblingLibs) {
    $LibGlass = if ($env:LIBGLASS) { $env:LIBGLASS } else { Join-Path (Split-Path -Parent $RepoRoot) "LibGlass" }
} else {
    $useLibAt = "C:\Projects\WoW\References\Tools\Use-LibAt.ps1"
    Write-Host "LibGlass at its .pkgmeta pin (-SiblingLibs for the sibling checkout):" -ForegroundColor Cyan
    $libs = $null
    try {
        $global:LASTEXITCODE = 0
        $libs = & $useLibAt -Repo $RepoRoot -Pin -KeepSet -PassThru |
            Where-Object { $_ -is [Collections.IDictionary] } | Select-Object -Last 1
        if ($LASTEXITCODE -ne 0) { $libs = $null }
    } catch {
        Write-Host $_.Exception.Message -ForegroundColor Red
    }
    if (-not ($libs -and $libs["LIBGLASS"])) {
        Write-Error "LibGlass's pin could not be resolved by $useLibAt; nothing was deployed (-SiblingLibs deploys the sibling checkout)"
        exit 1
    }
    $LibGlass = $libs["LIBGLASS"]
}

. (Join-Path $PSScriptRoot "LibGlassPin.ps1")

function Deploy-Addon {
    $dest = Join-Path $AddOnsPath "GlassUI"
    if (-not (Test-Path -LiteralPath (Join-Path $LibGlass "Tools\deploy.ps1"))) {
        Write-Error "LibGlass checkout not found at $LibGlass (clone github.com/Spotnick2/LibGlass there, or set `$env:LIBGLASS)"
        exit 1
    }
    Write-LibGlassPinStatus $RepoRoot $LibGlass "this deploy tests a library the release won't ship"
    # The library first: its deploy checks the checkout and may refuse, and a
    # refusal must leave the deployed addon as it was.
    & pwsh -NoProfile -File (Join-Path $LibGlass "Tools\deploy.ps1") -Addon GlassUI -AddOnsPath $AddOnsPath
    if ($LASTEXITCODE -ne 0) { Write-Error "LibGlass deploy refused; GlassUI was not touched"; exit 1 }
    Write-Host "Deploying GlassUI -> $dest" -ForegroundColor Cyan
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    # The TOC is the list of what ships (subfolders included, e.g. Core\).
    $lua = @(Get-Content -LiteralPath (Join-Path $RepoRoot "GlassUI.toc") | ForEach-Object { $_.Trim() } |
        Where-Object { $_ -notmatch "^#" -and $_ -match "[.]lua$" })
    # The glass is LibGlass's; our own textures are Media\*.tga: Tools\make_media.py's (#56) and the owner's art (QuestBook).
    $media = @(Get-ChildItem -LiteralPath (Join-Path $RepoRoot "Media") -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -eq ".tga" } | ForEach-Object { "Media\" + $_.Name })
    $files = @("GlassUI.toc", "LICENSE") + $lua + $media
    foreach ($f in $files) {
        $src = Join-Path $RepoRoot $f
        $to = Join-Path $dest $f
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $to) | Out-Null
        if ($f -like "*.toc") {
            (Get-Content -LiteralPath $src -Raw) -replace '## Version: @project-version@', '## Version: dev' |
                Set-Content -LiteralPath $to -NoNewline
        } else {
            Copy-Item -LiteralPath $src -Destination $to -Force
        }
        Write-Host "  $f"
    }
    # A Lua file removed from the repo must not linger where the client finds it.
    $keep = $files | ForEach-Object { $_.Replace("/", "\") }
    Get-ChildItem -LiteralPath $dest -File -Recurse | Where-Object { $_.FullName -notlike (Join-Path $dest "Libs\*") } |
        ForEach-Object {
            $rel = $_.FullName.Substring($dest.Length + 1)
            if ($keep -notcontains $rel) {
                Write-Host "  removing stale $rel" -ForegroundColor DarkYellow
                Remove-Item -LiteralPath $_.FullName -Force
            }
        }
}

Deploy-Addon
if ($Probe) { Deploy-Probe }
Write-Done
