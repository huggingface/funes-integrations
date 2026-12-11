# funes's Claude Code integration: register `funes mcp` as a user-scoped MCP server, and install a
# plugin with a memory skill and hooks that index each turn and, with a memory bound, publish at
# session boundaries. funes never edits the user's settings.json.
#
#   setup.ps1 add [MEMORY] | setup.ps1 remove

$ErrorActionPreference = 'Stop'

$Here = $PSScriptRoot
$PluginRoot = Join-Path $Here 'claude-plugin'
$Plugin = Join-Path $PluginRoot 'funes'
$PluginId = 'funes@huggingface'
$Marketplace = 'huggingface'

$Funes = $env:FUNES_BIN
if (-not $Funes) { $Funes = 'funes' }
# The turns the converter writes name the model of each reply and whether each call failed, which
# funes reads from this version on. An older one refuses every turns file.
$MinFunes = [version]'1.15.0'
# funes's MCP server names funes and this agent in its Hub requests: hf-hub appends
# HF_HUB_USER_AGENT_ORIGIN to its User-Agent. The registration is static, so the agent's version,
# which the hooks add, is left out.
$McpEnv = 'HF_HUB_USER_AGENT_ORIGIN=funes; agent/claude'
$Utf8 = [System.Text.UTF8Encoding]::new($false)

. (Join-Path $Plugin 'convert.ps1')
. (Join-Path $Plugin 'scripts\common.ps1')

function Exit-Usage {
    [Console]::Error.WriteLine('usage: setup.ps1 add [MEMORY] | setup.ps1 remove')
    exit 2
}

function Test-Claude { $null -ne (Get-Command claude -ErrorAction SilentlyContinue) }

function Invoke-Claude([string[]]$arguments) {
    $ErrorActionPreference = 'Continue'
    & claude @arguments | Out-Host
    return $LASTEXITCODE
}

function Invoke-ClaudeQuietly([string[]]$arguments) {
    $ErrorActionPreference = 'Continue'
    & claude @arguments *> $null
}

# The directory funes drains for this agent. funes hands us its home and our id. The hook sees
# neither, so the resolved path is written beside it.
function Get-ClaudeSpool {
    $root = $env:FUNES_HOME
    if (-not $root) { $root = Join-Path (Get-FunesHome) '.funes' }
    $id = $env:FUNES_AGENT_ID
    if (-not $id) { $id = 'claude' }
    return "$root/spool/$id"
}

function Remove-ClaudePath([string]$path) {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
}

# What the local memory holds, as `<session id> <stamp of its last indexed turn> <turn count>` rows,
# from the `funes sessions` listing, a page at a time. With no funes to ask, there are none.
function Get-ClaudeIndexed {
    $rows = [System.Collections.Generic.List[string]]::new()
    $exe = Find-Funes $Funes
    if (-not $exe) { return , $rows }
    $span = [regex]::new('^\[[^ ]* ' + [char]0x2192 + ' ([^\]]*)\] .* ([0-9]+) turns (.*)$')
    # funes before 1.9.0 lists a day where a span would be.
    $day = [regex]::new('^\[[^\] ]*\] .* turns (.*)$')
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
            if ($m.Success) { $rows.Add($m.Groups[3].Value + ' ' + $m.Groups[1].Value + ' ' + $m.Groups[2].Value); continue }
            $m = $day.Match($line)
            if ($m.Success) { $rows.Add($m.Groups[1].Value); continue }
            $m = $next.Match($line)
            if ($m.Success) { $offset = $m.Groups[1].Value }
        }
    }
    return , $rows
}

# A transcript's last turn as `<session id> <stamp>`, converted from its last lines alone: a turn is
# made from its own line, and Claude Code writes only a few records after the last one.
function Get-ClaudeLastTurn([string]$src) {
    try { $lines = (Read-FunesText $src).TrimEnd([char]10).Split([char]10) } catch { return '' }
    $tail = [string]::Join("`n", @($lines | Select-Object -Last 32))
    $harness = $env:FUNES_AGENT_ID
    if (-not $harness) { $harness = 'claude' }
    $turns = ConvertFrom-ClaudeTranscript $tail (Get-ClaudeStem $src) $harness ''
    if (-not $turns.Count) { return '' }
    $last = ConvertFrom-FunesJson ($turns[$turns.Count - 1])
    return "$($last['session_id']) $($last['ts'])"
}

