# funes's Antigravity integration: register `funes mcp` as an MCP server, and install a plugin
# carrying the skill and the hooks that index each turn and, with a memory bound, publish when a
# session starts. `agy` writes ~\.gemini\config, which the CLI, desktop app and IDE share. funes
# never does.
#
#   setup.ps1 add [MEMORY] | setup.ps1 remove

$ErrorActionPreference = 'Stop'

$Here = $PSScriptRoot
$PluginDir = Join-Path $Here 'agy-plugin'
# The name agy installs the plugin under: the one its plugin.json gives.
$PluginName = 'funes'

$Funes = $env:FUNES_BIN
if (-not $Funes) { $Funes = 'funes' }
# The turns the converter writes name the model of each reply and whether each call failed, which
# funes reads from this version on. An older one refuses every turns file.
$MinFunes = [version]'1.15.0'
# funes's MCP server names funes and this agent in its Hub requests: hf-hub appends
# HF_HUB_USER_AGENT_ORIGIN to its User-Agent. The registration is static, so the agent's version,
# which the hooks add, is left out.
$McpEnv = 'HF_HUB_USER_AGENT_ORIGIN=funes; agent/agy'
$Utf8 = [System.Text.UTF8Encoding]::new($false)

. (Join-Path $PluginDir 'convert.ps1')
. (Join-Path $PluginDir 'scripts\common.ps1')
$DataDir = Get-AgyData

function Exit-Usage {
    [Console]::Error.WriteLine('usage: setup.ps1 add [MEMORY] | setup.ps1 remove')
    exit 2
}

function Test-Agy { $null -ne (Get-Command agy -ErrorAction SilentlyContinue) }

function Invoke-Agy([string[]]$arguments) {
    $ErrorActionPreference = 'Continue'
    & agy @arguments | Out-Host
    return $LASTEXITCODE
}

function Test-AgyPlugin {
    $ErrorActionPreference = 'Continue'
    & agy plugin --help *> $null
    return ($LASTEXITCODE -eq 0)
}

# The directory funes drains for this agent. funes hands us its home and our id. The hook sees
# neither, so the resolved path is written beside it.
function Get-AgySpool {
    $root = $env:FUNES_HOME
    if (-not $root) { $root = Join-Path (Get-FunesHome) '.funes' }
    $id = $env:FUNES_AGENT_ID
    if (-not $id) { $id = 'agy' }
    return "$root/spool/$id"
}

function Remove-AgyPath([string]$path) {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
}

