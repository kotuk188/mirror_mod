[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$TournamentTag,

    [switch]$ValidateOnly
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

function Write-Step([string]$Message) {
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function Stop-Build([string]$Message) {
    throw $Message
}

$Root = $PSScriptRoot
$WorkRoot = Join-Path $Root '_work'
$SourceRoot = Join-Path $WorkRoot 'Civ5-Patch'
$BuildRoot = Join-Path $WorkRoot 'BuildOutput'
$IntRoot = Join-Path $WorkRoot 'BuildTemp'
$PackageFolderName = "Civ5_MP_Enhancements_Tournament_$TournamentTag"
$PackageRoot = Join-Path $WorkRoot $PackageFolderName
$PayloadRoot = Join-Path $WorkRoot 'PackagePayload'
$DistRoot = Join-Path $Root 'Output'

$RepoUrl = 'https://github.com/catscatsforever/Civ5-Patch.git'
$ProjectRelative = 'CvGameCoreDLL_Expansion2\CvGameCoreDLL_Expansion2.vs2012.vcxproj'
$ProjectPath = Join-Path $SourceRoot $ProjectRelative

if ($TournamentTag -notmatch '^[A-Za-z0-9._-]+$') {
    throw 'Invalid tag. Use a simple Git tag such as 12.3a.'
}

try {
    # -------------------------------------------------------------------------
    # 1. Locate MSBuild 18 and verify the already-installed VC9 SP1 toolchain.
    # -------------------------------------------------------------------------
    Write-Step 'Checking tools'

    if (-not (Get-Command git.exe -ErrorAction SilentlyContinue)) {
        Stop-Build 'Git for Windows is not installed or git.exe is not on PATH.'
    }

    if (-not (Get-Command powershell.exe -ErrorAction SilentlyContinue)) {
        Stop-Build 'Windows PowerShell was not found.'
    }

    $ProgramFilesX86 = ${env:ProgramFiles(x86)}
    if ([string]::IsNullOrWhiteSpace($ProgramFilesX86)) {
        Stop-Build 'The ProgramFiles(x86) environment variable is not available. Run 64-bit Windows PowerShell.'
    }

    $VsWhere = Join-Path $ProgramFilesX86 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $VsWhere)) {
        Stop-Build "vswhere.exe not found: $VsWhere. Install Visual Studio Installer / MSBuild."
    }

    $VsInstall = (& $VsWhere -latest -products '*' -requires Microsoft.Component.MSBuild -property installationPath | Select-Object -First 1)
    if ([string]::IsNullOrWhiteSpace($VsInstall)) {
        Stop-Build 'Visual Studio with MSBuild was not found.'
    }

    $MSBuild = Join-Path $VsInstall 'MSBuild\Current\Bin\MSBuild.exe'
    if (-not (Test-Path -LiteralPath $MSBuild)) {
        Stop-Build "MSBuild.exe not found under Visual Studio: $MSBuild"
    }

    # The v90 toolset is registered in VS 18 by JohnsterID/vc9-toolset.
    $VcMsBuildRoot = Join-Path $VsInstall 'MSBuild\Microsoft\VC'
    $V90ToolsetRoot = $null
    if (Test-Path -LiteralPath $VcMsBuildRoot) {
        $VcVersionDirs = Get-ChildItem -LiteralPath $VcMsBuildRoot -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending
        foreach ($VcVersionDir in $VcVersionDirs) {
            $CandidateToolset = Join-Path $VcVersionDir.FullName 'Platforms\Win32\PlatformToolsets\v90'
            if ((Test-Path -LiteralPath (Join-Path $CandidateToolset 'Toolset.props')) -and
                (Test-Path -LiteralPath (Join-Path $CandidateToolset 'Toolset.targets'))) {
                $V90ToolsetRoot = $CandidateToolset
                break
            }
        }
    }
    if (-not $V90ToolsetRoot) {
        Stop-Build "MSBuild v90 toolset was not found under '$VcMsBuildRoot'. Re-run the vc9-toolset installer."
    }

    $Vc9Root = Join-Path $ProgramFilesX86 'Microsoft Visual Studio 9.0\VC'
    $Vc9Bin = Join-Path $Vc9Root 'bin'
    $Vc9Compiler = Join-Path $Vc9Bin 'cl.exe'
    $Vc9Linker = Join-Path $Vc9Bin 'link.exe'
    $Vc9Librarian = Join-Path $Vc9Bin 'lib.exe'
    $Vc9HashMapHeader = Join-Path $Vc9Root 'include\hash_map'
    foreach ($RequiredFile in @($Vc9Compiler, $Vc9Linker, $Vc9Librarian, $Vc9HashMapHeader)) {
        if (-not (Test-Path -LiteralPath $RequiredFile)) {
            Stop-Build "Required VC9 component was not found: $RequiredFile"
        }
    }

    $WindowsSdkRoot = Join-Path $ProgramFilesX86 'Microsoft SDKs\Windows\v7.0'
    $WindowsSdkRequired = @(
        (Join-Path $WindowsSdkRoot 'Include\windows.h'),
        (Join-Path $WindowsSdkRoot 'Lib\kernel32.lib'),
        (Join-Path $WindowsSdkRoot 'Bin\rc.exe'),
        (Join-Path $WindowsSdkRoot 'Bin\mt.exe')
    )
    foreach ($RequiredFile in $WindowsSdkRequired) {
        if (-not (Test-Path -LiteralPath $RequiredFile)) {
            Stop-Build "Required Windows SDK 7.0 component was not found: $RequiredFile"
        }
    }

    $Vc9Version = (Get-Item -LiteralPath $Vc9Compiler).VersionInfo.FileVersion
    Write-Host "MSBuild: $MSBuild"
    Write-Host "MSBuild v90 toolset: $V90ToolsetRoot"
    Write-Host "VC9 compiler: $Vc9Compiler"
    Write-Host "VC9 compiler version: $Vc9Version"
    Write-Host "VC9 linker: $Vc9Linker"
    Write-Host "Windows SDK 7.0: $WindowsSdkRoot"

    # -------------------------------------------------------------------------
    # 2. Fetch only the requested Tournament Mod source tag.
    #    WEVE is not downloaded; the implementation is split across MapRestart.patch, TurnReset.patch, UIAndResources.patch and TeamPlotMarks.patch.
    # -------------------------------------------------------------------------
    Write-Step "Fetching Tournament Mod source tag $TournamentTag"
    if (Test-Path -LiteralPath $WorkRoot) {
        Remove-Item -LiteralPath $WorkRoot -Recurse -Force
    }
    New-Item -ItemType Directory -Path $WorkRoot -Force | Out-Null

    & git.exe clone --depth 1 --branch $TournamentTag $RepoUrl $SourceRoot
    if ($LASTEXITCODE -ne 0) {
        Stop-Build "Could not clone tag '$TournamentTag' from $RepoUrl. Check the tag name and network access."
    }

    if (-not (Test-Path -LiteralPath $ProjectPath)) {
        Stop-Build "Expected project file was not found in tag ${TournamentTag}: $ProjectPath"
    }

    $PatchVersionFile = Join-Path $SourceRoot 'PATCH_VERSION.txt'
    if (-not (Test-Path -LiteralPath $PatchVersionFile -PathType Leaf)) {
        Stop-Build "Tournament PATCH_VERSION.txt was not found: $PatchVersionFile"
    }
    $PatchVersion = (Get-Content -LiteralPath $PatchVersionFile -TotalCount 1).Trim()
    if ($PatchVersion -ne "v$TournamentTag") {
        Stop-Build "The checked-out source identifies itself as '$PatchVersion', not 'v$TournamentTag'."
    }

    $ProjectText = Get-Content -LiteralPath $ProjectPath -Raw
    if ($ProjectText -notmatch '<TargetMachine>MachineX86</TargetMachine>') {
        Write-Warning 'Project does not explicitly declare MachineX86. The output architecture will still be checked after linking.'
    }

    # -------------------------------------------------------------------------
    # 3. Add the Civilization V SDK source dependencies expected by Tournament.
    # -------------------------------------------------------------------------
    if (-not [string]::IsNullOrWhiteSpace($env:CIV5_SDK_ROOT)) {
        $SdkRoot = $env:CIV5_SDK_ROOT
    }
    else {
        $SdkRoot = Join-Path $ProgramFilesX86 "Steam\steamapps\common\Sid Meier's Civilization V SDK\CvGameCoreSource"
    }
    if (-not (Test-Path -LiteralPath $SdkRoot)) {
        Stop-Build "Civilization V SDK source folder was not found: $SdkRoot. Set CIV5_SDK_ROOT to the CvGameCoreSource folder."
    }

    $SdkDependencies = @(
        'CvWorldBuilderMap',
        'CvGameCoreDLLUtil',
        'CvLocalization',
        'CvGameDatabase',
        'FirePlace',
        'ThirdPartyLibs'
    )
    foreach ($Dir in $SdkDependencies) {
        $Source = Join-Path $SdkRoot $Dir
        if (-not (Test-Path -LiteralPath $Source)) {
            Stop-Build "Civilization V SDK dependency not found: $Source"
        }
        Copy-Item -Path $Source -Destination $SourceRoot -Recurse -Force
    }
    Write-Host 'Civilization V SDK source dependencies copied.' -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 4. Apply the local source patch. Validate-only intentionally skips it.
    # -------------------------------------------------------------------------
    if (-not $ValidateOnly) {
        $PatchScript = Join-Path $Root 'Patches\Apply-Patches.ps1'
        if (-not (Test-Path -LiteralPath $PatchScript)) {
            Stop-Build "Local patch script is missing: $PatchScript"
        }
        Write-Step 'Applying Turn Reset, multiplayer Map Restart, team plot marks, resources and UI enhancements'
        & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $PatchScript -SourceRoot $SourceRoot
        if ($LASTEXITCODE -ne 0) {
            Stop-Build 'The local source patch or UI generation failed.'
        }

        # Keep the green main-menu patch label aligned with the Tournament tag being built.
        $TextOverride = Join-Path $SourceRoot 'Override\CIV5Units_Mongol.xml'
        if (-not (Test-Path -LiteralPath $TextOverride -PathType Leaf)) {
            Stop-Build "Tournament localization override was not found: $TextOverride"
        }
        # CIV5Units_Mongol.xml is UTF-8 WITHOUT BOM. Windows PowerShell 5's
        # Get-Content default is the active ANSI code page, so reading this file
        # without an explicit encoding turns Russian text into mojibake (РџР°...)
        # before it is written back. Set-Content -Encoding UTF8 also adds a BOM,
        # which the Civ5 XML loader may reject. Read and write the file explicitly
        # as UTF-8 without BOM, preserving all localization bytes/text.
        $Utf8NoBom = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
        $Utf8Strict = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList @($false, $true)
        $OriginalOverrideBytes = [System.IO.File]::ReadAllBytes($TextOverride)
        if ($OriginalOverrideBytes.Length -ge 3 -and $OriginalOverrideBytes[0] -eq 0xEF -and $OriginalOverrideBytes[1] -eq 0xBB -and $OriginalOverrideBytes[2] -eq 0xBF) {
            Stop-Build 'The source localization XML unexpectedly has a UTF-8 BOM; expected the repository original without BOM.'
        }
        try {
            $OverrideText = $Utf8Strict.GetString($OriginalOverrideBytes)
        }
        catch {
            Stop-Build "Tournament localization override is not valid UTF-8: $TextOverride. $($_.Exception.Message)"
        }

        $VersionPattern = '(<Replace\s+Tag="TXT_KEY_PATCH_VERSION">\s*<Text>)[^<]*(</Text>)'
        $VersionMatchCount = [regex]::Matches($OverrideText, $VersionPattern).Count
        if ($VersionMatchCount -lt 2) {
            Stop-Build "Expected English and Russian TXT_KEY_PATCH_VERSION entries in $TextOverride, found $VersionMatchCount."
        }
        $PatchVersionValue = "v$TournamentTag"
        $VersionEvaluator = [System.Text.RegularExpressions.MatchEvaluator]{
            param($Match)
            return $Match.Groups[1].Value + $PatchVersionValue + $Match.Groups[2].Value
        }
        $OverrideText = [regex]::Replace($OverrideText, $VersionPattern, $VersionEvaluator)
        [System.IO.File]::WriteAllText($TextOverride, $OverrideText, $Utf8NoBom)

        # Fail before compilation if a later edit accidentally reintroduces a BOM
        # or loses the Russian Unicode text in the Tournament localization file.
        $OverrideBytes = [System.IO.File]::ReadAllBytes($TextOverride)
        if ($OverrideBytes.Length -ge 3 -and $OverrideBytes[0] -eq 0xEF -and $OverrideBytes[1] -eq 0xBB -and $OverrideBytes[2] -eq 0xBF) {
            Stop-Build 'Tournament localization XML unexpectedly has a UTF-8 BOM; Civ5 expects the original BOM-less UTF-8 file.'
        }
        try {
            $null = $Utf8Strict.GetString($OverrideBytes)
        }
        catch {
            Stop-Build "Tournament localization XML is not valid UTF-8 after patching: $TextOverride. $($_.Exception.Message)"
        }
        if ($OverrideText -notmatch 'Патч-надстройка для дуэлей и командных игр') {
            Stop-Build 'The Russian Tournament patch label is missing or corrupted in CIV5Units_Mongol.xml.'
        }
    }
    else {
        Write-Warning 'VALIDATE-ONLY: building unmodified Tournament source. No enhancement patch is applied and no player ZIP is generated.'
    }

    # -------------------------------------------------------------------------
    # 5. Build Win32 with VC9 SP1 (v90), not the modern MSVC compiler.
    # -------------------------------------------------------------------------
    Write-Step 'Building Win32 DLL with VC9 SP1 (PlatformToolset=v90)'
    foreach ($BuildDir in @($BuildRoot, $IntRoot)) {
        if (Test-Path -LiteralPath $BuildDir) {
            Remove-Item -LiteralPath $BuildDir -Recurse -Force
        }
        New-Item -ItemType Directory -Path $BuildDir -Force | Out-Null
    }

    $OutDir = $BuildRoot.TrimEnd('\') + '\'
    $IntDir = $IntRoot.TrimEnd('\') + '\'
    $BuildLog = Join-Path $WorkRoot 'msbuild.log'
    $MsbuildArgs = @(
        $ProjectPath,
        '/t:Rebuild',
        '/m',
        '/nologo',
        '/verbosity:minimal',
        '/p:Configuration=Mod',
        '/p:Platform=Win32',
        '/p:PlatformToolset=v90',
        '/p:UseEnv=false',
        ("/p:SolutionDir=$($SourceRoot.TrimEnd('\'))\"),
        "/p:OutDir=$OutDir",
        "/p:IntDir=$IntDir",
        "/flp:logfile=$BuildLog;verbosity=normal"
    )

    # A previous MSVC experiment could leave a modern STL suppression flag in CL.
    # VC9 has no such warning and should receive only the remaining user flags.
    $OriginalClEnvironment = $env:CL
    try {
        if (-not [string]::IsNullOrWhiteSpace($env:CL)) {
            $env:CL = [regex]::Replace(
                $env:CL,
                '(?i)(^|\s)/D_SILENCE_STDEXT_HASH_DEPRECATION_WARNINGS(?=\s|$)',
                ' '
            ).Trim()
        }
        & $MSBuild @MsbuildArgs
        $MsbuildExitCode = $LASTEXITCODE
    }
    finally {
        $env:CL = $OriginalClEnvironment
    }

    if ($MsbuildExitCode -ne 0) {
        Write-Host "MSBuild log: $BuildLog" -ForegroundColor Yellow
        Stop-Build 'MSBuild failed. Review the first compiler/linker error in the build log.'
    }

    # -------------------------------------------------------------------------
    # 6. Locate the output DLL and verify that it is a 32-bit x86 PE file.
    # -------------------------------------------------------------------------
    $BuiltDll = Get-ChildItem -LiteralPath $BuildRoot -Filter 'CvGameCoreDLL_Expansion2Win32Mod.dll' -Recurse -File |
        Select-Object -First 1
    if (-not $BuiltDll) {
        $BuiltDll = Get-ChildItem -LiteralPath $BuildRoot -Filter '*.dll' -Recurse -File |
            Select-Object -First 1
    }
    if (-not $BuiltDll) {
        Stop-Build 'MSBuild returned success but no DLL was produced.'
    }

    $Bytes = [System.IO.File]::ReadAllBytes($BuiltDll.FullName)
    if ($Bytes.Length -lt 256 -or [BitConverter]::ToUInt16($Bytes, 0) -ne 0x5A4D) {
        Stop-Build 'The built output is not a valid Windows PE image.'
    }
    $PeOffset = [BitConverter]::ToInt32($Bytes, 0x3C)
    if ($PeOffset -lt 0 -or ($PeOffset + 6) -gt $Bytes.Length) {
        Stop-Build 'Invalid PE header in the built DLL.'
    }
    $Machine = [BitConverter]::ToUInt16($Bytes, $PeOffset + 4)
    if ($Machine -ne 0x014c) {
        Stop-Build ("Wrong DLL architecture: PE Machine=0x{0:X4}; Civilization V requires x86 (0x014C)." -f $Machine)
    }
    Write-Host "Validated x86 DLL: $($BuiltDll.FullName)" -ForegroundColor Green

    if ($ValidateOnly) {
        Write-Host "`nVC9 toolchain validation passed. Baseline DLL left in: $BuildRoot" -ForegroundColor Green
        exit 0
    }

    # -------------------------------------------------------------------------
    # 7. Assemble the player payload from only the files changed by this patch.
    # -------------------------------------------------------------------------
    Write-Step 'Preparing the player installation payload'
    if (Test-Path -LiteralPath $PayloadRoot) {
        Remove-Item -LiteralPath $PayloadRoot -Recurse -Force
    }

    $TargetFolder = "Tournament Mod V$TournamentTag"
    $TargetRoot = Join-Path $PayloadRoot $TargetFolder
    $TargetDllPath = Join-Path $TargetRoot 'CvGameCore_Expansion2.dll'
    New-Item -ItemType Directory -Path (Split-Path -Parent $TargetDllPath) -Force | Out-Null
    Copy-Item -LiteralPath $BuiltDll.FullName -Destination $TargetDllPath -Force

    $UiSource = Join-Path $SourceRoot 'UI'
    $UiTarget = Join-Path $TargetRoot 'UI'
    $UiFiles = @(
        'InGame.lua',
        'InGame.xml',
        'GameMenu.lua',
        'MiniMapPanel.lua',
        'MiniMapPanel.xml',
        'ResourceInfographic.lua',
        'ResourceInfographic.xml',
        'SnowveTurnResetLock.lua',
        'SnowveTurnResetLock.xml'
    )
    New-Item -ItemType Directory -Path $UiTarget -Force | Out-Null
    foreach ($FileName in $UiFiles) {
        $SourceFile = Join-Path $UiSource $FileName
        if (-not (Test-Path -LiteralPath $SourceFile -PathType Leaf)) {
            Stop-Build "Generated UI file is missing: $SourceFile. Check ui_check.bat and the source patch."
        }
        Copy-Item -LiteralPath $SourceFile -Destination (Join-Path $UiTarget $FileName) -Force
    }

    $OverrideSource = Join-Path $SourceRoot 'Override'
    $OverrideTarget = Join-Path $TargetRoot 'Override'
    New-Item -ItemType Directory -Path $OverrideTarget -Force | Out-Null
    foreach ($FileName in @('CIV5Units.xml', 'CIV5Units_Mongol.xml')) {
        $SourceFile = Join-Path $OverrideSource $FileName
        if (-not (Test-Path -LiteralPath $SourceFile -PathType Leaf)) {
            Stop-Build "Patched Override file is missing: $SourceFile"
        }
        Copy-Item -LiteralPath $SourceFile -Destination (Join-Path $OverrideTarget $FileName) -Force
    }

    # Snowve 9.4.0 stores its minimap button textures in UI\Art. Civ5 resolves
    # textures referenced by MiniMapPanel.xml from this location.
    $ArtSourceRoot = Join-Path $UiSource 'Art'
    $ArtTarget = Join-Path $UiTarget 'Art'
    New-Item -ItemType Directory -Path $ArtTarget -Force | Out-Null
    foreach ($ArtName in @('DC45_SnowveTurnReset.dds', 'DC45_SnowveMapInfo.dds')) {
        $ArtSource = Join-Path $ArtSourceRoot $ArtName
        if (-not (Test-Path -LiteralPath $ArtSource -PathType Leaf)) {
            Stop-Build "Required UI button artwork is missing: $ArtSource"
        }
        Copy-Item -LiteralPath $ArtSource -Destination (Join-Path $ArtTarget $ArtName) -Force
    }

    # New UI contexts use the Tournament TwCenMT22 font. Apply-Patches.ps1
    # validates the GGXML and every referenced DDS atlas. Fonts are existing
    # Tournament assets and are deliberately left untouched by the release.

    Write-Step 'Creating the player installation ZIP'
    if (Test-Path -LiteralPath $PackageRoot) {
        Remove-Item -LiteralPath $PackageRoot -Recurse -Force
    }
    New-Item -ItemType Directory -Path $PackageRoot -Force | Out-Null

    foreach ($Name in @('Install.bat', 'Uninstall.bat', 'Install-Module.ps1', 'Uninstall-Module.ps1')) {
        $SourceFile = Join-Path (Join-Path $Root 'Installer') $Name
        if (-not (Test-Path -LiteralPath $SourceFile -PathType Leaf)) {
            Stop-Build "Installer file is missing: $SourceFile"
        }
        Copy-Item -LiteralPath $SourceFile -Destination $PackageRoot -Force
    }
    $ReleaseReadme = Get-Content -LiteralPath (Join-Path $Root 'README_RELEASE.txt') -Raw
    $ReleaseReadme = $ReleaseReadme.Replace('{TOURNAMENT_TAG}', $TournamentTag)
    $ReleaseReadme = $ReleaseReadme.Replace('{PACKAGE_FOLDER}', $PackageFolderName)
    Set-Content -LiteralPath (Join-Path $PackageRoot 'README_RELEASE.txt') -Value $ReleaseReadme -Encoding UTF8

    $PatchHashItems = foreach ($PatchName in @('MapRestart.patch', 'TurnReset.patch', 'UIAndResources.patch', 'TeamPlotMarks.patch')) {
        $PatchPath = Join-Path (Join-Path $Root 'Patches') $PatchName
        $PatchDigest = (Get-FileHash -LiteralPath $PatchPath -Algorithm SHA256).Hash
        $PatchName + '=' + $PatchDigest
    }
    $PatchHash = $PatchHashItems -join '; '
    $BuildInfo = @(
        'Civ5 MP Enhancements - build manifest',
        "Tournament tag: $TournamentTag",
        "Tournament commit: $(& git.exe -C $SourceRoot rev-parse HEAD)",
        "Enhancements source patch SHA256: $PatchHash",
        "Build time (UTC): $([DateTime]::UtcNow.ToString('o'))",
        'Toolchain: Visual Studio MSBuild 18 + VC9 SP1 (v90), Win32',
        'The DLL was compiled from the locally patched Tournament source.'
    )
    Set-Content -LiteralPath (Join-Path $PackageRoot 'BUILD_INFO.txt') -Value $BuildInfo -Encoding UTF8

    $PackagePayloadRoot = Join-Path $PackageRoot 'Payload'
    New-Item -ItemType Directory -Path $PackagePayloadRoot -Force | Out-Null
    Copy-Item -Path (Join-Path $PayloadRoot '*') -Destination $PackagePayloadRoot -Recurse -Force

    $PayloadFiles = @(Get-ChildItem -LiteralPath $PackagePayloadRoot -Recurse -File)
    if ($PayloadFiles.Count -lt 10) {
        Stop-Build "Player payload looks incomplete: only $($PayloadFiles.Count) files were assembled."
    }

    New-Item -ItemType Directory -Path $DistRoot -Force | Out-Null
    $ZipPath = Join-Path $DistRoot ($PackageFolderName + ".zip")
    if (Test-Path -LiteralPath $ZipPath) {
        Remove-Item -LiteralPath $ZipPath -Force
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory(
        $PackageRoot,
        $ZipPath,
        [System.IO.Compression.CompressionLevel]::Optimal,
        $true
    )

    if (-not (Test-Path -LiteralPath $ZipPath -PathType Leaf) -or (Get-Item -LiteralPath $ZipPath).Length -lt 100000) {
        Stop-Build 'The player installation ZIP was not created or is unexpectedly small.'
    }

    $ZipCheck = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        # ZipArchive implementations can expose slash styles differently. Normalize
        # before comparing, so the check validates entries rather than separators.
        $EntryNames = @($ZipCheck.Entries | ForEach-Object { $_.FullName.Replace('\', '/').TrimStart('/') })
        $RequiredEntries = @(
            ($PackageFolderName + '/Install.bat'),
            ($PackageFolderName + '/Uninstall.bat'),
            ($PackageFolderName + '/Install-Module.ps1'),
            ($PackageFolderName + '/Uninstall-Module.ps1'),
            ($PackageFolderName + '/README_RELEASE.txt'),
            ($PackageFolderName + "/Payload/$TargetFolder/CvGameCore_Expansion2.dll"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/InGame.lua"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/InGame.xml"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/MiniMapPanel.lua"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/MiniMapPanel.xml"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/GameMenu.lua"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/ResourceInfographic.lua"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/ResourceInfographic.xml"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/SnowveTurnResetLock.lua"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/SnowveTurnResetLock.xml"),
            ($PackageFolderName + "/Payload/$TargetFolder/Override/CIV5Units.xml"),
            ($PackageFolderName + "/Payload/$TargetFolder/Override/CIV5Units_Mongol.xml"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/Art/DC45_SnowveMapInfo.dds"),
            ($PackageFolderName + "/Payload/$TargetFolder/UI/Art/DC45_SnowveTurnReset.dds")
        )
        foreach ($RequiredEntry in $RequiredEntries) {
            if ($EntryNames -notcontains $RequiredEntry) {
                Stop-Build "Player ZIP is missing required entry: $RequiredEntry"
            }
        }
        if (@($EntryNames | Where-Object { $_ -match '(^|/)CvTurnReset\.cpp$' }).Count -gt 0) {
            Stop-Build 'The player ZIP unexpectedly contains C++ source instead of only the prebuilt game payload.'
        }
    }
    finally {
        $ZipCheck.Dispose()
    }

    Write-Host "`nPLAYER ZIP CREATED: $ZipPath" -ForegroundColor Green
    Write-Host ("This is the single archive to distribute to players. Package folder: $PackageFolderName") -ForegroundColor Green
}
catch {
    Write-Host "`nBUILD ERROR: $($_.Exception.Message)" -ForegroundColor Red
    if (Test-Path -LiteralPath (Join-Path $WorkRoot 'msbuild.log')) {
        Write-Host "MSBuild log: $(Join-Path $WorkRoot 'msbuild.log')" -ForegroundColor Yellow
    }
    exit 1
}
