<#
.SYNOPSIS
    Isolated, accountable, reversible setup for Natively AI Assistant.
.DESCRIPTION
    Creates a fully sandboxed workspace, installs dependencies locally (no system
    pollution), logs every action with timestamps, and generates a revert script.
    Only system-wide change possible: MSVC Build Tools (if required).
    Run from an elevated shell ONLY if you agree to install VS Build Tools.
.PARAMETER Mode
    'dev'  = Run in development mode (npm start) [Default]
    'dist' = Build production distributable (npm run dist)
.PARAMETER Yes
    Auto-confirm all prompts (non-interactive mode)
.EXAMPLE
    .\setup-natively-isolated.ps1
    .\setup-natively-isolated.ps1 -Mode dist -Yes
#>
param(
    [ValidateSet('dev', 'dist')]
    [string]$Mode = 'dev',
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# CONFIGURATION -- bump these as needed
# ---------------------------------------------------------------------------
$NodeVersion   = '20.19.0'
$NodeUrl       = "https://nodejs.org/dist/v$NodeVersion/node-v$NodeVersion-win-x64.zip"
$GitVersion    = '2.49.0'
$GitUrl        = "https://github.com/git-for-windows/git/releases/download/v$GitVersion.windows.1/MinGit-$GitVersion-64-bit.zip"
$RustupUrl     = 'https://win.rustup.rs/x86_64'
$VsBuildToolsUrl = 'https://aka.ms/vs/17/release/vs_BuildTools.exe'
$RepoUrl       = 'https://github.com/mrme000m/natively-cluely-ai-assistant.git'

# ---------------------------------------------------------------------------
# GLOBAL STATE
# ---------------------------------------------------------------------------
$Timestamp     = Get-Date -Format 'yyyyMMdd-HHmmss'
$SandboxName   = "natively-sandbox"
$Workspace     = Join-Path $PWD $SandboxName
$ToolsDir      = Join-Path $Workspace 'tools'
$RepoDir       = Join-Path $Workspace 'repo'
$LogFile       = Join-Path $Workspace 'audit.log'
$ManifestFile  = Join-Path $Workspace 'manifest.json'
$RevertScript  = Join-Path $Workspace 'revert.ps1'

$Manifest = @{
    createdAt          = (Get-Date -Format 'o')
    workspace          = $Workspace
    mode               = $Mode
    toolsInstalled     = @()
    systemWideChanges  = @()
    sessionEnvVars     = @()
    filesCreated       = @()
    directoriesCreated = @()
}

# ---------------------------------------------------------------------------
# LOGGING
# ---------------------------------------------------------------------------
function Write-Log {
    param(
        [string]$Level = 'INFO',
        [string]$Message
    )
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'
    $line = "[$ts] [$Level] $Message"
    Add-Content -Path $LogFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
    switch ($Level) {
        'ERROR'   { Write-Host $line -ForegroundColor Red }
        'WARN'    { Write-Host $line -ForegroundColor Yellow }
        'SUCCESS' { Write-Host $line -ForegroundColor Green }
        'PROMPT'  { Write-Host $line -ForegroundColor Cyan -NoNewline }
        default   { Write-Host $line }
    }
}

function Initialize-Sandbox {
    New-Item -ItemType Directory -Path $Workspace -Force | Out-Null
    New-Item -ItemType Directory -Path $ToolsDir -Force | Out-Null
    $Manifest.directoriesCreated += $Workspace
    $Manifest.directoriesCreated += $ToolsDir
    Write-Log -Message "Sandbox initialized: $Workspace"
}

function Save-Manifest {
    $Manifest | ConvertTo-Json -Depth 10 | Set-Content -Path $ManifestFile -Encoding UTF8
    Write-Log -Message "Manifest saved to $ManifestFile"
}

# ---------------------------------------------------------------------------
# INTERACTIVE HELPERS
# ---------------------------------------------------------------------------
function Request-Consent {
    param([string]$PromptText)
    if ($Yes) { return $true }
    Write-Log -Level 'PROMPT' -Message "$PromptText [Y/n] "
    $resp = Read-Host
    return ($resp -eq '' -or $resp -match '^[Yy]')
}

function Test-Command {
    param([string]$Command)
    return [bool](Get-Command $Command -ErrorAction SilentlyContinue)
}

function Get-NodeVersion {
    if (Test-Command 'node') {
        try { return [version]((&node --version).TrimStart('v')) } catch { return $null }
    }
    return $null
}

function Invoke-Download {
    param(
        [string]$Url,
        [string]$OutFile,
        [string]$Description
    )
    Write-Log -Message "Downloading $Description from $Url ..."
    try {
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing
        $ProgressPreference = 'Continue'
        Write-Log -Level 'SUCCESS' -Message "Downloaded $Description"
        return $true
    } catch {
        Write-Log -Level 'ERROR' -Message "Failed to download ${Description}: $_"
        return $false
    }
}

function Invoke-ExtractZip {
    param(
        [string]$ZipPath,
        [string]$Destination
    )
    Write-Log -Message "Extracting $ZipPath -> $Destination"
    try {
        Expand-Archive -Path $ZipPath -DestinationPath $Destination -Force
        Write-Log -Level 'SUCCESS' -Message "Extraction complete"
        return $true
    } catch {
        Write-Log -Level 'ERROR' -Message "Extraction failed: $_"
        return $false
    }
}

# ---------------------------------------------------------------------------
# TOOL INSTALLERS (ISOLATED)
# ---------------------------------------------------------------------------
function Install-PortableNode {
    $nodeDir = Join-Path $ToolsDir 'node'
    $zip = Join-Path $ToolsDir 'node.zip'

    if (Test-Path (Join-Path $nodeDir 'node.exe')) {
        Write-Log -Level 'SUCCESS' -Message "[CACHE] Portable Node.js already extracted at $nodeDir."
        $env:PATH = "$nodeDir;$env:PATH"
        $Manifest.sessionEnvVars += @{ name = 'PATH'; value = $nodeDir; scope = 'session'; reason = 'Portable Node.js' }
        return
    }

    if (Test-Path $zip) {
        Write-Log -Message "[CACHE] Reusing previously downloaded Node.js zip: $zip"
    } else {
        if (-not (Request-Consent -PromptText "Node.js v$NodeVersion will be downloaded and extracted locally to $nodeDir. Proceed?")) {
            Write-Log -Level 'ERROR' -Message "Node.js installation declined. Cannot continue."
            exit 1
        }
        if (-not (Invoke-Download -Url $NodeUrl -OutFile $zip -Description "Node.js v$NodeVersion")) { exit 1 }
    }

    if (-not (Invoke-ExtractZip -ZipPath $zip -Destination $nodeDir)) { exit 1 }
    Remove-Item $zip -Force

    # Portable Node zips have a nested folder; flatten if needed
    $nested = Get-ChildItem -Path $nodeDir -Directory | Select-Object -First 1
    if ($nested) {
        Move-Item -Path (Join-Path $nested.FullName '*') -Destination $nodeDir -Force
        Remove-Item $nested.FullName -Force -Recurse
    }

    $env:PATH = "$nodeDir;$env:PATH"
    $Manifest.sessionEnvVars += @{ name = 'PATH'; value = $nodeDir; scope = 'session'; reason = 'Portable Node.js' }
    $Manifest.toolsInstalled += @{
        name = 'node'; version = $NodeVersion; path = $nodeDir; isolated = $true; source = $NodeUrl
    }
    Write-Log -Level 'SUCCESS' -Message "Portable Node.js ready at $nodeDir"
}

function Install-PortableGit {
    $gitDir = Join-Path $ToolsDir 'git'
    $zip = Join-Path $ToolsDir 'git.zip'

    if (Test-Path (Join-Path $gitDir 'cmd/git.exe')) {
        Write-Log -Level 'SUCCESS' -Message "[CACHE] Portable Git already extracted at $gitDir."
        $env:PATH = "$gitDir\cmd;$env:PATH"
        $Manifest.sessionEnvVars += @{ name = 'PATH'; value = "$gitDir\cmd"; scope = 'session'; reason = 'Portable Git' }
        return
    }

    if (Test-Path $zip) {
        Write-Log -Message "[CACHE] Reusing previously downloaded MinGit zip: $zip"
    } else {
        if (-not (Request-Consent -PromptText "MinGit will be downloaded and extracted locally to $gitDir. Proceed?")) {
            Write-Log -Level 'ERROR' -Message "Git installation declined. Cannot continue."
            exit 1
        }
        if (-not (Invoke-Download -Url $GitUrl -OutFile $zip -Description "MinGit $GitVersion")) { exit 1 }
    }

    if (-not (Invoke-ExtractZip -ZipPath $zip -Destination $gitDir)) { exit 1 }
    Remove-Item $zip -Force

    $env:PATH = "$gitDir\cmd;$env:PATH"
    $Manifest.sessionEnvVars += @{ name = 'PATH'; value = "$gitDir\cmd"; scope = 'session'; reason = 'Portable Git' }
    $Manifest.toolsInstalled += @{
        name = 'git'; version = $GitVersion; path = $gitDir; isolated = $true; source = $GitUrl
    }
    Write-Log -Level 'SUCCESS' -Message "Portable Git ready at $gitDir"
}

function Install-IsolatedRust {
    $rustBase = Join-Path $ToolsDir 'rust'
    $rustupHome = Join-Path $rustBase 'rustup'
    $cargoHome  = Join-Path $rustBase 'cargo'
    $rustupExe  = Join-Path $rustBase 'rustup-init.exe'
    $cargoBin   = Join-Path $cargoHome 'bin'

    if (Test-Path (Join-Path $cargoBin 'rustc.exe')) {
        Write-Log -Level 'SUCCESS' -Message "[CACHE] Isolated Rust already extracted at $rustBase."
        $env:PATH = "$cargoBin;$env:PATH"
        $env:RUSTUP_HOME = $rustupHome
        $env:CARGO_HOME  = $cargoHome
        $Manifest.sessionEnvVars += @(
            @{ name = 'RUSTUP_HOME'; value = $rustupHome; scope = 'session'; reason = 'Isolated Rust' }
            @{ name = 'CARGO_HOME';  value = $cargoHome;  scope = 'session'; reason = 'Isolated Rust' }
            @{ name = 'PATH';        value = $cargoBin;   scope = 'session'; reason = 'Isolated Rust' }
        )
        return
    }

    if (-not (Request-Consent -PromptText "Rust will be installed ISOLATED to $rustBase (no PATH pollution). Proceed?")) {
        Write-Log -Level 'ERROR' -Message "Rust installation declined. Cannot continue."
        exit 1
    }

    New-Item -ItemType Directory -Path $rustBase -Force | Out-Null
    $Manifest.directoriesCreated += $rustBase

    if (Test-Path $rustupExe) {
        Write-Log -Message "[CACHE] Reusing previously downloaded rustup-init: $rustupExe"
    } else {
        if (-not (Invoke-Download -Url $RustupUrl -OutFile $rustupExe -Description "rustup-init")) { exit 1 }
    }

    Write-Log -Message "Running rustup installer (isolated, minimal profile, no PATH modification)..."
    $env:RUSTUP_HOME = $rustupHome
    $env:CARGO_HOME  = $cargoHome
    & $rustupExe -y --no-modify-path --default-toolchain stable --profile minimal
    if ($LASTEXITCODE -ne 0) {
        Write-Log -Level 'ERROR' -Message "Rust installation failed."
        exit 1
    }

    $env:PATH = "$cargoBin;$env:PATH"
    $Manifest.sessionEnvVars += @(
        @{ name = 'RUSTUP_HOME'; value = $rustupHome; scope = 'session'; reason = 'Isolated Rust' }
        @{ name = 'CARGO_HOME';  value = $cargoHome;  scope = 'session'; reason = 'Isolated Rust' }
        @{ name = 'PATH';        value = $cargoBin;   scope = 'session'; reason = 'Isolated Rust' }
    )
    $Manifest.toolsInstalled += @{
        name = 'rust'; version = 'stable'; path = $rustBase; isolated = $true; source = $RustupUrl
    }
    Write-Log -Level 'SUCCESS' -Message "Isolated Rust ready at $rustBase"

    # Install Windows target
    Write-Log -Message "Adding x86_64-pc-windows-msvc target..."
    & (Join-Path $cargoBin 'rustup.exe') target add x86_64-pc-windows-msvc
    if ($LASTEXITCODE -ne 0) {
        Write-Log -Level 'WARN' -Message "Could not add msvc target via rustup (may already exist or need MSVC)."
    }
}

function Install-VsBuildTools {
    Write-Log -Level 'WARN' -Message "MSVC Build Tools are REQUIRED to compile the Rust audio module."
    Write-Log -Message "This is the ONLY installation that affects the system outside the sandbox."
    Write-Log -Message "It installs: Visual C++ build tools + Windows SDK (no IDE)."

    if (-not (Request-Consent -PromptText "Install MSVC Build Tools system-wide? (Required to run Natively)")) {
        Write-Log -Level 'ERROR' -Message "MSVC Build Tools declined. Cannot compile native module. Aborting."
        exit 1
    }

    $installer = Join-Path $ToolsDir 'vs_BuildTools.exe'
    if (-not (Invoke-Download -Url $VsBuildToolsUrl -OutFile $installer -Description "VS Build Tools")) { exit 1 }

    Write-Log -Message "Launching VS Build Tools installer with minimal C++ workload..."
    Write-Log -Message "This may take 5-15 minutes. A separate window may appear."

    # Install minimal C++ workload silently
    & $installer --quiet --wait --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended
    $exit = $LASTEXITCODE
    if ($exit -notin @(0, 3010)) {
        Write-Log -Level 'ERROR' -Message "VS Build Tools installer returned exit code $exit."
        exit 1
    }

    $Manifest.systemWideChanges += @{
        description = 'Visual Studio Build Tools (C++ workload)'
        note        = 'System-wide Windows Installer package. Cannot be auto-removed by revert script. Use Apps & Features to uninstall.'
        installer   = $installer
    }
    Write-Log -Level 'SUCCESS' -Message "VS Build Tools installed (or was already present)."
}

# ---------------------------------------------------------------------------
# PREREQUISITE CHECKS
# ---------------------------------------------------------------------------
function Resolve-Prerequisites {
    Write-Log -Message "========== PREREQUISITE CHECK =========="
    Write-Log -Message "Checking for existing system tools before installing anything..."

    # --- Git ---
    if (Test-Command 'git') {
        $gv = (&git --version).Trim()
        Write-Log -Level 'SUCCESS' -Message "[SYSTEM] Git found: $gv -- using system installation (no isolated download needed)."
    } elseif (Test-Path (Join-Path $ToolsDir 'git\cmd\git.exe')) {
        $gitCmd = Join-Path $ToolsDir 'git\cmd'
        $env:PATH = "$gitCmd;$env:PATH"
        Write-Log -Level 'SUCCESS' -Message "[CACHE] Reusing previously extracted portable Git."
    } else {
        Write-Log -Message "Git not found on system or in cache."
        Install-PortableGit
    }

    # --- Node.js ---
    $sysNode = Get-NodeVersion
    if ($sysNode -and $sysNode -ge [version]'20.0.0') {
        Write-Log -Level 'SUCCESS' -Message "[SYSTEM] Node.js v$sysNode found -- using system installation (no isolated download needed)."
    } elseif (Test-Path (Join-Path $ToolsDir 'node\node.exe')) {
        $nodePath = Join-Path $ToolsDir 'node'
        $env:PATH = "$nodePath;$env:PATH"
        Write-Log -Level 'SUCCESS' -Message "[CACHE] Reusing previously extracted portable Node.js."
    } else {
        if ($sysNode) { Write-Log -Message "System Node.js v$sysNode is too old (< v20)." }
        else { Write-Log -Message "Node.js not found on system or in cache." }
        Install-PortableNode
    }

    # Verify Node is usable now
    $nodeVer = Get-NodeVersion
    if (-not $nodeVer -or $nodeVer -lt [version]'20.0.0') {
        Write-Log -Level 'ERROR' -Message "Node.js v20+ is still not available after install attempt."
        exit 1
    }
    Write-Log -Level 'SUCCESS' -Message "Using Node.js v$nodeVer"

    # --- Rust ---
    if (Test-Command 'rustc') {
        $rv = (&rustc --version).Trim()
        Write-Log -Level 'SUCCESS' -Message "[SYSTEM] Rust found: $rv -- using system installation (no isolated install needed)."
    } elseif (Test-Path (Join-Path $ToolsDir 'rust\cargo\bin\rustc.exe')) {
        $cargoBin = Join-Path $ToolsDir 'rust\cargo\bin'
        $env:PATH = "$cargoBin;$env:PATH"
        $env:RUSTUP_HOME = Join-Path $ToolsDir 'rust\rustup'
        $env:CARGO_HOME = Join-Path $ToolsDir 'rust\cargo'
        Write-Log -Level 'SUCCESS' -Message "[CACHE] Reusing previously extracted portable Rust."
    } else {
        Write-Log -Message "Rust not found on system or in cache."
        Install-IsolatedRust
    }

    # --- MSVC Linker check ---
    $hasLinker = [bool](Get-Command 'link.exe' -ErrorAction SilentlyContinue)
    $vsPaths = @(
        "${env:ProgramFiles}\Microsoft Visual Studio\2022\BuildTools\VC\Tools\MSVC",
        "${env:ProgramFiles}\Microsoft Visual Studio\2022\Community\VC\Tools\MSVC",
        "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2019\BuildTools\VC\Tools\MSVC"
    )
    foreach ($p in $vsPaths) {
        if (Test-Path $p) { $hasLinker = $true; break }
    }

    if ($hasLinker) {
        Write-Log -Level 'SUCCESS' -Message "[SYSTEM] MSVC linker appears to be present -- no additional install needed."
    } else {
        Write-Log -Level 'WARN' -Message "MSVC linker NOT detected."
        Install-VsBuildTools
    }
}

# ---------------------------------------------------------------------------
# CLONE + ENV + INSTALL + BUILD
# ---------------------------------------------------------------------------
function Invoke-CloneRepo {
    Write-Log -Message "========== CLONING REPOSITORY =========="
    if (Test-Path (Join-Path $RepoDir '.git')) {
        Write-Log -Message "[RESUME] Repo already cloned. Pulling latest changes..."
        Set-Location $RepoDir
        & git pull
        if ($LASTEXITCODE -ne 0) {
            Write-Log -Level 'WARN' -Message "git pull failed, but existing clone is still usable."
        }
    } else {
        if (Test-Path $RepoDir) {
            Remove-Item $RepoDir -Recurse -Force
        }
        & git clone $RepoUrl $RepoDir
        if ($LASTEXITCODE -ne 0) {
            Write-Log -Level 'ERROR' -Message "Git clone failed."
            exit 1
        }
    }
    $Manifest.directoriesCreated += $RepoDir
    Write-Log -Level 'SUCCESS' -Message "Repo ready at $RepoDir"
}

function New-DotEnv {
    Write-Log -Message "========== CREATING .ENV =========="
    $envPath = Join-Path $RepoDir '.env'
    if (Test-Path $envPath) {
        Write-Log -Message "[RESUME] .env already exists. Skipping creation."
        return
    }
    $lines = @(
        '# Cloud AI'
        'GEMINI_API_KEY=AIzaSyAJX5J1I846ESMU8jSvA_DZ81jTl-jRpmM'
        ''
        '# Speech Providers (Optional - only one needed)'
        'DEEPGRAM_API_KEY=94e9674c2d60a5054706b1840e7dfc2230c157a6'
        ''
        '# Default Model Configuration'
        'DEFAULT_MODEL=gemini-3.1-flash-lite-preview'
    )
    $content = $lines -join "`r`n"
    Set-Content -Path $envPath -Value $content -Encoding UTF8 -NoNewline
    $Manifest.filesCreated += $envPath
    Write-Log -Level 'SUCCESS' -Message ".env created at $envPath"
}

function Invoke-NpmInstall {
    Write-Log -Message "========== INSTALLING DEPENDENCIES =========="
    Set-Location $RepoDir

    # Isolate npm cache to sandbox
    $npmCache = Join-Path $ToolsDir 'npm-cache'
    New-Item -ItemType Directory -Path $npmCache -Force | Out-Null
    $env:npm_config_cache = $npmCache
    $Manifest.sessionEnvVars += @{ name = 'npm_config_cache'; value = $npmCache; scope = 'session'; reason = 'Isolate npm cache' }

    # Prevent global installs
    $env:npm_config_global = 'false'

    $maxAttempts = 3
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        if (Test-Path (Join-Path $RepoDir 'node_modules')) {
            Write-Log -Message "[RESUME] node_modules folder exists. Running npm install to ensure completeness."
        }
        Write-Log -Message "Running npm install attempt $attempt of $maxAttempts (cache: $npmCache)..."
        & npm install --no-audit
        if ($LASTEXITCODE -eq 0) {
            Write-Log -Level 'SUCCESS' -Message "Dependencies installed."
            return
        }
        Write-Log -Level 'WARN' -Message "npm install failed on attempt $attempt."
        if ($attempt -lt $maxAttempts) {
            Write-Log -Message "Waiting 10 seconds before retry..."
            Start-Sleep -Seconds 10
        }
    }
    Write-Log -Level 'ERROR' -Message "npm install failed after $maxAttempts attempts."
    Write-Log -Message "Common causes: network interruption, EPERM from antivirus/file locking, or long path issues on Windows."
    Write-Log -Message "Workaround: cd to $RepoDir and run 'npm install' manually, or retry this script."
    exit 1
}

