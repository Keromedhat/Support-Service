# Rebuilds the LOCAL practice database from zero and runs every migration, then every test.
# Usage:  powershell -File db\rebuild_local.ps1            (all tests)
#         powershell -File db\rebuild_local.ps1 -NoTests
param([switch]$NoTests, [string]$Db = 'supportservice_dev')

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$psql = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$env:PGPASSWORD = ((Get-Content "$root\.env.local") -match '^LOCAL_PG_PASSWORD=') -replace '^LOCAL_PG_PASSWORD=', ''
$env:PGCLIENTENCODING = 'UTF8'
$common = @('-h', 'localhost', '-p', '5432', '-U', 'postgres', '-v', 'ON_ERROR_STOP=1', '-q', '-X')

function Invoke-Sql([string]$database, [string]$file) {
    & $psql @common -d $database -f $file
    if ($LASTEXITCODE -ne 0) { throw "FAILED: $file" }
}

& $psql @common -d postgres -c "DROP DATABASE IF EXISTS $Db WITH (FORCE);" -c "CREATE DATABASE $Db;"
if ($LASTEXITCODE -ne 0) { throw 'Could not create the database' }

Invoke-Sql $Db "$root\db\local\00_supabase_stub.sql"
foreach ($m in Get-ChildItem "$root\supabase\migrations\*.sql" | Sort-Object Name) {
    Write-Host "migration  $($m.Name)"
    Invoke-Sql $Db $m.FullName
}

if (-not $NoTests) {
    foreach ($t in Get-ChildItem "$root\db\tests\*.sql" | Sort-Object Name) {
        Write-Host "test       $($t.Name)"
        Invoke-Sql $Db $t.FullName
    }
}
Write-Host 'DONE - all migrations (and tests) passed.'
