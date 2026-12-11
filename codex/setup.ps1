# funes's Codex integration: register `funes mcp` as an MCP server, and install a plugin carrying
# the skill Codex lists before any tool is loaded and the hooks that index each turn and, with a
# memory bound, publish at session boundaries. Codex writes its own config.toml. funes never does.
#
#   setup.ps1 add [MEMORY] | setup.ps1 remove

$ErrorActionPreference = 'Stop'

$Here = $PSScriptRoot
# The marketplace root: the plugin itself sits at plugins\funes, where the marketplace points.
$PluginRoot = Join-Path $Here 'codex-plugin'
$PluginDir = Join-Path $PluginRoot 'plugins\funes'
$PluginId = 'funes@huggingface'
$Marketplace = 'huggingface'

$Funes = $env:FUNES_BIN
if (-not $Funes) { $Funes = 'funes' }
# The turns the converter writes name the model of each reply, which funes reads from this version
# on. An older one refuses every turns file.
$MinFunes = [version]'1.15.0'
# funes's MCP server names funes and this agent in its Hub requests: hf-hub appends
# HF_HUB_USER_AGENT_ORIGIN to its User-Agent. The registration is static, so the agent's version,
# which the hooks add, is left out.
$McpEnv = 'HF_HUB_USER_AGENT_ORIGIN=funes; agent/codex'
$Utf8 = [System.Text.UTF8Encoding]::new($false)

. (Join-Path $PluginDir 'convert.ps1')
. (Join-Path $PluginDir 'scripts\common.ps1')
$DataDir = Get-CodexData

function Exit-Usage {
    [Console]::Error.WriteLine('usage: setup.ps1 add [MEMORY] | setup.ps1 remove')
    exit 2
}

function Test-Codex { $null -ne (Get-Command codex -ErrorAction SilentlyContinue) }

function Invoke-Codex([string[]]$arguments) {
    $ErrorActionPreference = 'Continue'
    & codex @arguments | Out-Host
    return $LASTEXITCODE
}

# The directory funes drains for this agent. funes hands us its home and our id. The hook sees
# neither, so the resolved path is written beside it.
function Get-CodexSpool {
    $root = $env:FUNES_HOME
    if (-not $root) { $root = Join-Path (Get-FunesHome) '.funes' }
    $id = $env:FUNES_AGENT_ID
    if (-not $id) { $id = 'codex' }
    return "$root/spool/$id"
}

function Remove-CodexPath([string]$path) {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
}

# What the local memory holds, as `<session id> <stamp of its last indexed turn>` lines, from the
# `funes sessions` listing, a page at a time. A funes that lists no span (before 1.9.0), or none to
# ask, gives none.
function Get-CodexIndexed {
    $rows = [System.Collections.Generic.List[string]]::new()
    $exe = Find-Funes $Funes
    if (-not $exe) { return , $rows }
    $span = [regex]::new('^\[[^ ]* ' + [char]0x2192 + ' ([^\]]*)\] .* turns (.*)$')
    $next = [regex]::new('.* continue with --offset ([0-9]*),')
    $offset = '0'
    while ($offset) {
        try { $run = Invoke-FunesProcess $exe @('sessions', '--memory', 'local', '--limit', '200', '--offset', $offset) } catch { break }
        if ($run.Code -ne 0) { break }
        $page = $run.Out
        $offset = ''
        foreach ($line in $page.Split([char]10)) {
            $line = $line.TrimEnd([char]13)
            $m = $span.Match($line)
            if ($m.Success) { $rows.Add($m.Groups[2].Value + ' ' + $m.Groups[1].Value); continue }
            $m = $next.Match($line)
            if ($m.Success) { $offset = $m.Groups[1].Value }
        }
    }
    return , $rows
}

# A rollout's last turn as `<session id> <stamp>`, converted from its first line, which names the
# session, and its last lines: a turn is made from its own line alone, and Codex writes only a few
# records after the last one.
function Get-CodexLastTurn([string]$src) {
    try { $lines = (Read-FunesText $src).TrimEnd([char]10).Split([char]10) } catch { return '' }
    $sample = [string]::Join("`n", @(@($lines[0]) + @($lines | Select-Object -Last 32)))
    $turns = ConvertFrom-CodexRollout $sample ([IO.Path]::GetFileNameWithoutExtension($src))
    if (-not $turns.Count) { return '' }
    $last = ConvertFrom-FunesJson ($turns[$turns.Count - 1])
    return "$($last['session_id']) $($last['ts'])"
}

