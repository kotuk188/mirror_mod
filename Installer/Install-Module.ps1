$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

function Invoke-RobocopyMirror([string]$Source, [string]$Destination) {
    if (-not (Test-Path -LiteralPath $Source -PathType Container)) {
        throw "Required directory is missing: $Source"
    }
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    & robocopy.exe $Source $Destination /MIR /COPY:DAT /DCOPY:DAT /R:2 /W:1 /NFL /NDL /NJH /NJS | Out-Null
    $Code = $LASTEXITCODE
    if ($Code -ge 8) { throw "Robocopy failed ($Code): '$Source' -> '$Destination'" }
}

function Restore-OriginalFiles($State, [string]$BackupRoot, [string]$DlcRoot) {
    if ($State.UIChanged) {
        $UiBackup = Join-Path $BackupRoot $State.UIBackupRelativePath
        $UiTarget = Join-Path (Join-Path $DlcRoot $State.TournamentFolder) 'UI'
        Invoke-RobocopyMirror -Source $UiBackup -Destination $UiTarget
    }

    foreach ($Entry in @($State.Files)) {
        $Target = Join-Path $DlcRoot $Entry.RelativePath
        if ($Entry.ExistedBeforeInstall) {
            $Backup = Join-Path $BackupRoot $Entry.BackupRelativePath
            if (-not (Test-Path -LiteralPath $Backup -PathType Leaf)) {
                throw "Required backup is missing: $Backup"
            }
            New-Item -ItemType Directory -Path (Split-Path -Parent $Target) -Force | Out-Null
            Copy-Item -LiteralPath $Backup -Destination $Target -Force
        }
        elseif (Test-Path -LiteralPath $Target -PathType Leaf) {
            Remove-Item -LiteralPath $Target -Force
        }
    }

    foreach ($RelativeDir in @($State.CreatedDirectories | Sort-Object { $_.Length } -Descending)) {
        $Directory = Join-Path $DlcRoot $RelativeDir
        if (Test-Path -LiteralPath $Directory -PathType Container) {
            $Children = @(Get-ChildItem -LiteralPath $Directory -Force -ErrorAction SilentlyContinue)
            if ($Children.Count -eq 0) { Remove-Item -LiteralPath $Directory -Force }
        }
    }
}

$ModRoot = [System.IO.Path]::GetFullPath($PSScriptRoot)
$DlcRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent $ModRoot))
$PayloadRoot = Join-Path $ModRoot 'Payload'
$BackupRoot = Join-Path $ModRoot '_backup'
$StateFile = Join-Path $BackupRoot 'install-state.json'

