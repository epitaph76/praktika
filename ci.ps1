#Requires -Version 7.3
[CmdletBinding()]
param(
    [string]$Repository = 'https://github.com/epitaph76/praktika.git',
    [string]$Ref = 'refs/heads/master',
    [string]$BuildRoot = (Join-Path $PSScriptRoot 'build/ci'),
    [string]$Python = 'python',
    [string]$MakeNsis = 'makensis.exe'
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

function Invoke-PackageProcess {
    param([string]$File, [string]$Arguments)

    $process = Start-Process -FilePath $File -ArgumentList $Arguments -WindowStyle Hidden -PassThru
    try {
        if (-not $process.WaitForExit(90000)) {
            $process.Kill()
            throw "Timed out: $File"
        }
        if ($process.ExitCode -ne 0) {
            throw "$File returned exit code $($process.ExitCode)."
        }
    } finally {
        $process.Dispose()
    }
}

$step = 1
try {
    if (-not $IsWindows) {
        throw 'This pipeline creates and installs a Windows package.'
    }

    $buildDir = [IO.Path]::GetFullPath($BuildRoot, (Get-Location).Path)
    $runDir = Join-Path $buildDir ([guid]::NewGuid().ToString('N'))
    $source = Join-Path $runDir 'source'
    $output = Join-Path $runDir 'out'
    $installed = Join-Path $runDir 'installed test copy'

    Write-Host '[1/5] Fetch source from Git'
    New-Item -ItemType Directory -Force -Path $source | Out-Null
    git -C $source init --quiet
    git -C $source fetch --quiet --depth=1 --no-tags -- $Repository $Ref
    git -C $source checkout --quiet --detach FETCH_HEAD
    Write-Host "Commit: $(git -C $source rev-parse HEAD)"

    $step = 2
    Write-Host '[2/5] Build the application and compile the unit tests'
    $build = Join-Path $source 'packaging/build_setup.ps1'
    $buildParams = @{ Output = $output; Python = $Python; MakeNsis = $MakeNsis }
    & $build @buildParams -Phase Application
    & $Python -m py_compile (Join-Path $source 'test_sudoku.py')

    $step = 3
    Write-Host '[3/5] Run the unit tests'
    Push-Location -LiteralPath $source
    try {
        & $Python -m unittest -v
    } finally {
        Pop-Location
    }

    $step = 4
    Write-Host '[4/5] Build the installer'
    & $build @buildParams -Phase Installer
    $version = (Get-Content -LiteralPath (Join-Path $source 'VERSION') -Raw).Trim()
    $installer = Join-Path $output "Sudoku-$version-setup.exe"

    $step = 5
    Write-Host '[5/5] Install, start and uninstall a test copy'
    Invoke-PackageProcess $installer "/S /CI /D=$installed"
    Invoke-PackageProcess (Join-Path $installed 'Sudoku.exe') '--smoke-test'
    $uninstaller = Join-Path $runDir 'uninstall-copy.exe'
    Copy-Item -LiteralPath (Join-Path $installed 'Uninstall.exe') -Destination $uninstaller
    Invoke-PackageProcess $uninstaller "/S _?=$installed"
    if (Test-Path -LiteralPath $installed) {
        throw 'Uninstall left files in the test installation directory.'
    }

    Write-Host "CI PASSED. Installer: $installer"
} catch {
    [Console]::Error.WriteLine("CI FAILED at step ${step}: $($_.Exception.Message)")
    exit $step
}