# Whether a session the rows file `$old` lists is missing from the rows `$new`: one the memory held
# at the last walk and holds no more.
function Test-CodexLost([string]$old, $new) {
    $held = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($row in $new) { [void]$held.Add($row.Split(' ')[0]) }
    foreach ($row in [IO.File]::ReadAllLines($old)) {
        if ($row -and -not $held.Contains($row.Split(' ')[0])) { return $true }
    }
    return $false
}

# Convert the rollouts Codex has already written, so recall reaches them before the next turn, and
# keep the memory's rows in the plugin's data directory, for the next run to tell what the memory
# lost. A re-run reads only the rollouts newer than the `converted` mark, and skips one whose last
# turn the memory holds. It reads them all when there is no mark yet, or when the memory lost a
# session the last rows listed (a memory rebuilt since).
function Invoke-CodexSeed([string]$spool) {
    $sessions = Get-CodexSessions
    if (-not [IO.Directory]::Exists($sessions)) { return }
    $rows = Join-Path $DataDir 'indexed'
    $stamp = "$FunesMark.$PID"
    [void][IO.Directory]::CreateDirectory($DataDir)
    try {
        $held = Get-CodexIndexed
        [IO.File]::WriteAllText("$rows.new", $(if ($held.Count) { [string]::Join("`n", $held) + "`n" } else { '' }), $Utf8)
        New-FunesStamp $stamp
        $since = $null
        if ([IO.File]::Exists($FunesMark) -and [IO.File]::Exists($rows) -and -not (Test-CodexLost $rows $held)) {
            $since = [IO.File]::GetLastWriteTimeUtc($FunesMark)
        }
        $rollouts = Get-CodexRollouts $sessions $since
        if ([IO.File]::Exists($rows)) { [IO.File]::Delete($rows) }
        [IO.File]::Move("$rows.new", $rows)
        $indexed = [System.Collections.Generic.HashSet[string]]::new([string[]]$held, [StringComparer]::Ordinal)
        foreach ($src in $rollouts) {
            if ($indexed.Count -and $indexed.Contains((Get-CodexLastTurn $src))) { continue }
            try {
                Convert-CodexRollout $src "$spool/$([IO.Path]::GetFileNameWithoutExtension($src)).funes.jsonl"
            } catch {
                [Console]::Error.WriteLine("convert: $src`: $($_.Exception.Message)")
                Remove-FunesFile $stamp
            }
        }
        if ([IO.File]::Exists($stamp)) { Move-FunesFile $stamp $FunesMark }
    } finally {
        Remove-FunesFile $stamp
        Remove-FunesFile "$rows.new"
    }
}

# The plugin's hooks: a static file per binding, plus the memory in a file the push hook reads. The
# hook commands never carry the memory, so nothing has to generate JSON.
function Set-CodexHooks([string]$memory) {
    if ($memory) {
        Copy-Item -LiteralPath (Join-Path $Here 'hooks-remote.json') -Destination (Join-Path $PluginDir 'hooks.json') -Force
        Set-FunesRecord 'memory' $memory
    } else {
        Copy-Item -LiteralPath (Join-Path $Here 'hooks-local.json') -Destination (Join-Path $PluginDir 'hooks.json') -Force
        Remove-CodexPath (Join-Path $FunesRecords 'memory')
    }
}

# An argument as PowerShell reads it back, for a command printed to paste there: quoted when it
# holds anything but the characters a path or a memory name is made of.
function Format-FunesArgument([string]$a) {
    if ($a -match '^[\w.:/\\=+-]+$') { return $a }
    return "'" + $a.Replace("'", "''") + "'"
}

function Write-CodexManualAdd([string]$memory) {
    Write-Output "  codex plugin marketplace add $(Format-FunesArgument $PluginRoot)"
    Write-Output "  codex plugin add $PluginId"
    $register = "  codex mcp add funes --env $(Format-FunesArgument $McpEnv) -- $(Format-FunesArgument $Funes) mcp"
    if ($memory) { $register += " $(Format-FunesArgument $memory)" }
    Write-Output $register
}

# Refuse before touching anything rather than convert sessions into turns funes would refuse. A
# funes that reports no version is let through.
function Assert-CodexFunes {
    $exe = Find-Funes $Funes
    if (-not $exe) { return }
    try { $run = Invoke-FunesProcess $exe @('--version') } catch { return }
    if ($run.Out -notmatch '[0-9]+(\.[0-9]+)+') { return }
    $found = $Matches[0]
    $parts = @($found.Split('.') + @('0', '0') | Select-Object -First 3)
    if ([version]($parts -join '.') -lt $MinFunes) {
        [Console]::Error.WriteLine("funes $found is too old for this integration: its turns need funes $MinFunes or newer. Run ``funes update``, then ``funes add codex`` again.")
        exit 1
    }
}

