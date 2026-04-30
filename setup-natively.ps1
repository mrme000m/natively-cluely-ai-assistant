#Requires -Version 5.1
<#
.SYNOPSIS
    Clone, build, and run Natively (AI Interview Copilot & Meeting Assistant)
.DESCRIPTION
    This script automates the setup of the Natively app on Windows.
    It checks prerequisites, clones the repo, installs dependencies,
    builds the native Rust audio module, creates the .env file, and runs the app.
.PARAMETER Mode
    'dev'  = Run in development mode (npm start) [Default]
    'dist' = Build production distributable (npm run dist)
.EXAMPLE
    .\setup-natively.ps1
    .\setup-natively.ps1 -Mode dist
#>
param(
    [ValidateSet('dev', 'dist')]
    [string]$Mode = 'dev'
)

$ErrorActionPreference = 'Stop'
$RepoUrl = 'https://github.com/mrme000m/natively-cluely-ai-assistant.git'
$RepoName = 'natively-cluely-ai-assistant'
$TargetDir = Join-Path $PWD $RepoName

function Test-Command {
    param([string]$Command)
    return [bool](Get-Command $Command -ErrorAction SilentlyContinue)
}

function Get-NodeVersion {
    if (Test-Command 'node') {
        return [version]((&node --version).TrimStart('v'))
    }
    return $null
}

# ============================================================
# 1. PREREQUISITE CHECKS
# ============================================================
Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host "  Natively Setup - Prerequisite Check" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

# Check Git
if (-not (Test-Command 'git')) {
    Write-Error "Git is not installed. Please install Git from https://git-scm.com/download/win and re-run this script."
    exit 1
}
Write-Host "[OK] Git found" -ForegroundColor Green

# Check Node.js (v20+ required)
$nodeVer = Get-NodeVersion
if (-not $nodeVer) {
    Write-Error "Node.js is not installed. Please install Node.js v20+ from https://nodejs.org/ and re-run this script."
    exit 1
}
if ($nodeVer -lt [version]'20.0.0') {
    Write-Error "Node.js v$nodeVer is installed, but v20+ is required. Please upgrade from https://nodejs.org/"
    exit 1
}
Write-Host "[OK] Node.js v$nodeVer found" -ForegroundColor Green

# Check Rust (required for native audio module)
if (-not (Test-Command 'rustc')) {
    Write-Warning "Rust is not installed. It is required to build the native audio capture module."
    Write-Host "Installing Rust via rustup..." -ForegroundColor Yellow
    $rustupInit = Join-Path $env:TEMP 'rustup-init.exe'
    Invoke-WebRequest -Uri 'https://win.rustup.rs/x86_64' -OutFile $rustupInit
    & $rustupInit -y
    if ($LASTEXITCODE -ne 0) { Write-Error "Rust installation failed." }
    # Reload PATH for this session
    $env:PATH = [System.Environment]::GetEnvironmentVariable('PATH', 'User') + ';' + [System.Environment]::GetEnvironmentVariable('PATH', 'Machine')
    if (-not (Test-Command 'rustc')) {
        Write-Error "Rust was installed but 'rustc' is still not in PATH. Restart your terminal and re-run."
        exit 1
    }
}
$rustVer = (&rustc --version).Trim()
Write-Host "[OK] $rustVer found" -ForegroundColor Green

# Check npm
if (-not (Test-Command 'npm')) {
    Write-Error "npm is not found. Please ensure Node.js is installed correctly."
    exit 1
}
Write-Host "[OK] npm found" -ForegroundColor Green

# ============================================================
# 2. CLONE REPOSITORY
# ============================================================
Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host "  Cloning Repository" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

if (Test-Path $TargetDir) {
    Write-Warning "Directory '$RepoName' already exists. Removing it to get a fresh clone..."
    Remove-Item -Recurse -Force $TargetDir
}

git clone $RepoUrl
if ($LASTEXITCODE -ne 0) {
    Write-Error "Git clone failed."
    exit 1
}
Set-Location $TargetDir
Write-Host "[OK] Cloned into $TargetDir" -ForegroundColor Green

# ============================================================
# 3. CREATE .ENV FILE
# ============================================================
Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host "  Creating .env File" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

$envContent = @"
# Cloud AI
GEMINI_API_KEY=AIzaSyAJX5J1I846ESMU8jSvA_DZ81jTl-jRpmM

# Speech Providers (Optional - only one needed)
DEEPGRAM_API_KEY=94e9674c2d60a5054706b1840e7dfc2230c157a6

# Default Model Configuration
DEFAULT_MODEL=gemini-3.1-flash-lite-preview
"@

$envContent | Set-Content -Path '.env' -Encoding UTF8
Write-Host "[OK] .env file created with provided API keys" -ForegroundColor Green

# ============================================================
# 4. INSTALL DEPENDENCIES
# ============================================================
Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host "  Installing Dependencies" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

npm install
if ($LASTEXITCODE -ne 0) {
    Write-Error "npm install failed."
    exit 1
}
Write-Host "[OK] Dependencies installed" -ForegroundColor Green

# Rebuild native modules (better-sqlite3, etc.) for Electron ABI
Write-Host "`nRebuilding native modules for Electron..." -ForegroundColor Cyan
npx electron-rebuild
if ($LASTEXITCODE -ne 0) {
    Write-Error "electron-rebuild failed. Native modules may not work with Electron."
    exit 1
}
Write-Host "[OK] Native modules rebuilt for Electron" -ForegroundColor Green

# ============================================================
# 5. BUILD NATIVE AUDIO MODULE (Rust)
# ============================================================
Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host "  Building Native Audio Module (Rust)" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

npm run build:native
if ($LASTEXITCODE -ne 0) {
    Write-Error "Native module build failed. Ensure you have Visual Studio Build Tools or MSVC installed."
    Write-Host "Download from: https://visualstudio.microsoft.com/visual-cpp-build-tools/" -ForegroundColor Yellow
    exit 1
}
Write-Host "[OK] Native audio module built" -ForegroundColor Green

# ============================================================
# 6. BUILD / RUN
# ============================================================
if ($Mode -eq 'dev') {
    Write-Host "`n========================================" -ForegroundColor Cyan
    Write-Host "  Starting Natively (Development)" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "Press Ctrl+C in this window to stop.`n" -ForegroundColor DarkGray
    npm start
}
else {
    Write-Host "`n========================================" -ForegroundColor Cyan
    Write-Host "  Building Production Distributable" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    npm run dist
    if ($LASTEXITCODE -eq 0) {
        Write-Host "`n[OK] Build complete! Check the 'dist' or 'release' folder." -ForegroundColor Green
    }
    else {
        Write-Error "Production build failed."
        exit 1
    }
}
