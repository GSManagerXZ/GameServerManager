$ErrorActionPreference = 'Stop'
$agentEntry = Join-Path (Join-Path $PSScriptRoot 'GSM-agent') 'dev.ps1'
& $agentEntry --with-panel @args
exit $LASTEXITCODE
