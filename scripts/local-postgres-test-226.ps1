# Local proof for migration 226. Docker only. Does not read frontend/.env and does not
# connect to Stage or production. Do not apply 226_test_pos_extra_portions.sql outside this lab.

param(
  [string]$ContainerName = "alcazar-pg-extras-226",
  [int]$HostPort = 54337,
  [string]$DbName = "postgres",
  [string]$DbUser = "postgres",
  [string]$DbPassword = "postgres"
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$schema = Join-Path $root "supabase\schema"

function Invoke-PsqlFile([string]$file) {
  $path = Join-Path $schema $file
  if (-not (Test-Path $path)) { throw "Missing $path" }
  Write-Host "Applying $file ..."
  Get-Content $path -Raw | docker exec -i -e PGPASSWORD=$DbPassword $ContainerName `
    psql -U $DbUser -d $DbName -v ON_ERROR_STOP=1 -f -
  if ($LASTEXITCODE -ne 0) { throw "psql failed for $file" }
}

$existing = docker ps -aq -f "name=^/${ContainerName}$"
if ($existing) {
  Write-Host "Removing previous $ContainerName ..."
  docker rm -f $ContainerName | Out-Null
}

Write-Host "Starting $ContainerName on localhost:${HostPort} ..."
docker run --name $ContainerName -e POSTGRES_PASSWORD=$DbPassword -p "${HostPort}:5432" -d postgres:16 | Out-Null

$ready = $false
foreach ($attempt in 1..30) {
  docker exec $ContainerName pg_isready -U $DbUser -d $DbName | Out-Null
  if ($LASTEXITCODE -eq 0) { $ready = $true; break }
  Start-Sleep -Seconds 1
}
if (-not $ready) { throw "Postgres did not become ready" }

Invoke-PsqlFile "212_test_local_bootstrap.sql"
Invoke-PsqlFile "212_pos_simple_extras.sql"
Invoke-PsqlFile "213_pos_simple_extras_ui.sql"
Invoke-PsqlFile "214_station_pos_extra_groups_read.sql"
Invoke-PsqlFile "226_pos_extra_portions.sql"
Invoke-PsqlFile "212_test_pos_simple_extras.sql"
Invoke-PsqlFile "213_test_pos_simple_extras_ui.sql"
Invoke-PsqlFile "226_test_pos_extra_portions.sql"
Write-Host "Local 226 extra portions proof finished."
