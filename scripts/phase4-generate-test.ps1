[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$backendDir = Join-Path $repoRoot 'backend'
$docker = Get-Command docker -ErrorAction SilentlyContinue

if (-not $docker) {
    $dockerPath = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
    if (-not (Test-Path -LiteralPath $dockerPath)) {
        throw 'Docker CLI was not found. Start Docker Desktop and reopen PowerShell.'
    }
    $docker = Get-Item -LiteralPath $dockerPath
}
$dockerExe = if ($docker.Source) { $docker.Source } else { $docker.FullName }

$pgvectorStatus = & $dockerExe inspect pgvector --format '{{.State.Status}}' 2>$null
if ($LASTEXITCODE -ne 0 -or $pgvectorStatus -ne 'running') {
    Write-Host 'Starting the pgvector dependency...'
    & $dockerExe compose --project-directory $repoRoot up -d pgvector
    if ($LASTEXITCODE -ne 0) { throw 'Failed to start the pgvector container.' }
}

$pgvectorReady = $false
for ($attempt = 0; $attempt -lt 30; $attempt += 1) {
    $state = & $dockerExe inspect pgvector --format '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' 2>$null
    if ($LASTEXITCODE -eq 0 -and ($state -eq 'running|healthy' -or $state -eq 'running|none')) {
        $pgvectorReady = $true
        break
    }
    Start-Sleep -Seconds 1
}
if (-not $pgvectorReady) {
    throw 'The pgvector container did not become ready within 30 seconds.'
}

Write-Host 'Applying pending database migrations with Goose...'
& $dockerExe run --rm `
    --network pentagi-network `
    --env 'DATABASE_URL=postgresql://postgres:postgres@pgvector:5432/pentagidb?sslmode=disable' `
    --volume "${backendDir}:/src" `
    --volume 'pentagi-go-mod-cache:/go/pkg/mod' `
    --workdir /src `
    golang:1.24 `
    sh -c '/usr/local/go/bin/go run github.com/pressly/goose/v3/cmd/goose@v3.19.2 -dir migrations/sql postgres "$DATABASE_URL" up'
if ($LASTEXITCODE -ne 0) { throw 'Database migration failed.' }

Write-Host 'Generating SQLC bindings...'
& $dockerExe run --rm `
    --network pentagi-network `
    --env 'DATABASE_URL=postgresql://postgres:postgres@pgvector:5432/pentagidb?sslmode=disable' `
    --volume "${backendDir}:/src" `
    --workdir /src `
    sqlc/sqlc:1.27.0 `
    generate -f sqlc/sqlc.yml
if ($LASTEXITCODE -ne 0) { throw 'sqlc generation failed.' }

Write-Host 'Generating gqlgen bindings...'
& $dockerExe run --rm `
    --volume "${backendDir}:/src" `
    --volume 'pentagi-go-mod-cache:/go/pkg/mod' `
    --workdir /src `
    golang:1.24 `
    sh -c '/usr/local/go/bin/go run github.com/99designs/gqlgen generate --verbose --config gqlgen/gqlgen.yml'
if ($LASTEXITCODE -ne 0) { throw 'gqlgen generation failed.' }

Write-Host 'Formatting and testing changed backend packages...'
& $dockerExe run --rm `
    --volume "${backendDir}:/src" `
    --volume 'pentagi-go-mod-cache:/go/pkg/mod' `
    --workdir /src `
    golang:1.24 `
    sh -c '/usr/local/go/bin/gofmt -w pkg/cast/chain_ast.go pkg/csum/chain_summary.go pkg/csum/chain_summary_incremental_test.go pkg/config/config.go pkg/config/config_test.go pkg/controller/context.go pkg/controller/flow.go pkg/controller/flows.go pkg/controller/task.go pkg/controller/subtask.go pkg/controller/subtasks.go pkg/controller/subtask_scheduler_test.go pkg/tools/args.go pkg/providers/assistant.go pkg/providers/performer.go pkg/providers/helpers.go pkg/providers/subtask_patch.go pkg/providers/tool_call_repair.go pkg/providers/tool_call_repair_test.go pkg/database/converter/analytics.go pkg/database/converter/converter.go pkg/graph/schema.resolvers.go && /usr/local/go/bin/go test ./pkg/database/... ./pkg/csum/... ./pkg/providers/... ./pkg/controller/... ./pkg/config/... ./pkg/tools/... ./pkg/graph/...'
if ($LASTEXITCODE -ne 0) { throw 'Backend formatting or tests failed.' }

Write-Host 'Code generation and Phase 4/5/6/7/8/9 backend checks completed.'
