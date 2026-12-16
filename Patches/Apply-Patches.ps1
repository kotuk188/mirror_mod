[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$SourceRoot
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

function Stop-Patch([string]$Message) { throw $Message }

$SourceRoot = [System.IO.Path]::GetFullPath($SourceRoot)
if (-not (Test-Path -LiteralPath $SourceRoot -PathType Container)) {
    Stop-Patch "Tournament source folder not found: $SourceRoot"
}

# The Builder accepts any Tournament tag whose source can take this local patch.
# Compatibility is checked against the actual source tree below using git apply --check.
$ActualCommit = (& git.exe -C $SourceRoot rev-parse HEAD 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0) {
    Stop-Patch 'Could not identify the checked-out Tournament source revision.'
}

$PatchNames = @(
    'MapRestart.patch',
    'TurnReset.patch',
    'UIAndResources.patch',
    'TeamPlotMarks.patch'
)

foreach ($PatchName in $PatchNames) {
    $PatchPath = Join-Path $PSScriptRoot $PatchName
    if (-not (Test-Path -LiteralPath $PatchPath -PathType Leaf)) {
        Stop-Patch "Required source patch is missing: $PatchPath"
    }
}

Write-Host ("Applying modular enhancement patches to Tournament revision $ActualCommit in dependency order...") -ForegroundColor Cyan
foreach ($PatchName in $PatchNames) {
    $PatchPath = Join-Path $PSScriptRoot $PatchName
    Write-Host "  Checking $PatchName against the current source state" -ForegroundColor DarkCyan
    & git.exe -C $SourceRoot apply --check --binary $PatchPath
    if ($LASTEXITCODE -ne 0) {
        Stop-Patch "git apply --check failed for $PatchName. Earlier patches in the sequence were already applied; the Builder will fetch a fresh source tree on the next build."
    }
    Write-Host "  Applying $PatchName" -ForegroundColor DarkCyan
    & git.exe -C $SourceRoot apply --binary $PatchPath
    if ($LASTEXITCODE -ne 0) {
        Stop-Patch "git apply failed while applying $PatchName. The Builder will fetch a fresh source tree on the next build."
    }
}

# Generate the Tournament UI using its own UI integration script. The patch
# adds its new contexts to tmp\ui and adds their copy commands to ui_check.bat.
$UiCheck = Join-Path $SourceRoot 'ui_check.bat'
if (-not (Test-Path -LiteralPath $UiCheck -PathType Leaf)) {
    Stop-Patch 'Tournament ui_check.bat was not found.'
}
Write-Host 'Generating Tournament UI files...' -ForegroundColor Cyan
$UiProcess = Start-Process -FilePath $env:ComSpec `
    -ArgumentList @('/d', '/c', "`"$UiCheck`"") `
    -WorkingDirectory $SourceRoot -Wait -PassThru -NoNewWindow
if ($UiProcess.ExitCode -ne 0) {
    Stop-Patch "ui_check.bat failed with exit code $($UiProcess.ExitCode)."
}

$RequiredUi = @(
    'InGame.lua',
    'InGame.xml',
    'MiniMapPanel.lua',
    'MiniMapPanel.xml',
    'GameMenu.lua',
    'ResourceInfographic.lua',
    'ResourceInfographic.xml',
    'SnowveTurnResetLock.lua',
    'SnowveTurnResetLock.xml'
)
$UiRoot = Join-Path $SourceRoot 'UI'
foreach ($FileName in $RequiredUi) {
    $FilePath = Join-Path $UiRoot $FileName
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        Stop-Patch "UI generation did not produce required file: $FilePath"
    }
}

