$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $PSScriptRoot
$Backend = Join-Path $Root "Backend"
$Venv = Join-Path $Backend "venv"
$Requirements = Join-Path $Backend "requirements.txt"

function Fail($Message) {
    Write-Error "error: $Message"
    exit 1
}

$PythonCmd = Get-Command python -ErrorAction SilentlyContinue
if (-not $PythonCmd) {
    $PythonCmd = Get-Command py -ErrorAction SilentlyContinue
    if ($PythonCmd) {
        $SystemPython = "py"
        $PythonArgs = @("-3")
    } else {
        Fail "Python 3.10 or newer was not found. Install Python 3.10+ and rerun this script."
    }
} else {
    $SystemPython = $PythonCmd.Source
    $PythonArgs = @()
}

& $SystemPython @PythonArgs -c "import sys; raise SystemExit(0 if sys.version_info >= (3, 10) else 1)"
if ($LASTEXITCODE -ne 0) {
    Fail "Python 3.10 or newer is required."
}

if (-not (Test-Path $Backend)) { Fail "Backend directory not found at $Backend." }
if (-not (Test-Path $Requirements)) { Fail "Requirements file not found at $Requirements." }

$VenvPython = Join-Path $Venv "Scripts\python.exe"

Write-Host "Setting up Aether Python backend for Windows..."

if (Test-Path $Venv) {
    if (-not (Test-Path $VenvPython)) {
        Write-Host "Repairing backend virtual environment at $Venv..."
        Remove-Item -Recurse -Force $Venv
    }
}

if (-not (Test-Path $Venv)) {
    Write-Host "Creating backend virtual environment at $Venv..."
    & $SystemPython @PythonArgs -m venv $Venv
    if ($LASTEXITCODE -ne 0) {
        Fail "Could not create the virtual environment at $Venv."
    }
}

Write-Host "Installing dependencies from $Requirements..."
& $VenvPython -m pip install --upgrade pip
& $VenvPython -m pip install -r $Requirements
if ($LASTEXITCODE -ne 0) {
    Fail "pip install failed."
}

Write-Host "Aether Python backend is ready at $Venv."
