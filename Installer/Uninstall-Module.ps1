$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

function Invoke-RobocopyMirror([string]$Source, [string]$Destination) {
    if (-not (Test-Path -LiteralPath $Source -PathType Container)) {
        throw "Required backup directory is missing: $Source"
    }
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    & robocopy.exe $Source $Destination /MIR /COPY:DAT /DCOPY:DAT /R:2 /W:1 /NFL /NDL /NJH /NJS | Out-Null
    $Code = $LASTEXITCODE
    if ($Code -ge 8) { throw "Robocopy failed ($Code): '$Source' -> '$Destination'" }
}

$ModRoot = [System.IO.Path]::GetFullPath($PSScriptRoot)
$DlcRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent $ModRoot))
$BackupRoot = Join-Path $ModRoot '_backup'
$StateFile = Join-Path $BackupRoot 'install-state.json'

try {
    if (-not (Test-Path -LiteralPath $StateFile -PathType Leaf)) {
        Write-Host 'No installation state found. The game files were not changed.' -ForegroundColor Yellow
        exit 0
    }

    $State = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json
    if ($State.Version -ne 1 -or [string]::IsNullOrWhiteSpace($State.TournamentFolder)) {
        throw 'The installation state file is invalid. No files were restored or deleted.'
    }

    # Validate all backups before restoring anything.
    if ($State.UIChanged) {
        $UiBackup = Join-Path $BackupRoot $State.UIBackupRelativePath
        if (-not (Test-Path -LiteralPath $UiBackup -PathType Container)) {
            throw "The complete UI backup is missing: $UiBackup. Nothing was changed."
        }
    }
    foreach ($Entry in @($State.Files)) {
        if ($Entry.ExistedBeforeInstall) {
            $Backup = Join-Path $BackupRoot $Entry.BackupRelativePath
            if (-not (Test-Path -LiteralPath $Backup -PathType Leaf)) {
                throw "A required file backup is missing: $Backup. Nothing was changed."
            }
        }
    }

    $TournamentRoot = Join-Path $DlcRoot $State.TournamentFolder
    if (-not (Test-Path -LiteralPath $TournamentRoot -PathType Container)) {
        throw "Tournament folder is missing: $TournamentRoot. Backups have been kept."
    }

    if ($State.UIChanged) {
        Write-Host 'Restoring the original complete Tournament UI folder...' -ForegroundColor Cyan
        Invoke-RobocopyMirror -Source (Join-Path $BackupRoot $State.UIBackupRelativePath) -Destination (Join-Path $TournamentRoot 'UI')
    }

    foreach ($Entry in @($State.Files)) {
        $Target = Join-Path $DlcRoot $Entry.RelativePath
        if ($Entry.ExistedBeforeInstall) {
            $Backup = Join-Path $BackupRoot $Entry.BackupRelativePath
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

    Write-Host 'Original Tournament DLL and complete UI folder restored.' -ForegroundColor Green
    Write-Host 'Removing the installer folder and its backups...' -ForegroundColor Cyan

    # Delete the package from a detached process after this PowerShell process exits.
    $CleanupScript = Join-Path $env:TEMP ('Civ5_MP_Enhancements_cleanup_' + [Guid]::NewGuid().ToString('N') + '.cmd')
    $CleanupContent = @"
@echo off
timeout /t 3 /nobreak >nul
rmdir /s /q "$ModRoot"
del "%%~f0"
"@
    Set-Content -LiteralPath $CleanupScript -Value $CleanupContent -Encoding ASCII
    Start-Process -FilePath $env:ComSpec -ArgumentList @('/c', "`"$CleanupScript`"") -WindowStyle Hidden
}
catch {
    Write-Host "UNINSTALL ERROR: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Do not delete this folder; backups are kept at: $BackupRoot" -ForegroundColor Yellow
    exit 1
}