function Invoke-ElectronRebuild {
    Write-Log -Message "========== REBUILDING NATIVE MODULES FOR ELECTRON =========="
    Set-Location $RepoDir
    Write-Log -Message "Running npx electron-rebuild (fixes ABI mismatch for better-sqlite3, etc.)..."
    & npx electron-rebuild
    if ($LASTEXITCODE -ne 0) {
        Write-Log -Level 'ERROR' -Message "electron-rebuild failed."
        Write-Log -Message "Native modules like better-sqlite3 were compiled for Node.js but Electron needs a different ABI."
        Write-Log -Message "Without this step the app will crash with ERR_DLOPEN_FAILED."
        exit 1
    }
    Write-Log -Level 'SUCCESS' -Message "Native modules rebuilt for Electron successfully."
}

function Invoke-BuildNative {
    Write-Log -Message "========== BUILDING NATIVE AUDIO MODULE =========="
    Set-Location $RepoDir
    $existingArtifacts = Get-ChildItem -Path (Join-Path $RepoDir 'native-module') -Filter '*.node' -ErrorAction SilentlyContinue
    if ($existingArtifacts) {
        Write-Log -Level 'SUCCESS' -Message "[RESUME] Native module artifact(s) already exist: $($existingArtifacts.Name -join ', '). Skipping rebuild."
        return
    }
    & npm run build:native
    if ($LASTEXITCODE -ne 0) {
        Write-Log -Level 'ERROR' -Message "Native module build failed."
        Write-Log -Message "Common cause: MSVC Build Tools incomplete or missing Windows SDK."
        exit 1
    }
    Write-Log -Level 'SUCCESS' -Message "Native audio module built successfully."
}