# What the local memory holds, as `<session id> <stamp of its last indexed turn>` lines, from the
# `funes sessions` listing, a page at a time. A funes that lists no span (before 1.9.0), or none to
# ask, gives none.
function Get-AgyIndexed {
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

# A transcript's last turn as `<session id> <stamp>`, converted from its last lines: a turn is made
# from its own line, and agy writes a line per step.
function Get-AgyLastTurn([string]$src) {
    try { $lines = (Read-FunesText $src).TrimEnd([char]10).Split([char]10) } catch { return '' }
    $sample = [string]::Join("`n", @($lines | Select-Object -Last 32))
    $turns = ConvertFrom-AgyTranscript $sample (Get-AgySession $src) '' 'agy'
    if (-not $turns.Count) { return '' }
    $last = ConvertFrom-FunesJson ($turns[$turns.Count - 1])
    return "$($last['session_id']) $($last['ts'])"
}

# Whether a session the rows file `$old` lists is missing from the rows `$new`: one the memory held
# at the last walk and holds no more.
function Test-AgyLost([string]$old, $new) {
    $held = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($row in $new) { [void]$held.Add($row.Split(' ')[0]) }
    foreach ($row in [IO.File]::ReadAllLines($old)) {
        if ($row -and -not $held.Contains($row.Split(' ')[0])) { return $true }
    }
    return $false
}

# Convert the transcripts agy has already written, so recall reaches them before the next turn, and
# keep the memory's rows in the plugin's data directory, for the next run to tell what the memory
# lost. A re-run reads only the transcripts newer than the `converted` mark, and skips one whose
# last turn the memory holds. It reads them all when there is no mark yet, or when the memory lost
# a session the last rows listed (a memory rebuilt since). A session takes the working directory
# its hooks were handed, when they ran for it.
function Invoke-AgySeed([string]$spool) {
    $brains = Get-AgyBrains
    if (-not $brains.Count) { return }
    $rows = Join-Path $DataDir 'indexed'
    $stamp = "$FunesMark.$PID"
    [void][IO.Directory]::CreateDirectory($DataDir)
    try {
        $held = Get-AgyIndexed
        [IO.File]::WriteAllText("$rows.new", $(if ($held.Count) { [string]::Join("`n", $held) + "`n" } else { '' }), $Utf8)
        New-FunesStamp $stamp
        $since = $null
        if ([IO.File]::Exists($FunesMark) -and [IO.File]::Exists($rows) -and -not (Test-AgyLost $rows $held)) {
            $since = [IO.File]::GetLastWriteTimeUtc($FunesMark)
        }
        $transcripts = Get-AgyTranscripts $brains $since
        if ([IO.File]::Exists($rows)) { [IO.File]::Delete($rows) }
        [IO.File]::Move("$rows.new", $rows)
        $indexed = [System.Collections.Generic.HashSet[string]]::new([string[]]$held, [StringComparer]::Ordinal)
        foreach ($src in $transcripts) {
            if ($indexed.Count -and $indexed.Contains((Get-AgyLastTurn $src))) { continue }
            $sid = Get-AgySession $src
            try {
                Convert-AgyTranscript $src "$spool/$sid.funes.jsonl" $sid (Get-AgyCwd $DataDir $sid)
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
function Set-AgyHooks([string]$memory) {
    if ($memory) {
        Copy-Item -LiteralPath (Join-Path $Here 'hooks-remote.windows.json') -Destination (Join-Path $PluginDir 'hooks.json') -Force
        Set-FunesRecord 'memory' $memory
    } else {
        Copy-Item -LiteralPath (Join-Path $Here 'hooks-local.windows.json') -Destination (Join-Path $PluginDir 'hooks.json') -Force
        Remove-AgyPath (Join-Path $FunesRecords 'memory')
    }
}

# An argument as PowerShell reads it back, for a command printed to paste there: quoted when it
# holds anything but the characters a path or a memory name is made of.
function Format-FunesArgument([string]$a) {
    if ($a -match '^[\w.:/\\=+-]+$') { return $a }
    return "'" + $a.Replace("'", "''") + "'"
}

function Write-AgyManualAdd([string]$memory) {
    Write-Output "  agy plugin install $(Format-FunesArgument $PluginDir)"
    $register = "  agy mcp add --env $(Format-FunesArgument $McpEnv) funes -- $(Format-FunesArgument $Funes) mcp"
    if ($memory) { $register += " $(Format-FunesArgument $memory)" }
    Write-Output $register
}

# Refuse before touching anything rather than convert transcripts into turns funes would refuse. A
# funes that reports no version is let through.
function Assert-AgyFunes {
    $exe = Find-Funes $Funes
    if (-not $exe) { return }
    try { $run = Invoke-FunesProcess $exe @('--version') } catch { return }
    if ($run.Out -notmatch '[0-9]+(\.[0-9]+)+') { return }
    $found = $Matches[0]
    $parts = @($found.Split('.') + @('0', '0') | Select-Object -First 3)
    if ([version]($parts -join '.') -lt $MinFunes) {
        [Console]::Error.WriteLine("funes $found is too old for this integration: its turns need funes $MinFunes or newer. Run ``funes update``, then ``funes add agy`` again.")
        exit 1
    }
}

function Add-Agy([string]$memory) {
    Assert-AgyFunes
    Set-AgyHooks $memory

    $spool = Get-AgySpool
    [void][IO.Directory]::CreateDirectory($spool)
    Set-FunesRecord 'spool' $spool
    Set-FunesRecord 'funes-bin' $Funes
    Invoke-AgySeed $spool

    if (-not (Test-Agy)) {
        Write-Output "the funes plugin is ready at $PluginDir"
        Write-Output '`agy` is not on PATH. Once it is, run:'
        Write-AgyManualAdd $memory
        return
    }

    # agy runs the plugin from a copy, which an install of an installed plugin replaces whole, so a
    # re-run takes refreshed hooks. `mcp add` overwrites an existing registration, so a re-run may
    # change the memory.
    if ((Invoke-Agy @('plugin', 'install', $PluginDir)) -ne 0) {
        if (-not (Test-AgyPlugin)) {
            [Console]::Error.WriteLine("``agy plugin`` is not available: upgrade the Antigravity CLI (funes's hooks ride in a plugin), then run ``funes add agy`` again.")
        } else {
            [Console]::Error.WriteLine("``agy plugin install`` failed: if the Antigravity app, IDE, or editor extensions are open, close them (their watcher locks ~\.gemini\config\plugins on Windows), then run ``funes add agy`` again.")
        }
        exit 1
    }
    $register = @('mcp', 'add', '--env', $McpEnv, 'funes', '--', $Funes, 'mcp')
    if ($memory) { $register += $memory }
    $rc = Invoke-Agy $register
    if ($rc -ne 0) { exit $rc }
    if ($memory) {
        Write-Output "installed funes into Antigravity: recall, per-turn indexing, and publishing to $memory."
    } else {
        Write-Output 'installed funes into Antigravity: recall and per-turn indexing, local only.'
    }
}

# Run one `agy` removal. A registration agy has already forgotten is a success. Any other failure
# keeps its diagnostics rather than claiming a partial uninstall worked. Out-String would wrap the
# output at the console's width, splitting the message looked for.
function Remove-AgyRegistration([string]$absent, [string[]]$arguments) {
    $ErrorActionPreference = 'Continue'
    $out = (& agy @arguments 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE -ne 0 -and -not $out.Contains($absent)) {
        [Console]::Error.WriteLine($out.TrimEnd())
        exit 1
    }
}

function Remove-Agy {
    # The spool holds converted copies of Antigravity's own transcripts, so dropping it loses
    # nothing a re-add cannot rebuild, and leaving it would have funes keep indexing an agent it no
    # longer serves. The data directory holds the hooks' log, the mark of their sweeps and the
    # working directories they were handed; uninstalling the plugin leaves it behind, along with any
    # `plugin_data\funes` directory another Antigravity surface created before running a hook.
    Remove-AgyPath (Get-AgySpool)
    foreach ($dir in (Get-AgyDataDirs)) { Remove-AgyPath $dir }
    Remove-AgyPath (Join-Path $FunesRecords 'spool')
    Remove-AgyPath (Join-Path $FunesRecords 'funes-bin')

    if (-not (Test-Agy)) {
        Write-Output '`agy` is not on PATH: the plugin files were removed. Once it is, remove the registrations manually:'
        Write-Output '  agy mcp remove funes'
        Write-Output "  agy plugin uninstall $PluginName"
        return
    }

    Remove-AgyRegistration 'MCP server "funes" not found' @('mcp', 'remove', 'funes')
    # An uninstall of a plugin agy does not hold is a success too.
    $rc = Invoke-Agy @('plugin', 'uninstall', $PluginName)
    if ($rc -ne 0) { exit $rc }
    Write-Output 'removed funes from Antigravity: recall registration, plugin, hooks, and skill.'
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
            Add-Agy $memory
        }
        'remove' {
            if ($args.Count -ne 1) { Exit-Usage }
            Remove-Agy
        }
        default { Exit-Usage }
    }
} finally {
    if ($consoleEncoding) { try { [Console]::OutputEncoding = $consoleEncoding } catch {} }
}
exit 0