$UiLua = Join-Path $UiRoot 'InGame.lua'
$UiMiniMapLua = Join-Path $UiRoot 'MiniMapPanel.lua'
$UiMiniMapXml = Join-Path $UiRoot 'MiniMapPanel.xml'
$UiLockLua = Join-Path $UiRoot 'SnowveTurnResetLock.lua'
$UiOverride = Join-Path $SourceRoot 'Override\CIV5Units_Mongol.xml'
if ((Get-Content -LiteralPath $UiLua -Raw) -notmatch 'ContextPtr:LoadNewContext\("ResourceInfographic"\)') {
    Stop-Patch 'InGame.lua does not load the ResourceInfographic XML/Lua context.'
}
if ((Get-Content -LiteralPath $UiMiniMapLua -Raw) -notmatch 'LuaEvents\.SnowveResourceInfographicOpen') {
    Stop-Patch 'MiniMapPanel.lua does not open the ResourceInfographic context through its Lua event.'
}
$RestartGameMenuLua = Join-Path $UiRoot 'GameMenu.lua'
$RestartGameMenuLuaText = Get-Content -LiteralPath $RestartGameMenuLua -Raw
if ($RestartGameMenuLuaText -notmatch 'Controls\.RestartGameButton') {
    Stop-Patch 'GameMenu.lua does not wire the native Restart entry in the in-game menu.'
}
if ($RestartGameMenuLuaText -notmatch 'Game\.CanRestartMap\(\)' -or $RestartGameMenuLuaText -notmatch 'Game\.RequestMapRestart\(\)' -or $RestartGameMenuLuaText -notmatch 'Matchmaking\.IsHost\(\)') {
    Stop-Patch 'GameMenu.lua does not restrict synchronized Map Restart to the host or call the DLL request.'
}
$RestartMiniMapLuaText = Get-Content -LiteralPath $UiMiniMapLua -Raw
if ($RestartMiniMapLuaText -match 'Controls\.MapRestartButton|UpdateMapRestartButton') {
    Stop-Patch 'Map Restart must be exposed in GameMenu.lua, not as a separate minimap toolbar button.'
}
$RestartLockLuaText = Get-Content -LiteralPath $UiLockLua -Raw
if ($RestartLockLuaText -notmatch 'Game\.IsMapRestartPending') {
    Stop-Patch 'SnowveTurnResetLock.lua does not lock gameplay input while Map Restart is pending.'
}
$InGameXmlText = [System.IO.File]::ReadAllText((Join-Path $UiRoot 'InGame.xml'), [System.Text.Encoding]::UTF8)
if ($InGameXmlText -notmatch 'FileName="SnowveTurnResetLock"') {
    Stop-Patch 'InGame.xml does not register the SnowveTurnResetLock XML context.'
}
$InGameMarksText = Get-Content -LiteralPath $UiLua -Raw
if ($InGameMarksText -notmatch 'GameEvents\.AddMapPing\.Add\(OnNetworkMapPing\)' -or
    $InGameMarksText -notmatch 'Network\.SendGiftUnit\(product, -13\)' -or
    $InGameMarksText -notmatch 'aTeams\[activeTeamID\]' -or
    $InGameMarksText -notmatch 'newInterfaceMode == InterfaceModeTypes\.INTERFACEMODE_PING') {
    Stop-Patch 'InGame.lua does not preserve the network map-ping flow for persistent team-only marks with the normal cursor.'
}
if ($InGameMarksText -match 'g_LocalTeamPlotMarks') {
    Stop-Patch 'Team plot marks must use the network AddMapPing event, not client-only predicted marks.'
}

