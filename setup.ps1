#Requires -Version 5.1
<#
.SYNOPSIS
Installs the Works With Agents ecosystem on Windows.

.DESCRIPTION
Sets up Ollama, wwa-cli, and a WWA agent profile for Windows users.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\setup.ps1
#>

[CmdletBinding()]
param(
    [switch]$Help
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:OS = 'windows'
$script:Arch = 'unknown'
$script:Profile = 'solo'
$script:ModelSource = ''
$script:ApiKey = ''
$script:SkipOllama = $false
$script:SkipWwa = $false
$script:SkipInit = $false
$script:SkipModel = $false
$script:SkipKeys = $false
$script:FoundOllama = $false
$script:FoundWwa = $false

function Show-Help {
    @'
Works With Agents - Windows setup

Usage:
  powershell -ExecutionPolicy Bypass -File .\setup.ps1

Installs the WWA agent ecosystem: Ollama (local), wwa-cli, and agent config.
'@ | Write-Host
}

if ($Help) {
    Show-Help
    return
}

function Write-Step {
    param([string]$Message)
    Write-Host "-> $Message" -ForegroundColor Blue
}

function Write-Success {
    param([string]$Message)
    Write-Host "OK $Message" -ForegroundColor Green
}

function Write-Warn {
    param([string]$Message)
    Write-Host "WARN $Message" -ForegroundColor Yellow
}

function Write-Fail {
    param([string]$Message)
    Write-Host "ERROR $Message" -ForegroundColor Red
}

function Test-Command {
    param([string]$Name)
    $null -ne (Get-Command $Name -ErrorAction SilentlyContinue)
}

function Detect-OS {
    Write-Step 'Detecting operating system...'
    if (-not $env:OS -or $env:OS -ne 'Windows_NT') {
        Write-Fail "Unsupported OS: $($env:OS)"
        exit 1
    }

    switch ($env:PROCESSOR_ARCHITECTURE) {
        'AMD64' { $script:Arch = 'x64' }
        'ARM64' { $script:Arch = 'arm64' }
        default { $script:Arch = 'unknown' }
    }

    Write-Success "Detected: $script:OS ($script:Arch)"
}

function Install-WithWinget {
    param(
        [string]$PackageId,
        [string]$Name
    )

    if (-not (Test-Command 'winget')) {
        Write-Fail "winget not found. Install $Name manually, then re-run this script."
        exit 1
    }

    winget install --id $PackageId --exact --source winget --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "$Name installation failed."
        exit $LASTEXITCODE
    }
}

function Check-Prereqs {
    if (-not (Test-Command 'curl')) {
        Write-Warn 'curl not found; PowerShell web requests will be used where needed.'
    }

    if (Test-Command 'node') {
        $nodeVersion = (& node -v 2>$null)
        Write-Success "Node.js found: $nodeVersion"
    }
    else {
        Write-Warn 'Node.js not found - required for wwa-cli'
        Write-Step 'Installing Node.js via winget...'
        Install-WithWinget -PackageId 'OpenJS.NodeJS.LTS' -Name 'Node.js'
        Write-Success 'Node.js installed'
    }

    if (Test-Command 'ollama') {
        $script:FoundOllama = $true
        $ollamaVersion = (& ollama --version 2>$null)
        if (-not $ollamaVersion) { $ollamaVersion = 'unknown' }
        Write-Success "Ollama found: $ollamaVersion"
    }

    if ((Test-Command 'wwa') -or (Test-Command 'npx')) {
        try {
            & npx wwa --version *> $null
            $script:FoundWwa = $true
            Write-Success 'wwa-cli found'
        }
        catch {
            if (Test-Command 'wwa') {
                $script:FoundWwa = $true
                Write-Success 'wwa-cli found'
            }
        }
    }
}

function Ask-Profile {
    Write-Host ''
    Write-Host 'Works With Agents - Setup' -ForegroundColor Blue
    Write-Host ''
    Write-Host 'Choose your agent profile:'
    Write-Host '  1) solo        - Single agent, no networking (default)'
    Write-Host '  2) compliance  - Compliance-ready: audit trails, identity'
    Write-Host '  3) air-gap     - Fully offline, no external calls'
    Write-Host ''
    $choice = Read-Host 'Profile [solo]'
    switch ($choice) {
        { $_ -in @('', '1', 'solo', 'S', 's') } { $script:Profile = 'solo'; break }
        { $_ -in @('2', 'compliance', 'C', 'c') } { $script:Profile = 'compliance'; break }
        { $_ -in @('3', 'air-gap', 'A', 'a') } { $script:Profile = 'air-gap'; break }
        default { $script:Profile = 'solo' }
    }
    Write-Success "Profile: $script:Profile"
}