function Invoke-RunApp {
    Set-Location $RepoDir
    if ($Mode -eq 'dev') {
        Write-Log -Message "========== STARTING NATIVELY (DEV) =========="
        Write-Log -Message "Press Ctrl+C in this window to stop."
        & npm start
    } else {
        Write-Log -Message "========== BUILDING PRODUCTION DISTRIBUTABLE =========="
        & npm run dist
        if ($LASTEXITCODE -eq 0) {
            Write-Log -Level 'SUCCESS' -Message "Production build complete. Check $RepoDir\release"
        } else {
            Write-Log -Level 'ERROR' -Message "Production build failed."
            exit 1
        }
    }
}

# ---------------------------------------------------------------------------
# REVERT SCRIPT GENERATOR
# ---------------------------------------------------------------------------
function New-RevertScript {
    Write-Log -Message "========== GENERATING REVERT SCRIPT =========="
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine("#Requires -Version 5.1")
    [void]$sb.AppendLine("# AUTO-GENERATED REVERT SCRIPT")
    [void]$sb.AppendLine("# Created: $($Manifest.createdAt)")
    [void]$sb.AppendLine("# Workspace: $($Manifest.workspace)")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("Write-Host 'Natively Revert Script' -ForegroundColor Cyan")
    [void]$sb.AppendLine("Write-Host '======================' -ForegroundColor Cyan")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("`$ws = '$Workspace'")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("# Kill lingering processes")
    [void]$sb.AppendLine("Get-Process -Name 'node','electron','cargo','rustc' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue")
    [void]$sb.AppendLine("Start-Sleep -Seconds 2")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("if (Test-Path `$ws) {")
    [void]$sb.AppendLine("    Remove-Item -Recurse -Force `$ws")
    [void]$sb.AppendLine("    Write-Host '[REVERTED] Sandbox deleted: `$ws' -ForegroundColor Green")
    [void]$sb.AppendLine("} else {")
    [void]$sb.AppendLine("    Write-Host 'Sandbox already removed.' -ForegroundColor Yellow")
    [void]$sb.AppendLine("}")
    [void]$sb.AppendLine("")

    if ($Manifest.systemWideChanges.Count -gt 0) {
        [void]$sb.AppendLine("Write-Host ''")
        [void]$sb.AppendLine("Write-Host 'WARNING: The following system-wide changes were made and CANNOT be auto-removed:' -ForegroundColor Yellow")
        foreach ($sw in $Manifest.systemWideChanges) {
            [void]$sb.AppendLine("Write-Host '  - $($sw.description)' -ForegroundColor Yellow")
            [void]$sb.AppendLine("Write-Host '    Note: $($sw.note)' -ForegroundColor DarkYellow")
        }
        [void]$sb.AppendLine("Write-Host 'Uninstall these manually via Settings > Apps > Installed apps.' -ForegroundColor DarkGray")
    } else {
        [void]$sb.AppendLine("Write-Host 'No system-wide changes were made. Full revert achieved.' -ForegroundColor Green")
    }

    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("Write-Host 'Revert complete.' -ForegroundColor Green")

    $sb.ToString() | Set-Content -Path $RevertScript -Encoding UTF8
    $Manifest.filesCreated += $RevertScript
    Write-Log -Level 'SUCCESS' -Message "Revert script created: $RevertScript"
}

