$ErrorActionPreference = 'Stop'
$ProjectRoot = $PSScriptRoot
$PubspecPath = Join-Path $ProjectRoot 'pubspec.yaml'
$OutRoot = Join-Path $ProjectRoot 'out'
Set-Location $ProjectRoot

Write-Host '=== Medialog Report Studio: Windows Release Build ===' -ForegroundColor Cyan

if (-not (Test-Path $PubspecPath)) {
    throw "pubspec.yaml not found: $PubspecPath"
}

$CurrentBranch = (git branch --show-current).Trim()
if ($LASTEXITCODE -ne 0) {
    throw 'Could not determine the current Git branch.'
}
if ($CurrentBranch -ne 'main') {
    throw "Build publishing is allowed only from branch 'main'. Current branch: '$CurrentBranch'. Switch to main and try again."
}

$Pubspec = Get-Content -Path $PubspecPath -Raw -Encoding UTF8
$VersionMatch = [regex]::Match(
    $Pubspec,
    '(?m)^version:\s*(\d+)\.(\d+)\.(\d+)(?:\+\d+)?\s*$'
)
if (-not $VersionMatch.Success) {
    throw 'Could not read a valid x.y.z version from pubspec.yaml.'
}

$Major = [int]$VersionMatch.Groups[1].Value
$Minor = [int]$VersionMatch.Groups[2].Value
$Patch = [int]$VersionMatch.Groups[3].Value
$CurrentVersion = "$Major.$Minor.$Patch"
$NextVersion = "$Major.$Minor.$($Patch + 1)"
$ProjectName = 'medialog_report_studio'
$VersionOutputDir = Join-Path $OutRoot "$ProjectName-$CurrentVersion"

if (Test-Path $VersionOutputDir) {
    throw "Output directory already exists. Refusing to overwrite: $VersionOutputDir"
}

Write-Host "Built version: $CurrentVersion" -ForegroundColor Gray
Write-Host "Next version: $NextVersion" -ForegroundColor Gray
Write-Host "Output: $VersionOutputDir" -ForegroundColor Gray

Write-Host '[1/4] Building Windows Release...' -ForegroundColor Yellow
flutter build windows --release
if ($LASTEXITCODE -ne 0) {
    throw 'Flutter build failed. pubspec.yaml version was not changed and Git was not modified.'
}

$BuildDir = Join-Path $ProjectRoot 'build\windows\x64\runner\Release'
if (-not (Test-Path $BuildDir)) {
    throw "Flutter build output directory not found: $BuildDir"
}

$Executable = Get-ChildItem -Path $BuildDir -Filter '*.exe' -File | Select-Object -First 1
if ($null -eq $Executable) {
    throw 'No executable file was found in the Flutter Release directory.'
}

Write-Host '[2/4] Copying build to out...' -ForegroundColor Yellow
New-Item -ItemType Directory -Path $OutRoot -Force | Out-Null
New-Item -ItemType Directory -Path $VersionOutputDir -Force | Out-Null
try {
    Copy-Item -Path (Join-Path $BuildDir '*') -Destination $VersionOutputDir -Recurse -Force
}
catch {
    Remove-Item -Path $VersionOutputDir -Recurse -Force -ErrorAction SilentlyContinue
    throw
}

Write-Host '[3/4] Updating application version...' -ForegroundColor Yellow
$UpdatedPubspec = [regex]::Replace(
    $Pubspec,
    '(?m)^version:\s*\d+\.\d+\.\d+(?:\+\d+)?\s*$',
    "version: $NextVersion",
    1
)
try {
    [System.IO.File]::WriteAllText(
        $PubspecPath,
        $UpdatedPubspec,
        [System.Text.UTF8Encoding]::new($false)
    )
}
catch {
    Write-Warning "Build copied, but pubspec.yaml could not be updated. Set version to $NextVersion manually."
    throw
}

Write-Host '[4/4] Committing and pushing changes to origin/main...' -ForegroundColor Yellow
git add -A
if ($LASTEXITCODE -ne 0) {
    throw 'Git staging failed. The build was copied and the version was updated, but changes were not committed.'
}

git diff --cached --quiet
$HasStagedChanges = ($LASTEXITCODE -eq 1)
if ($LASTEXITCODE -gt 1) {
    throw 'Could not inspect staged Git changes.'
}

if ($HasStagedChanges) {
    git commit -m "Release $CurrentVersion"
    if ($LASTEXITCODE -ne 0) {
        throw 'Git commit failed. The build was copied and the version was updated, but changes were not pushed.'
    }
}
else {
    Write-Host 'No Git changes to commit.' -ForegroundColor Gray
}

git push origin main
if ($LASTEXITCODE -ne 0) {
    throw 'Git push failed. The local commit (if created) is preserved. Push origin main manually after resolving the Git error.'
}

Write-Host 'Build and publishing completed successfully.' -ForegroundColor Green
Write-Host "Built version: $CurrentVersion" -ForegroundColor Cyan
Write-Host "Next version in pubspec.yaml: $NextVersion" -ForegroundColor Cyan
Write-Host "Output directory: $VersionOutputDir" -ForegroundColor Cyan
Write-Host "Executable: $(Join-Path $VersionOutputDir $Executable.Name)" -ForegroundColor Cyan
Write-Host 'Changes committed and pushed to origin/main.' -ForegroundColor Green