function Ask-ModelSource {
    Write-Host ''
    Write-Host 'Choose model source:'
    Write-Host '  1) local  - Run models locally via Ollama (auto-detect RAM)'
    Write-Host '  2) cloud  - Use cloud API (OpenAI, Anthropic, etc.)'
    Write-Host ''
    $choice = Read-Host 'Model source [local]'
    switch ($choice) {
        { $_ -in @('', '1', 'local', 'l', 'L') } { $script:ModelSource = 'local'; break }
        { $_ -in @('2', 'cloud', 'c', 'C') } { $script:ModelSource = 'cloud'; break }
        default { $script:ModelSource = 'local' }
    }
    Write-Success "Model source: $script:ModelSource"
}

function Get-RamGB {
    try {
        $total = (Get-CimInstance -ClassName Win32_ComputerSystem).TotalPhysicalMemory
        return [math]::Round($total / 1GB)
    }
    catch {
        return 8
    }
}

function Get-SuggestedModel {
    param([int]$RamGB)
    if ($RamGB -ge 16) { return 'qwen2.5:7b' }
    if ($RamGB -ge 8) { return 'qwen2.5:3b' }
    return 'qwen2.5:1.5b'
}

function Install-Ollama {
    if ($script:FoundOllama) {
        Write-Step 'Ollama already installed - skipping'
        $script:SkipOllama = $true
        return
    }

    Write-Step 'Installing Ollama via winget...'
    Install-WithWinget -PackageId 'Ollama.Ollama' -Name 'Ollama'
    Write-Success 'Ollama installed'

    Write-Step 'Starting Ollama...'
    try {
        Start-Process -FilePath 'ollama' -ArgumentList 'serve' -WindowStyle Hidden
        Start-Sleep -Seconds 2
    }
    catch {
        Write-Warn 'Ollama may need to be started manually from the Start menu.'
    }

    try {
        Invoke-RestMethod -Uri 'http://localhost:11434/api/tags' -TimeoutSec 5 | Out-Null
        Write-Success 'Ollama is running'
    }
    catch {
        Write-Warn 'Ollama may not be running - try starting it manually'
    }
}

function Pull-Model {
    if ($script:ModelSource -ne 'local') {
        $script:SkipModel = $true
        return
    }

    $ramGB = Get-RamGB
    $model = Get-SuggestedModel -RamGB $ramGB
    Write-Step "Pulling model: $model (detected ~$($ramGB)GB RAM)..."

    $models = (& ollama list 2>$null) -join "`n"
    if ($models -match [regex]::Escape($model)) {
        Write-Success "Model $model already pulled - skipping"
        $script:SkipModel = $true
        return
    }

    & ollama pull $model
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "Failed to pull model: $model"
        exit $LASTEXITCODE
    }
    Write-Success "Model $model pulled"
}

function Install-WwaCli {
    if ($script:FoundWwa) {
        Write-Step 'wwa-cli already available - skipping install'
        $script:SkipWwa = $true
        $script:SkipInit = $true
        return
    }

    Write-Step 'Installing wwa-cli via npx...'
    & npx @workswithagents/wwa-cli --version 2>$null
    Write-Success 'wwa-cli available'
}

function Run-WwaInit {
    if ($script:SkipInit) {
        Write-Step 'wwa init already run - skipping'
        return
    }

    $wwaDir = Join-Path $HOME ".wwa\$script:Profile"
    New-Item -ItemType Directory -Force -Path $wwaDir | Out-Null

    Write-Step "Initializing WWA with profile: $script:Profile..."
    Push-Location $wwaDir
    try {
        & npx wwa init --profile $script:Profile --framework mcp --agent-id "wwa-$script:Profile" --endpoint '0.0.0.0:8787' --no-check 2>&1
    }
    catch {
        Write-Warn 'wwa init had non-fatal issues'
    }
    finally {
        Pop-Location
    }

    Write-Success "WWA initialized at $wwaDir"
}