# ---------------------------------------------------------------------------
# MAIN
# ---------------------------------------------------------------------------
function Main {
    Write-Host "`n============================================================" -ForegroundColor Cyan
    Write-Host "  Natively - Isolated, Accountable, Reversible Setup" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "This script will:" -ForegroundColor White
    Write-Host "  1. Create a sandbox folder: $SandboxName" -ForegroundColor Gray
    Write-Host "  2. Download portable/local copies of Git, Node.js, and Rust" -ForegroundColor Gray
    Write-Host "  3. Clone the Natively repository" -ForegroundColor Gray
    Write-Host "  4. Build the app" -ForegroundColor Gray
    Write-Host "  5. Run the app (or build a distributable)" -ForegroundColor Gray
    Write-Host ""
    Write-Host "All tools stay inside the sandbox. The ONLY possible system-wide" -ForegroundColor Yellow
    Write-Host "change is Visual Studio Build Tools (C++ compiler), ONLY if you" -ForegroundColor Yellow
    Write-Host "don't already have it. Every action is logged and reversible." -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Mode: $Mode | Log: $LogFile" -ForegroundColor DarkGray
    Write-Host ""

    if (-not $Yes) {
        $go = Request-Consent -PromptText "Proceed with isolated setup?"
        if (-not $go) {
            Write-Host "Aborted by user." -ForegroundColor Red
            exit 0
        }
    }

    Initialize-Sandbox
    Resolve-Prerequisites
    Invoke-CloneRepo
    New-DotEnv
    Invoke-NpmInstall
    Invoke-ElectronRebuild
    Invoke-BuildNative
    New-RevertScript
    Save-Manifest
    Invoke-RunApp
}

Main
