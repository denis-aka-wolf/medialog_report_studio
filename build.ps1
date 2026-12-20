$ErrorActionPreference = 'Stop'
$ProjectRoot = $PSScriptRoot
$PubspecPath = Join-Path $ProjectRoot 'pubspec.yaml'
$OutRoot = Join-Path $ProjectRoot 'out'
Set-Location $ProjectRoot
Write-Host '=== Medialog Report Studio: Windows Release Build ===' -ForegroundColor Cyan
if (-not (Test-Path $PubspecPath)) { throw "pubspec.yaml not found: $PubspecPath" }
$Pubspec = Get-Content -Path $PubspecPath -Raw -Encoding UTF8
$VersionMatch = [regex]::Match($Pubspec, '(?m)^version:\s*(\d+\.\d+\.\d+)(?:\+(\d+))?\s*$')
if (-not $VersionMatch.Success) { throw 'Could not read the version from pubspec.yaml.' }
$AppVersion = $VersionMatch.Groups[1].Value
$BuildNumber = 0
if ($VersionMatch.Groups[2].Success) { $BuildNumber = [int]$VersionMatch.Groups[2].Value }
$CurrentVersion = "$AppVersion+$BuildNumber"
$NextVersion = "$AppVersion+$($BuildNumber + 1)"
$ProjectName = 'medialog_report_studio'
$VersionOutputDir = Join-Path $OutRoot "$ProjectName-$CurrentVersion"
if (Test-Path $VersionOutputDir) { throw "Output directory already exists. Refusing to overwrite: $VersionOutputDir" }
Write-Host "Version: $CurrentVersion" -ForegroundColor Gray
Write-Host "Output: $VersionOutputDir" -ForegroundColor Gray
Write-Host '[1/3] Building Windows Release...' -ForegroundColor Yellow
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw 'Flutter build failed. pubspec.yaml version was not changed.' }
$BuildDir = Join-Path $ProjectRoot 'build\windows\x64\runner\Release'
if (-not (Test-Path $BuildDir)) { throw "Flutter build output directory not found: $BuildDir" }
$Executable = Get-ChildItem -Path $BuildDir -Filter '*.exe' -File | Select-Object -First 1
if ($null -eq $Executable) { throw 'No executable file was found in the Flutter Release directory.' }
Write-Host '[2/3] Copying build to out...' -ForegroundColor Yellow
New-Item -ItemType Directory -Path $OutRoot -Force | Out-Null
New-Item -ItemType Directory -Path $VersionOutputDir -Force | Out-Null
try { Copy-Item -Path (Join-Path $BuildDir '*') -Destination $VersionOutputDir -Recurse -Force }
catch { Remove-Item -Path $VersionOutputDir -Recurse -Force -ErrorAction SilentlyContinue; throw }
Write-Host '[3/3] Incrementing build number...' -ForegroundColor Yellow
$UpdatedPubspec = [regex]::Replace($Pubspec, '(?m)^version:\s*\d+\.\d+\.\d+(?:\+\d+)?\s*$', "version: $NextVersion", 1)
try { [System.IO.File]::WriteAllText($PubspecPath, $UpdatedPubspec, [System.Text.UTF8Encoding]::new($false)) }
catch { Write-Warning "Build copied, but pubspec.yaml could not be updated. Set version to $NextVersion manually."; throw }
Write-Host 'Build completed successfully.' -ForegroundColor Green
Write-Host "Built version: $CurrentVersion" -ForegroundColor Cyan
Write-Host "Next version in pubspec.yaml: $NextVersion" -ForegroundColor Cyan
Write-Host "Output directory: $VersionOutputDir" -ForegroundColor Cyan
Write-Host "Executable: $(Join-Path $VersionOutputDir $Executable.Name)" -ForegroundColor Cyan