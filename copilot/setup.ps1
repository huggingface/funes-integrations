#Requires -Version 5.1
# funes runs this with Windows PowerShell 5.1 on Windows: setup.ps1 add [MEMORY] | setup.ps1 remove
# The hooks and converter run on Node, so Node must be on PATH.
$ErrorActionPreference = 'Stop'
$node = Get-Command node -ErrorAction SilentlyContinue
if (-not $node) {
    [Console]::Error.WriteLine('funes copilot: Node.js is required (hooks and converter run on it); install it or add it to PATH')
    exit 1
}
& $node.Source (Join-Path $PSScriptRoot 'setup.mjs') @args
exit $LASTEXITCODE