# Validate the actual generated UI XML files before C++ compilation. This catches
# malformed/missing popup markup instead of returning a player ZIP that fails at click time.
foreach ($XmlName in @('ResourceInfographic.xml', 'MiniMapPanel.xml', 'InGame.xml', 'SnowveTurnResetLock.xml')) {
    $XmlPath = Join-Path $UiRoot $XmlName
    try {
        # Read UTF-8 explicitly; Windows PowerShell 5 otherwise falls back to
        # the machine ANSI code page for BOM-less XML files.
        $XmlText = [System.IO.File]::ReadAllText($XmlPath, [System.Text.Encoding]::UTF8)
        $null = [xml]$XmlText
    }
    catch {
        Stop-Patch "UI XML is not well-formed: $XmlPath. $($_.Exception.Message)"
    }
}
# Every explicit Font attribute in our added UI contexts must resolve to a
# real Tournament font definition and all DDS atlases referenced by its GGXML.
# TwCenMT28 is not present in the Tournament font bundle. The new UI uses
# TwCenMT22, whose GGXML and all referenced DDS atlases are present.
$FontRoot = Join-Path $SourceRoot 'Fonts'
if (-not (Test-Path -LiteralPath $FontRoot -PathType Container)) {
    Stop-Patch "Tournament Fonts folder is missing: $FontRoot"
}
$AvailableFonts = @{}
foreach ($FontFile in Get-ChildItem -LiteralPath $FontRoot -Filter '*.ggxml' -File) {
    $AvailableFonts[$FontFile.BaseName] = $true
}
foreach ($XmlName in @('ResourceInfographic.xml', 'SnowveTurnResetLock.xml')) {
    $XmlPath = Join-Path $UiRoot $XmlName
    $XmlText = [System.IO.File]::ReadAllText($XmlPath, [System.Text.Encoding]::UTF8)
    foreach ($Match in [regex]::Matches($XmlText, '\bFont="([^"]+)"')) {
        $FontName = $Match.Groups[1].Value
        if (-not $AvailableFonts.ContainsKey($FontName)) {
            Stop-Patch "UI context '$XmlName' references missing Tournament font '$FontName'. Available fonts: $(@($AvailableFonts.Keys | Sort-Object) -join ', ')"
        }

        $FontDefinitionPath = Join-Path $FontRoot ($FontName + '.ggxml')
        try {
            $FontDefinition = [xml][System.IO.File]::ReadAllText($FontDefinitionPath, [System.Text.Encoding]::UTF8)
        }
        catch {
            Stop-Patch "Tournament font definition is not valid XML: $FontDefinitionPath. $($_.Exception.Message)"
        }
        $TextureNodes = @($FontDefinition.SelectNodes('//texture[@src]'))
        if ($TextureNodes.Count -eq 0) {
            Stop-Patch "Tournament font definition contains no texture sources: $FontDefinitionPath"
        }
        foreach ($TextureNode in $TextureNodes) {
            $TextureName = [string]$TextureNode.GetAttribute('src')
            $TexturePath = Join-Path $FontRoot $TextureName
            if (-not (Test-Path -LiteralPath $TexturePath -PathType Leaf)) {
                Stop-Patch "Tournament font '$FontName' references a missing DDS atlas: $TexturePath"
            }
        }
    }
}
$DllRoot = Join-Path $SourceRoot 'CvGameCoreDLL_Expansion2'
$TurnResetSource = Join-Path $DllRoot 'CvTurnReset.cpp'
$MapRestartSource = Join-Path $DllRoot 'CvMapRestart.cpp'
$MapRestartHeader = Join-Path $DllRoot 'CvMapRestart.h'
foreach ($RequiredSource in @($TurnResetSource, $MapRestartSource, $MapRestartHeader)) {
    if (-not (Test-Path -LiteralPath $RequiredSource -PathType Leaf)) {
        Stop-Patch "Required separated gameplay source is missing: $RequiredSource"
    }
}
$DllProjectText = Get-Content -LiteralPath (Join-Path $DllRoot 'CvGameCoreDLL_Expansion2.vs2012.vcxproj') -Raw
foreach ($SourceName in @('CvTurnReset\.cpp', 'CvMapRestart\.cpp')) {
    if ($DllProjectText -notmatch $SourceName) {
        Stop-Patch "The VS2012 project does not include required source $SourceName."
    }
}
$TurnResetDllText = Get-Content -LiteralPath $TurnResetSource -Raw
if ($TurnResetDllText -match 'MAP_RESTART_|CanRestartMap|HandleMapRestartMessage') {
    Stop-Patch 'Map Restart implementation leaked back into CvTurnReset.cpp; keep the two gameplay modules separated.'
}
if ($TurnResetDllText -notmatch 'pCity->kill\(true, bUndoFirstCity\)') {
    Stop-Patch 'CvTurnReset.cpp does not route city undo through the capital-loss suppression path.'
}
$CitySourceText = Get-Content -LiteralPath (Join-Path $DllRoot 'CvCity.cpp') -Raw
if ($CitySourceText -notmatch 'HandleTurnResetCapitalRemoval\(bUndoFirstCity\)' -or $CitySourceText -notmatch 'SetHasLostCapital\(true, getOwner\(\)\)') {
    Stop-Patch 'CvCity.cpp is missing the Turn Reset capital-loss suppression while preserving normal capital-loss behavior.'
}
$PlayerSourceText = Get-Content -LiteralPath (Join-Path $DllRoot 'CvPlayer.cpp') -Raw
if ($PlayerSourceText -notmatch 'void CvPlayer::HandleTurnResetCapitalRemoval\(bool bUndoFirstCity\)') {
    Stop-Patch 'CvPlayer.cpp does not implement first-city/capital removal for Turn Reset.'
}
$RestartDllText = Get-Content -LiteralPath $MapRestartSource -Raw
foreach ($RequiredToken in @('CanRestartMap', 'RequestMapRestart', 'HandleMapRestartMessage', 'UpdateMapRestartTimeout', 'MAP_RESTART_MAP_SEED_MESSAGE_BASE', 'MAP_RESTART_SYNC_SEED_MESSAGE_BASE', 'MAP_RESTART_REQUEST_MESSAGE_BASE', 'MAP_RESTART_COMMIT_MESSAGE', 'MAP_RESTART_CANCEL_TIMEOUT_MESSAGE', 'MAP_RESTART_CLIENT_FAILSAFE_MS', 'HasReceivedTurnComplete', 'IsTurnResetPending()', 'CvPreGame::setMapRandomSeed', 'CvPreGame::setSyncRandomSeed', 'gDLL->RestartGame()', 'PrepareMapRestartTeamRestore')) {
    if ($RestartDllText -notmatch [regex]::Escape($RequiredToken)) {
        Stop-Patch "CvMapRestart.cpp is missing Map Restart implementation token: $RequiredToken"
    }
}
if ($RestartDllText -match 'init2\(\)|DoMapSetup|setupGraphical|GetTacticalAnalysisMap') {
    Stop-Patch 'CvMapRestart.cpp must use the engine-owned RestartGame lifecycle, not manual in-place game/map/graphics reinitialization.'
}
$MapRestartHeaderText = Get-Content -LiteralPath $MapRestartHeader -Raw
foreach ($HelperName in @('PrepareMapRestartTeamRestore', 'RestoreMapRestartTeamAssignments')) {
    if ($MapRestartHeaderText -notmatch $HelperName) {
        Stop-Patch "CvMapRestart.h does not declare $HelperName."
    }
}
$NetHandlerPath = Join-Path $SourceRoot 'CvGameCoreDLL_Expansion2\CvDllNetMessageHandler.cpp'
if ((Get-Content -LiteralPath $NetHandlerPath -Raw) -notmatch 'MAP_RESTART_MAP_SEED_MESSAGE_BASE' -or (Get-Content -LiteralPath $NetHandlerPath -Raw) -notmatch 'HandleMapRestartMessage') {
    Stop-Patch 'CvDllNetMessageHandler.cpp does not route the Map Restart network messages.'
}
$GameUpdatePath = Join-Path $SourceRoot 'CvGameCoreDLL_Expansion2\CvGame.cpp'
if ((Get-Content -LiteralPath $GameUpdatePath -Raw) -notmatch 'UpdateMapRestartTimeout\(\)') {
    Stop-Patch 'CvGame::update() does not service Map Restart disconnect/timeout handling.'
}
if ((Get-Content -LiteralPath $GameUpdatePath -Raw) -notmatch 'RestoreMapRestartTeamAssignments\(\)') {
    Stop-Patch 'CvGame::init() does not restore the already-selected teams after Shuffle Teams.'
}
$LuaGamePath = Join-Path $SourceRoot 'CvGameCoreDLL_Expansion2\Lua\CvLuaGame.cpp'
$LuaGameText = Get-Content -LiteralPath $LuaGamePath -Raw
foreach ($LuaMethod in @('CanRestartMap', 'RequestMapRestart', 'IsMapRestartPending')) {
    if ($LuaGameText -notmatch ('Method\(' + [regex]::Escape($LuaMethod) + '\)')) {
        Stop-Patch "CvLuaGame.cpp does not expose Game.$LuaMethod to Lua."
    }
}
# Team Plot Marks deliberately reuse Tournament's existing multiplayer Map Ping
# message (GiftUnit/-13 -> AddMapPing Lua hook). They do not add Game.* Lua
# bindings, CvGame-owned mark storage, or a custom CvDllNetMessageHandler route.
# Keep this validator aligned with that implementation so it does not demand
# obsolete GetTeamPlotMarks/DoTeamPlotMarkMessage symbols from an earlier design.
$NetMessageText = Get-Content -LiteralPath $NetHandlerPath -Raw
if ($NetMessageText -notmatch 'MOD_MESSAGE_MAP_PING\s*=\s*-13' -or
    $NetMessageText -notmatch 'LuaSupport::CallHook\(pkScriptSystem, "AddMapPing", args\.get\(\), bResult\)') {
    Stop-Patch 'CvDllNetMessageHandler.cpp does not expose the original multiplayer Map Ping (-13) message through the AddMapPing hook required by TeamPlotMarks.patch.'
}
$RestartOverrideText = [System.IO.File]::ReadAllText($UiOverride, [System.Text.Encoding]::UTF8)
foreach ($LocalizationKey in @('TXT_KEY_SNOWVE_MAP_RESTART_TT', 'TXT_KEY_SNOWVE_MAP_RESTART_PENDING', 'TXT_KEY_SNOWVE_MAP_RESTART_FAILED')) {
    if ($RestartOverrideText -notmatch [regex]::Escape($LocalizationKey)) {
        Stop-Patch "CIV5Units_Mongol.xml is missing Map Restart localization key: $LocalizationKey"
    }
}

$UiArtRoot = Join-Path $UiRoot 'Art'
foreach ($ArtName in @('DC45_SnowveMapInfo.dds', 'DC45_SnowveTurnReset.dds')) {
    $ArtFile = Join-Path $UiArtRoot $ArtName
    if (-not (Test-Path -LiteralPath $ArtFile -PathType Leaf)) {
        Stop-Patch "WEVE button artwork is missing from UI\Art: $ArtFile"
    }
}

Write-Host 'Turn Reset (CvTurnReset.cpp), Map Restart (CvMapRestart.cpp), resources and generated UI are ready.' -ForegroundColor Green
Write-Host 'WEVE is not downloaded during the build; the port is included in this Builder.' -ForegroundColor Green