# Convert the transcripts Claude Code has already written, so recall reaches them before the next
# turn, and keep the memory's rows in the `indexed` record for the converter. A re-run reads only
# the transcripts newer than the `converted` mark, and skips one whose last turn the memory holds.
# It reads them all when there is no mark yet, or when the memory lost a session the last rows
# listed (a memory rebuilt since).
function Invoke-ClaudeSeed([string]$spool) {
    $projects = Get-ClaudeProjects
    if (-not [IO.Directory]::Exists($projects)) { return }
    $rows = Join-Path $FunesRecords 'indexed'
    $stamp = "$FunesMark.$PID"
    try {
        $held = Get-ClaudeIndexed
        [IO.File]::WriteAllText("$rows.new", $(if ($held.Count) { [string]::Join("`n", $held) + "`n" } else { '' }), $Utf8)
        New-FunesStamp $stamp
        $since = $null
        if ([IO.File]::Exists($FunesMark) -and [IO.File]::Exists($rows) -and -not (Test-ClaudeLost $rows $held)) {
            $since = [IO.File]::GetLastWriteTimeUtc($FunesMark)
        }
        $transcripts = Get-ClaudeTranscripts $projects $since
        if ([IO.File]::Exists($rows)) { [IO.File]::Delete($rows) }
        [IO.File]::Move("$rows.new", $rows)
        $indexed = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($row in $held) {
            $fields = $row.Split(' ')
            if ($fields.Length -eq 3) { [void]$indexed.Add($fields[0] + ' ' + $fields[1]) }
        }
        foreach ($src in $transcripts) {
            if ($indexed.Count -and $indexed.Contains((Get-ClaudeLastTurn $src))) { continue }
            try {
                Convert-ClaudeTranscript $src "$spool/$(Get-ClaudeStem $src).funes.jsonl" $rows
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

# Whether a session the rows file `$old` lists is missing from the rows `$new`: one the memory held
# at the last walk and holds no more.
function Test-ClaudeLost([string]$old, $new) {
    $held = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($row in $new) { [void]$held.Add($row.Split(' ')[0]) }
    foreach ($row in [IO.File]::ReadAllLines($old)) {
        if ($row -and -not $held.Contains($row.Split(' ')[0])) { return $true }
    }
    return $false
}

# The plugin's hooks: a static file per binding, plus the memory in a file the push hook reads. The
# hook commands never carry the memory, so nothing has to generate JSON.
function Set-ClaudeHooks([string]$memory) {
    $hooks = Join-Path $Plugin 'hooks'
    [void][IO.Directory]::CreateDirectory($hooks)
    if ($memory) {
        Copy-Item -LiteralPath (Join-Path $Here 'hooks-remote.windows.json') -Destination (Join-Path $hooks 'hooks.json') -Force
        Set-FunesRecord 'memory' $memory
    } else {
        Copy-Item -LiteralPath (Join-Path $Here 'hooks-local.windows.json') -Destination (Join-Path $hooks 'hooks.json') -Force
        Remove-ClaudePath (Join-Path $FunesRecords 'memory')
    }
}

# An argument as PowerShell reads it back, for a command printed to paste there: quoted when it
# holds anything but the characters a path or a memory name is made of.
function Format-FunesArgument([string]$a) {
    if ($a -match '^[\w.:/\\=+-]+$') { return $a }
    return "'" + $a.Replace("'", "''") + "'"
}

function Write-ClaudeManualAdd([string]$memory) {
    Write-Output "  claude plugin marketplace add $(Format-FunesArgument $PluginRoot)"
    Write-Output "  claude plugin install $PluginId"
    $register = "  claude mcp add funes -s user -e $(Format-FunesArgument $McpEnv) -- $(Format-FunesArgument $Funes) mcp"
    if ($memory) { $register += " $(Format-FunesArgument $memory)" }
    Write-Output $register
}

# Refuse before touching anything rather than convert transcripts into turns funes would refuse. A
# funes that reports no version is let through.
function Assert-ClaudeFunes {
    $exe = Find-Funes $Funes
    if (-not $exe) { return }
    try { $run = Invoke-FunesProcess $exe @('--version') } catch { return }
    if ($run.Out -notmatch '[0-9]+(\.[0-9]+)+') { return }
    $found = $Matches[0]
    $parts = @($found.Split('.') + @('0', '0') | Select-Object -First 3)
    if ([version]($parts -join '.') -lt $MinFunes) {
        [Console]::Error.WriteLine("funes $found is too old for this integration: its turns need funes $MinFunes or newer. Run ``funes update``, then ``funes add claude`` again.")
        exit 1
    }
}

function Add-Claude([string]$memory) {
    Assert-ClaudeFunes
    Set-ClaudeHooks $memory

    $spool = Get-ClaudeSpool
    [void][IO.Directory]::CreateDirectory($spool)
    Set-FunesRecord 'spool' $spool
    Set-FunesRecord 'funes-bin' $Funes
    Invoke-ClaudeSeed $spool

    if (-not (Test-Claude)) {
        Write-Output "the funes plugin is installed at $PluginRoot"
        Write-Output '`claude` is not on PATH. Once it is, run:'
        Write-ClaudeManualAdd $memory
        return
    }

    if ((Invoke-Claude @('plugin', 'marketplace', 'add', $PluginRoot)) -ne 0) {
        [Console]::Error.WriteLine("``claude plugin`` couldn't take funes's marketplace: upgrade Claude Code (funes's hooks ride in a plugin), then run ``funes add claude`` again.")
        exit 1
    }
    # A plain install is a no-op for an installed plugin and update is version-gated, so refreshed
    # content takes effect only after an uninstall.
    Invoke-ClaudeQuietly @('plugin', 'uninstall', $PluginId)
    $rc = Invoke-Claude @('plugin', 'install', $PluginId)
    if ($rc -ne 0) { exit $rc }

    # `mcp add` errors when funes is already registered, so a re-run to change the memory would
    # fail without this.
    Invoke-ClaudeQuietly @('mcp', 'remove', 'funes')
    $register = @('mcp', 'add', 'funes', '-s', 'user', '-e', $McpEnv, '--', $Funes, 'mcp')
    if ($memory) { $register += $memory }
    $rc = Invoke-Claude $register
    if ($rc -ne 0) { exit $rc }

    if ($memory) {
        Write-Output "installed funes into Claude Code: recall, per-turn indexing, and publishing to $memory (restart Claude Code if it's running)."
    } else {
        Write-Output "installed funes into Claude Code: recall and per-turn indexing, local only (restart Claude Code if it's running)."
    }
}

# Run one `claude` removal. A registration claude has already forgotten is a success. Any other
# failure keeps its diagnostics rather than claiming a partial uninstall worked. Out-String would
# wrap the output at the console's width, splitting the message looked for.
function Remove-ClaudeRegistration([string]$absent, [string[]]$arguments) {
    $ErrorActionPreference = 'Continue'
    $out = (& claude @arguments 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE -ne 0 -and -not $out.Contains($absent)) {
        [Console]::Error.WriteLine($out.TrimEnd())
        exit 1
    }
}

function Remove-Claude {
    # The spool holds converted copies of Claude Code's own transcripts, so dropping it loses
    # nothing a re-add cannot rebuild, and leaving it would have funes keep indexing an agent it no
    # longer serves.
    Remove-ClaudePath (Get-ClaudeSpool)
    foreach ($name in 'spool', 'funes-bin', 'converted', 'indexed', 'pushed') { Remove-ClaudePath (Join-Path $FunesRecords $name) }

    if (-not (Test-Claude)) {
        Write-Output '`claude` is not on PATH: the plugin files were removed. Once it is, remove the registrations manually:'
        Write-Output '  claude mcp remove funes -s user'
        Write-Output "  claude plugin uninstall $PluginId"
        Write-Output "  claude plugin marketplace remove $Marketplace"
        return
    }

    Remove-ClaudeRegistration 'No MCP server named "funes"' @('mcp', 'remove', 'funes', '-s', 'user')
    Remove-ClaudeRegistration "Plugin `"$PluginId`" not found" @('plugin', 'uninstall', $PluginId)
    Remove-ClaudeRegistration "Marketplace '$Marketplace' not found" @('plugin', 'marketplace', 'remove', $Marketplace)
    Write-Output 'removed funes from Claude Code: recall registration, hooks plugin, and installed files.'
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
            Add-Claude $memory
        }
        'remove' {
            if ($args.Count -ne 1) { Exit-Usage }
            Remove-Claude
        }
        default { Exit-Usage }
    }
} finally {
    if ($consoleEncoding) { try { [Console]::OutputEncoding = $consoleEncoding } catch {} }
}
exit 0