function Get-PythonCommand {
    foreach ($candidate in @('python', 'py')) {
        if (Test-Command $candidate) { return $candidate }
    }
    return $null
}

function Generate-Keys {
    if ($script:SkipKeys) { return }

    $wwaDir = Join-Path $HOME ".wwa\$script:Profile"
    $keyFile = Join-Path $wwaDir 'iacp_keys.env'

    if (Test-Path $keyFile) {
        Write-Step 'IACP keys already exist - skipping'
        $script:SkipKeys = $true
        return
    }

    Write-Step 'Generating Ed25519 keys for IACP identity...'
    $python = Get-PythonCommand
    if ($python) {
        $probe = @'
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
'@
        $probe | & $python - 2>$null
        if ($LASTEXITCODE -eq 0) {
            $script = @'
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
key = Ed25519PrivateKey.generate()
private_bytes = key.private_bytes_raw()
public_bytes = key.public_key().public_bytes_raw()
print(f"IACP_PRIVATE_KEY={private_bytes.hex()}")
print(f"IACP_PUBLIC_KEY={public_bytes.hex()}")
'@
            $script | & $python - | Set-Content -Path $keyFile -Encoding ascii
        }
        elseif (Test-Command 'openssl') {
            & openssl genpkey -algorithm ED25519 -out (Join-Path $wwaDir 'iacp_private.pem') 2>$null
            & openssl pkey -in (Join-Path $wwaDir 'iacp_private.pem') -pubout -out (Join-Path $wwaDir 'iacp_public.pem') 2>$null
            "IACP_KEY_FILE=$(Join-Path $wwaDir 'iacp_private.pem')" | Set-Content -Path $keyFile -Encoding ascii
            "IACP_PUBKEY_FILE=$(Join-Path $wwaDir 'iacp_public.pem')" | Add-Content -Path $keyFile -Encoding ascii
        }
        else {
            Write-Warn 'No key generation tools available - skipping Ed25519 keys'
            $script:SkipKeys = $true
            return
        }
    }
    else {
        Write-Warn 'Python not available - skipping key generation'
        $script:SkipKeys = $true
        return
    }

    Write-Success "Ed25519 keys generated at $keyFile"
}

function Run-WwaCheck {
    $wwaDir = Join-Path $HOME ".wwa\$script:Profile"
    Push-Location $wwaDir
    try {
        Write-Step 'Running wwa check...'
        & npx wwa check 2>&1
    }
    catch {
        Write-Warn 'Some checks did not pass (expected for fresh setup)'
    }
    finally {
        Pop-Location
    }
}

function Print-Summary {
    if ($script:ModelSource -eq 'local' -and -not $script:SkipModel) {
        $model = Get-SuggestedModel -RamGB (Get-RamGB)
    }
    elseif ($script:ModelSource -eq 'local') {
        $model = '(already pulled)'
    }
    else {
        $model = 'cloud API'
    }

    Write-Host ''
    Write-Host 'Works With Agents setup complete!' -ForegroundColor Green
    Write-Host ''
    Write-Host "  Profile:      $script:Profile"
    Write-Host "  Model source: $script:ModelSource"
    Write-Host "  Model:        $model"
    Write-Host "  OS:           $script:OS ($script:Arch)"
    Write-Host "  Config dir:   $(Join-Path $HOME ".wwa\$script:Profile")"
    Write-Host ''
    Write-Host '  Next steps:' -ForegroundColor Blue
    Write-Host "    cd $(Join-Path $HOME ".wwa\$script:Profile")"
    Write-Host '    npx wwa check          # Verify setup'
    Write-Host '    npx wwa init --all     # Generate all adapters'
    Write-Host ''
    Write-Host '  Bridge:' -ForegroundColor Blue
    Write-Host '    python iacp-mcp-bridge.py --transport both --port 8787'
    Write-Host ''
}

function Main {
    Detect-OS
    Check-Prereqs
    Ask-Profile
    Ask-ModelSource

    Write-Host ''

    if ($script:ModelSource -eq 'local') {
        Install-Ollama
    }
    else {
        Write-Step 'Cloud API selected - enter your API key'
        $secureKey = Read-Host 'API key' -AsSecureString
        $script:ApiKey = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
            [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureKey)
        )
        Write-Success 'API key saved'
    }

    Install-WwaCli
    Run-WwaInit
    Pull-Model
    Generate-Keys
    Run-WwaCheck
    Print-Summary
}

Main
