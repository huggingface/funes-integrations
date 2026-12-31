# Runs without funes or a real Copilot CLI: a fake funes records its arguments, and the install
# goes into a temporary COPILOT_HOME / FUNES_HOME.
#   powershell -NoProfile -ExecutionPolicy Bypass -File test\run.ps1
$ErrorActionPreference = 'Stop'
$bundle = Split-Path -Parent $PSScriptRoot
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("funes-copilot-test-" + [Guid]::NewGuid().ToString('N'))
$sid = '11111111-2222-3333-4444-555555555555'
$fail = 0
function Check($ok, $what) { if ($ok) { "ok   $what" } else { "FAIL $what"; $script:fail++ } }

try {
    $copilot = Join-Path $tmp 'copilot'; $fhome = Join-Path $tmp 'funes'
    New-Item -ItemType Directory -Force (Join-Path $copilot "session-state\$sid") | Out-Null
    Copy-Item (Join-Path $PSScriptRoot 'fixture\events.jsonl') (Join-Path $copilot "session-state\$sid\events.jsonl")
    # JSONC with a comment and a trailing comma, plus an unrelated server that must survive.
    Set-Content -Encoding UTF8 (Join-Path $copilot 'mcp-config.json') "{`n // mine`n `"mcpServers`": { `"other`": { `"type`": `"local`", `"command`": `"x`" }, } }"
    $callLog = Join-Path $tmp 'calls.txt'
    $fake = Join-Path $tmp 'funes.cmd'
    Set-Content -Encoding ASCII $fake "@echo %* >> `"$callLog`"`r`n@exit /b 0"

    # Install a copy of the bundle, as funes does.
    $inst = Join-Path $fhome 'agents\copilot'
    New-Item -ItemType Directory -Force $inst | Out-Null
    Copy-Item "$bundle\*" $inst -Recurse -Exclude test
    $env:COPILOT_HOME = $copilot; $env:FUNES_HOME = $fhome.Replace('\', '/')
    $env:FUNES_BIN = $fake; $env:FUNES_AGENT_ID = 'copilot'

    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $inst 'setup.ps1') add | Out-Null
    Check ($LASTEXITCODE -eq 0) 'setup add exits 0'

    $mcp = Get-Content -Raw (Join-Path $copilot 'mcp-config.json') | ConvertFrom-Json
    Check ($mcp.mcpServers.funes.args -contains 'mcp') 'funes MCP server registered'
    Check ($null -ne $mcp.mcpServers.other) 'other MCP server preserved'
    $hooksPath = Join-Path $copilot 'hooks\funes-copilot.json'
    $hooks = Get-Content -Raw $hooksPath | ConvertFrom-Json
    Check ($hooks.hooks.agentStop[0].powershell -match 'hook\.mjs.* agentStop') 'agentStop hook registered'

    $spoolFile = Join-Path $fhome "spool\copilot\$sid.funes.jsonl"
    Check (Test-Path $spoolFile) 'existing session converted at install'
    $turns = @(Get-Content $spoolFile | ForEach-Object { $_ | ConvertFrom-Json })
    Check ($turns.Count -eq 6) "6 non-empty turns (got $($turns.Count))"
    Check (($turns | ForEach-Object seq) -join ',' -eq '0,1,2,3,4,5') 'seq is dense from 0'
    Check ($turns[0].ts -eq '2026-12-29T10:00:05Z' -and $turns[0].harness -eq 'copilot' -and $turns[0].cwd -eq 'C:\work\demo') 'user turn fields'
    Check (($turns[1].blocks | ForEach-Object block_type) -join ',' -eq 'thinking,text,tool_use') 'assistant blocks in order'
    Check ($turns[2].blocks[0].tool_name -eq 'grep' -and $turns[2].blocks[0].tool_use_id -eq 'c1') 'tool_result paired with its call'
    Check ($turns[4].blocks[0].is_error -eq $true -and $turns[4].blocks[0].text -eq 'Failed to apply patch') 'failed tool call flagged'

    # A hook run: converts, then runs `funes index --harness copilot`.
    Remove-Item $spoolFile
    '{"sessionId":"' + $sid + '"}' | & node (Join-Path $inst 'hook.mjs') agentStop
    for ($i = 0; $i -lt 40 -and -not ((Test-Path $spoolFile) -and (Test-Path $callLog) -and ((Get-Content $callLog) -match 'index --harness')); $i++) { Start-Sleep -Milliseconds 250 }
    Check (Test-Path $spoolFile) 'hook re-converted the session'
    Check ((Test-Path $callLog) -and ((Get-Content $callLog) -match 'index --harness copilot')) 'hook ran funes index --harness copilot'

    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $inst 'setup.ps1') remove | Out-Null
    Check (-not (Test-Path $hooksPath)) 'remove deletes the hooks file'
    $mcp = Get-Content -Raw (Join-Path $copilot 'mcp-config.json') | ConvertFrom-Json
    Check (($null -eq $mcp.mcpServers.funes) -and ($null -ne $mcp.mcpServers.other)) 'remove drops only the funes server'
}
finally {
    Remove-Item Env:COPILOT_HOME, Env:FUNES_HOME, Env:FUNES_BIN, Env:FUNES_AGENT_ID -ErrorAction SilentlyContinue
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
if ($fail) { "$fail check(s) failed"; exit 1 }
'all checks passed'