function Add-Codex([string]$memory) {
    Assert-CodexFunes
    Set-CodexHooks $memory

    $spool = Get-CodexSpool
    [void][IO.Directory]::CreateDirectory($spool)
    Set-FunesRecord 'spool' $spool
    Set-FunesRecord 'funes-bin' $Funes
    Invoke-CodexSeed $spool

    if (-not (Test-Codex)) {
        Write-Output "the funes plugin is installed at $PluginDir"
        Write-Output '`codex` is not on PATH. Once it is, run:'
        Write-CodexManualAdd $memory
        return
    }

    if ((Invoke-Codex @('plugin', 'marketplace', 'add', $PluginRoot)) -ne 0) {
        [Console]::Error.WriteLine("``codex plugin`` couldn't take funes's marketplace: upgrade Codex (funes's hooks ride in a plugin), then run ``funes add codex`` again.")
        exit 1
    }
    # Installing an installed plugin re-copies the source, so refreshed hooks take effect without a
    # version bump. `mcp add` overwrites an existing registration, so a re-run may change the
    # memory.
    $rc = Invoke-Codex @('plugin', 'add', $PluginId)
    if ($rc -ne 0) { exit $rc }
    $register = @('mcp', 'add', 'funes', '--env', $McpEnv, '--', $Funes, 'mcp')
    if ($memory) { $register += $memory }
    $rc = Invoke-Codex $register
    if ($rc -ne 0) { exit $rc }
    if ($memory) {
        Write-Output "installed funes into Codex: recall, per-turn indexing, and publishing to $memory."
    } else {
        Write-Output 'installed funes into Codex: recall and per-turn indexing, local only.'
    }
    # Codex skips a hook until its exact command is trusted, so an install that says nothing here
    # reads as automation that silently never runs.
    Write-Output 'run `/hooks` in Codex to review and trust them: until then Codex skips them.'
}

# Run one `codex` removal. A registration codex has already forgotten is a success. Any other
# failure keeps its diagnostics rather than claiming a partial uninstall worked. Out-String would
# wrap the output at the console's width, splitting the message looked for.
function Remove-CodexRegistration([string]$absent, [string[]]$arguments) {
    $ErrorActionPreference = 'Continue'
    $out = (& codex @arguments 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE -ne 0 -and -not $out.Contains($absent)) {
        [Console]::Error.WriteLine($out.TrimEnd())
        exit 1
    }
}

function Remove-Codex {
    # The spool holds converted copies of Codex's own rollouts, so dropping it loses nothing a
    # re-add cannot rebuild, and leaving it would have funes keep indexing an agent it no longer
    # serves. The data directory holds the hooks' log and the mark of their sweeps, nothing a re-add
    # needs.
    Remove-CodexPath (Get-CodexSpool)
    Remove-CodexPath $DataDir
    Remove-CodexPath (Join-Path $FunesRecords 'spool')
    Remove-CodexPath (Join-Path $FunesRecords 'funes-bin')

    if (-not (Test-Codex)) {
        Write-Output '`codex` is not on PATH: the plugin files were removed. Once it is, remove the registrations manually:'
        Write-Output '  codex mcp remove funes'
        Write-Output "  codex plugin remove $PluginId"
        Write-Output "  codex plugin marketplace remove $Marketplace"
        return
    }

    Remove-CodexRegistration "No MCP server named 'funes' found" @('mcp', 'remove', 'funes')
    $rc = Invoke-Codex @('plugin', 'remove', $PluginId)
    if ($rc -ne 0) { exit $rc }
    Remove-CodexRegistration 'is not configured or installed' @('plugin', 'marketplace', 'remove', $Marketplace)
    Write-Output 'removed funes from Codex: recall registration, plugin, hooks, and skill.'
}

# The agents' own programs write UTF-8, which Windows PowerShell reads in the console's code page,
# garbling what is past ASCII on its way to the user. It is read as UTF-8 while this script runs,
# and the console gets its code page back after.
$consoleEncoding = $null
try {
    $consoleEncoding = [Console]::OutputEncoding
    [Console]::OutputEncoding = $Utf8
} catch {}
try {
    switch -CaseSensitive ($args[0]) {
        'add' {
            if ($args.Count -gt 2) { Exit-Usage }
            $memory = ''
            if ($args.Count -eq 2) { $memory = $args[1] }
            Add-Codex $memory
        }
        'remove' {
            if ($args.Count -ne 1) { Exit-Usage }
            Remove-Codex
        }
        default { Exit-Usage }
    }
} finally {
    if ($consoleEncoding) { try { [Console]::OutputEncoding = $consoleEncoding } catch {} }
}
exit 0