try {
    if (-not (Test-Path -LiteralPath $PayloadRoot -PathType Container)) {
        throw "Payload folder not found: $PayloadRoot"
    }
    if (Test-Path -LiteralPath $BackupRoot) {
        throw "Backup folder already exists: $BackupRoot. Run Uninstall.bat or inspect the previous backup first."
    }

    $PayloadFiles = @(Get-ChildItem -LiteralPath $PayloadRoot -Recurse -File)
    if ($PayloadFiles.Count -lt 13) {
        throw "Payload is incomplete: only $($PayloadFiles.Count) files found. Nothing was installed."
    }

    # The release ZIP is versioned, but the installed Tournament folder may use
    # a different tag spelling (including a Cyrillic 'а'). Locate the one actual
    # Tournament folder by prefix, and reject ambiguous installations.
    $TournamentCandidates = @(
        Get-ChildItem -LiteralPath $DlcRoot -Directory |
            Where-Object { $_.Name.StartsWith('Tournament Mod', [System.StringComparison]::OrdinalIgnoreCase) }
    )
    if ($TournamentCandidates.Count -eq 0) {
        throw "No folder beginning with 'Tournament Mod' was found in Assets\DLC: $DlcRoot"
    }
    if ($TournamentCandidates.Count -gt 1) {
        $CandidateNames = ($TournamentCandidates | ForEach-Object { $_.Name }) -join '; '
        throw "More than one folder beginning with 'Tournament Mod' was found. Keep only the active Tournament folder or rename/remove duplicates: $CandidateNames"
    }
    $TournamentFolder = $TournamentCandidates[0].Name
    $TournamentRoot = Join-Path $DlcRoot $TournamentFolder
    $TargetDll = Join-Path $TournamentRoot 'CvGameCore_Expansion2.dll'
    $TargetUI = Join-Path $TournamentRoot 'UI'

    if (-not (Test-Path -LiteralPath $TargetDll -PathType Leaf)) {
        throw "Original Tournament DLL not found: $TargetDll"
    }
    if (-not (Test-Path -LiteralPath $TargetUI -PathType Container)) {
        throw "Tournament UI folder not found: $TargetUI"
    }

    # The release contains a single versioned Tournament payload root. Its tag
    # identifies the build, while the actual destination is the detected folder.
    $PayloadTopFolders = @(
        $PayloadFiles | ForEach-Object {
            $Relative = $_.FullName.Substring($PayloadRoot.TrimEnd('\').Length).TrimStart('\')
            ($Relative -split '[\\/]')[0]
        } | Select-Object -Unique
    )
    if ($PayloadTopFolders.Count -ne 1 -or
        -not $PayloadTopFolders[0].StartsWith('Tournament Mod', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'Payload must contain exactly one top-level folder beginning with Tournament Mod.'
    }
    $PayloadTournamentFolder = $PayloadTopFolders[0]
    $PayloadPrefix = $PayloadTournamentFolder + '\'

    $PayloadEntries = @()
    foreach ($File in $PayloadFiles) {
        $PackageRelative = $File.FullName.Substring($PayloadRoot.TrimEnd('\').Length).TrimStart('\')
        $PackageRelative = $PackageRelative.Replace('/', '\')
        if (-not $PackageRelative.StartsWith($PayloadPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Unexpected payload path outside the Tournament folder: $PackageRelative"
        }
        $Suffix = $PackageRelative.Substring($PayloadPrefix.Length)
        if ([string]::IsNullOrWhiteSpace($Suffix)) { throw 'Invalid empty payload file path.' }
        $Relative = Join-Path $TournamentFolder $Suffix
        $TargetFull = [System.IO.Path]::GetFullPath((Join-Path $DlcRoot $Relative))
        $DlcPrefix = $DlcRoot.TrimEnd('\') + '\'
        if (-not $TargetFull.StartsWith($DlcPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Payload path escapes Assets\DLC: $Relative"
        }
        $PayloadEntries += [PSCustomObject]@{
            File = $File
            RelativePath = $Relative
        }
    }

    $RelativePaths = @($PayloadEntries | ForEach-Object { $_.RelativePath })
    if (-not ($RelativePaths | Where-Object { $_ -like "$TournamentFolder\UI\*" })) {
        throw 'Payload has no Tournament UI files; refusing an incomplete release.'
    }
    if (-not ($RelativePaths | Where-Object { $_ -ieq "$TournamentFolder\CvGameCore_Expansion2.dll" })) {
        throw 'Payload does not contain the combined Tournament DLL.'
    }

    # Resolve every font used by the new UI against the installed Tournament
    # Fonts folder, then check every DDS atlas referenced by each GGXML. This
    # catches missing/malformed fonts before the installer changes any files.
    $UsedFontNames = @{}
    foreach ($Entry in $PayloadEntries) {
        if ($Entry.RelativePath -match '\\UI\\(ResourceInfographic|SnowveTurnResetLock)\.xml$') {
            try {
                $UiFontXml = [xml][System.IO.File]::ReadAllText($Entry.File.FullName, [System.Text.Encoding]::UTF8)
            }
            catch {
                throw "UI XML is invalid: $($Entry.File.FullName). $($_.Exception.Message)"
            }
            foreach ($FontNode in @($UiFontXml.SelectNodes('//*[@Font]'))) {
                $FontName = [string]$FontNode.GetAttribute('Font')
                if (-not [string]::IsNullOrWhiteSpace($FontName)) {
                    $UsedFontNames[$FontName] = $true
                }
            }
        }
    }
    if ($UsedFontNames.Count -eq 0) {
        throw 'Could not identify any font references in the new UI XML. Nothing was installed.'
    }

    $FontRoot = Join-Path $TournamentRoot 'Fonts'
    foreach ($FontName in @($UsedFontNames.Keys)) {
        $FontDefinitionPath = Join-Path $FontRoot ($FontName + '.ggxml')
        if (-not (Test-Path -LiteralPath $FontDefinitionPath -PathType Leaf)) {
            throw "Tournament font definition is missing: $FontDefinitionPath. No game files were changed."
        }
        try {
            $FontDefinition = [xml][System.IO.File]::ReadAllText($FontDefinitionPath, [System.Text.Encoding]::UTF8)
        }
        catch {
            throw "Tournament font definition is invalid XML: $FontDefinitionPath. $($_.Exception.Message)"
        }
        $TextureNodes = @($FontDefinition.SelectNodes('//texture[@src]'))
        if ($TextureNodes.Count -eq 0) {
            throw "Tournament font definition contains no texture sources: $FontDefinitionPath. No game files were changed."
        }
        foreach ($TextureNode in $TextureNodes) {
            $TextureName = [string]$TextureNode.GetAttribute('src')
            $TexturePath = Join-Path $FontRoot $TextureName
            if (-not (Test-Path -LiteralPath $TexturePath -PathType Leaf)) {
                throw "Tournament font '$FontName' references a missing DDS atlas: $TexturePath. No game files were changed."
            }
        }
    }

    $UiChanged = $true
    $UiBackupRelative = 'Tournament_UI'
    $FileEntries = @()
    $CreatedDirs = @{}
    $UiPrefix = "$TournamentFolder\UI\"

    foreach ($Relative in $RelativePaths) {
        $IsUi = $Relative.StartsWith($UiPrefix, [System.StringComparison]::OrdinalIgnoreCase)
        $Target = Join-Path $DlcRoot $Relative
        if (-not $IsUi) {
            $Existed = Test-Path -LiteralPath $Target -PathType Leaf
            $BackupRelative = if ($Existed) { Join-Path 'files' $Relative } else { $null }
            $FileEntries += [PSCustomObject]@{
                RelativePath = $Relative
                ExistedBeforeInstall = $Existed
                BackupRelativePath = $BackupRelative
            }
        }

        $Parent = Split-Path -Parent $Target
        while ($Parent -and $Parent.StartsWith($DlcRoot.TrimEnd('\') + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            if (-not (Test-Path -LiteralPath $Parent -PathType Container)) {
                $ParentRelative = $Parent.Substring($DlcRoot.TrimEnd('\').Length).TrimStart('\')
                $CreatedDirs[$ParentRelative] = $true
            }
            $Next = Split-Path -Parent $Parent
            if ($Next -eq $Parent) { break }
            $Parent = $Next
        }
    }

    # Complete every backup before the first game file is changed.
    New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null
    try {
        Invoke-RobocopyMirror -Source $TargetUI -Destination (Join-Path $BackupRoot $UiBackupRelative)
        foreach ($Entry in $FileEntries) {
            if ($Entry.ExistedBeforeInstall) {
                $Target = Join-Path $DlcRoot $Entry.RelativePath
                $Backup = Join-Path $BackupRoot $Entry.BackupRelativePath
                New-Item -ItemType Directory -Path (Split-Path -Parent $Backup) -Force | Out-Null
                Copy-Item -LiteralPath $Target -Destination $Backup -Force
            }
        }

        $State = [PSCustomObject]@{
            Version = 1
            InstalledAt = (Get-Date).ToString('o')
            TournamentFolder = $TournamentFolder
            UIChanged = $UiChanged
            UIBackupRelativePath = $UiBackupRelative
            Files = $FileEntries
            CreatedDirectories = @($CreatedDirs.Keys)
        }
        $State | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $StateFile -Encoding UTF8
    }
    catch {
        if (Test-Path -LiteralPath $BackupRoot) {
            Remove-Item -LiteralPath $BackupRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw "Backup preparation failed. No game files were changed. $($_.Exception.Message)"
    }

    try {
        foreach ($Entry in $PayloadEntries) {
            $Target = Join-Path $DlcRoot $Entry.RelativePath
            $TargetDir = Split-Path -Parent $Target
            New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
            Copy-Item -LiteralPath $Entry.File.FullName -Destination $Target -Force
        }
        Write-Host "Installation completed in '$TournamentRoot'." -ForegroundColor Green
        Write-Host 'Original Tournament DLL and complete UI folder are backed up.' -ForegroundColor Green
        Write-Host 'Run Uninstall.bat to restore the previous Tournament installation.' -ForegroundColor Green
    }
    catch {
        $InstallError = $_.Exception.Message
        try {
            Restore-OriginalFiles -State $State -BackupRoot $BackupRoot -DlcRoot $DlcRoot
            Remove-Item -LiteralPath $BackupRoot -Recurse -Force
            throw "Installation failed; original files were restored. $InstallError"
        }
        catch {
            if ($_.Exception.Message -like 'Installation failed; original files were restored.*') { throw }
            throw "Installation failed and automatic rollback was incomplete: $($_.Exception.Message). Keep the backup folder: $BackupRoot"
        }
    }
}
catch {
    Write-Host "INSTALL ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
