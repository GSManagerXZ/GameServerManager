$ErrorActionPreference = 'Stop'
# Panel can be attached here once it has its own development entry.
$agentEntry = Join-Path (Join-Path $PSScriptRoot 'GSM-agent') 'dev.ps1'
& $agentEntry
exit $LASTEXITCODE
