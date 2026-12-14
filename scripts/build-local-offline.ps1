[CmdletBinding()]
param(
    [string]$ImageName = 'pentagi-local:zh',
    [string]$PackageVersion = 'local-zh'
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$backendDir = Join-Path $repoRoot 'backend'
$buildDir = Join-Path $repoRoot 'build'
$frontendIndex = Join-Path $repoRoot 'frontend\dist\index.html'
$offlineDockerfile = Join-Path $repoRoot 'Dockerfile.offline'
$docker = Get-Command docker -ErrorAction SilentlyContinue

if (-not $docker) {
    $dockerPath = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
    if (-not (Test-Path -LiteralPath $dockerPath)) {
        throw 'Docker CLI was not found. Start Docker Desktop and reopen PowerShell.'
    }
    $docker = Get-Item -LiteralPath $dockerPath
}
$dockerExe = if ($docker.Source) { $docker.Source } else { $docker.FullName }

if (-not (Test-Path -LiteralPath $frontendIndex)) {
    throw 'frontend/dist is missing. Build the frontend before running this offline image build.'
}

foreach ($requiredImage in @('golang:1.24', 'pentagi-local:dev')) {
    & $dockerExe image inspect $requiredImage *> $null
    if ($LASTEXITCODE -ne 0) {
        throw "Required cached image '$requiredImage' was not found locally."
    }
}

New-Item -ItemType Directory -Force -Path $buildDir | Out-Null

Write-Host 'Compiling the current backend with cached Go modules...'
$linkerFlags = "-X pentagi/pkg/version.PackageName=pentagi -X pentagi/pkg/version.PackageVer=$PackageVersion -X pentagi/pkg/version.PackageRev=local"
$compileArgs = @(
    'run'
    '--rm'
    '--env', 'CGO_ENABLED=0'
    '--mount', "type=bind,source=$backendDir,target=/src"
    '--mount', "type=bind,source=$buildDir,target=/out"
    '--mount', 'type=volume,source=pentagi-go-mod-cache,target=/go/pkg/mod'
    '--workdir', '/src'
    'golang:1.24'
    'go', 'build'
    '-trimpath'
    '-ldflags', $linkerFlags
    '-o', '/out/pentagi-local'
    './cmd/pentagi'
)
# Docker writes progress to stderr. Under PowerShell 5.1 with $ErrorActionPreference = 'Stop',
# those progress lines raise terminating errors and abort the build even when docker itself
# succeeds. Run the native calls under 'Continue' and judge them by their exit code instead.
$ErrorActionPreference = 'Continue'
& $dockerExe @compileArgs
$compileExitCode = $LASTEXITCODE
if ($compileExitCode -ne 0) {
    throw 'Backend compilation failed.'
}

Write-Host "Building offline overlay image $ImageName..."
& $dockerExe build `
    --pull=false `
    --progress=plain `
    --file $offlineDockerfile `
    --tag $ImageName `
    $repoRoot
$buildExitCode = $LASTEXITCODE
if ($buildExitCode -ne 0) {
    throw 'Offline overlay image build failed.'
}

Write-Host "Offline image built successfully: $ImageName"
