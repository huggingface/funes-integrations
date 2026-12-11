# `setup.ps1 add` installs the plugin carrying the skill and the hooks, leaves the memory in a file
# beside its script, and registers the MCP server with agy. `setup.ps1 remove` takes them back. Run
# as funes runs it: by Windows PowerShell, from the bundle's place in the registry, with the
# contract's environment, against an `agy` that only records what it is asked.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File agy/test/setup.ps1

$ErrorActionPreference = 'Stop'
$Here = $PSScriptRoot
$Bundle = Split-Path -Parent $Here
. (Join-Path $Here 'fake.ps1')
. (Join-Path $Bundle 'agy-plugin\convert.ps1')

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('funes-agy-setup.' + [IO.Path]::GetRandomFileName())
$utf8 = [System.Text.UTF8Encoding]::new($false)

function Fail([string]$message) {
    [Console]::Error.WriteLine("agy setup: $message")
    exit 1
}

function Write-Text([string]$path, [string]$text) { [IO.File]::WriteAllText($path, $text, $utf8) }
function Read-Text([string]$path) { [IO.File]::ReadAllText($path) }
function Test-File([string]$path) { [IO.File]::Exists($path) }
function Set-Stamp([string]$path, [string]$when) { [IO.File]::SetLastWriteTimeUtc($path, [DateTime]::Parse($when, [Globalization.CultureInfo]::InvariantCulture).ToUniversalTime()) }

try {
    # A home whose name holds a space, as many a Windows profile's does.
    $userHome = Join-Path $tmp 'home dir'
    $bin = Join-Path $tmp 'bin'
    [void][IO.Directory]::CreateDirectory((Join-Path $userHome '.funes\agents'))
    # A profile's own AppData\Local, where Windows PowerShell keeps its module cache: without one,
    # it writes the cache into the directory it runs in.
    [void][IO.Directory]::CreateDirectory((Join-Path $userHome 'AppData\Local'))
    New-FunesFake $bin @('agy')
    $env:USERPROFILE = $userHome
    $env:PATH = Get-FunesTestPath $bin
    $log = Join-Path $tmp 'cli.log'
    $env:FUNES_TEST_CLI_LOG = $log
    # The contract's environment, its paths spelled with `/` as funes hands them.
    $env:FUNES_BIN = 'funes'
    $env:FUNES_HOME = "$userHome\.funes".Replace('\', '/')
    $env:FUNES_AGENT_ID = 'agy'
    Remove-Item Env:FUNES_TEST_PAGES -ErrorAction SilentlyContinue
    Remove-Item Env:PLUGIN_DATA -ErrorAction SilentlyContinue

    $installed = Join-Path $userHome '.funes\agents\agy'
    Copy-Item -LiteralPath $Bundle -Destination $installed -Recurse
    $setup = Join-Path $installed 'setup.ps1'
    $plugin = Join-Path $installed 'agy-plugin'
    $hooks = Join-Path $plugin 'hooks.json'
    $agyDir = Join-Path $userHome '.gemini\antigravity-cli'
    $data = Join-Path $agyDir 'plugin_data\funes'
    $spool = "$($env:FUNES_HOME)/spool/agy"

    # A conversation agy already had, for the seed to find: the converter's fixture after 40 steps,
    # so the transcript runs longer than the lines the seed reads to find its last turn.
    $logs = Join-Path $agyDir 'brain\conv-seed\.system_generated\logs'
    [void][IO.Directory]::CreateDirectory($logs)
    $padding = @(0..39 | ForEach-Object { '{"step_index":' + $_ + ',"source":"SYSTEM","type":"ERROR_MESSAGE","status":"DONE","error":"API error (attempt ' + ($_ + 1) + ')","created_at":"2026-12-02T10:40:00Z"}' })
    $steps = @([IO.File]::ReadAllLines((Join-Path $Bundle 'agy-plugin\test\session.jsonl')) | ForEach-Object {
            $step = ConvertFrom-FunesJson $_
            $step['step_index'] = $step['step_index'] + 40
            ConvertTo-FunesJson $step
        })
    $transcript = Join-Path $logs 'transcript_full.jsonl'
    Write-Text $transcript ([string]::Join("`n", $padding + $steps) + "`n")
    # Its compact copy, which agy keeps beside it: the walk reads the full one.
    Write-Text (Join-Path $logs 'transcript.jsonl') ($padding[0] + "`n")
    # The working directory a hook of an earlier install was handed for it.
    [void][IO.Directory]::CreateDirectory((Join-Path $data 'cwds'))
    Write-Text (Join-Path $data 'cwds\conv-seed') "C:\work\app`n"
    # A mark a hook published before the add ran, with no rows of a walk beside it: no mark is
    # trusted until a walk has read every transcript.
    Write-Text (Join-Path $data 'converted') ''

    function Invoke-Setup([string[]]$arguments) {
        $run = Invoke-FunesTestScript $setup $arguments
        if ($run.Code -ne 0) { Fail "setup.ps1 $arguments exited $($run.Code):`n$($run.Out)" }
        return $run.Out
    }

    # The hooks, as agy reads them: each event's command for it.
    function Get-Hook([string]$hookEvent) {
        $all = $script:FunesJson.DeserializeObject((Read-Text $hooks))['funes']
        if (-not $all.ContainsKey($hookEvent)) { return '' }
        return $all[$hookEvent][0]['command']
    }

    # A funes older than the turns the converter writes refuses every one of them, so add stops
    # before it touches anything. From 1.15.0 on, a build from source included, it goes ahead, as
    # every add below that finds a funes shows.
    New-FunesFake $bin @('funes')
    $env:FUNES_TEST_VERSION = '1.14.0'
    $run = Invoke-FunesTestScript $setup @('add', 'acme/kb')
    if ($run.Code -eq 0) { Fail 'add went ahead under funes 1.14.0' }
    if (-not $run.Out.Contains('funes 1.14.0 is too old')) { Fail "add did not say why it stopped: $($run.Out)" }
    if ((Test-File $log) -or [IO.Directory]::Exists("$($env:FUNES_HOME)/spool")) { Fail 'add touched something under funes 1.14.0' }
    Remove-Item -LiteralPath (Join-Path $bin 'funes.exe')
    $env:FUNES_TEST_VERSION = '1.15.0+dev'

    $out = Invoke-Setup @('add', 'acme/kb')
    if (-not $out.Contains('installed funes into Antigravity')) { Fail "add did not report: $out" }
    if (-not (Test-File (Join-Path $plugin 'plugin.json'))) { Fail 'no plugin manifest' }
    if (-not (Read-Text (Join-Path $plugin 'skills\funes\SKILL.md')).Contains('name: funes')) { Fail 'no skill in the plugin' }
    # agy runs a hook through cmd in the plugin's directory: Windows PowerShell runs the plugin's
    # own script per turn, and the same script publishes when a session starts.
    $run = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File scripts\funes-index.ps1'
    foreach ($case in @(@('Stop', $run), @('SessionStart', "$run --publish"))) {
        if ((Get-Hook $case[0]) -cne $case[1]) { Fail "$($case[0]): $(Read-Text $hooks)" }
    }
    if ((Read-Text $hooks).Contains('acme/kb')) { Fail 'the memory is in the hook command' }
    if ((Read-Text (Join-Path $plugin 'scripts\memory')) -cne "acme/kb`n") { Fail 'no memory file' }
    if ((Read-Text (Join-Path $plugin 'scripts\spool')) -cne "$spool`n") { Fail 'the spool is not recorded' }
    # The funes funes handed, for the hooks to run too.
    if ((Read-Text (Join-Path $plugin 'scripts\funes-bin')) -cne "funes`n") { Fail 'the funes to run is not recorded' }
    $listed = @(Get-ChildItem -LiteralPath $spool | ForEach-Object { $_.Name }) -join ' '
    if ($listed -cne 'conv-seed.funes.jsonl') { Fail "the history was seeded as: $listed" }
    $seeded = "$spool/conv-seed.funes.jsonl"
    $turns = [IO.File]::ReadAllLines($seeded)
    if ($turns.Count -ne 54) { Fail "the seed read the compact copy: $($turns.Count) turns" }
    $cwds = @($turns | ForEach-Object { $script:FunesJson.DeserializeObject($_)['cwd'] } | Sort-Object -Unique)
    if ($cwds.Count -ne 1 -or $cwds[0] -cne 'C:\work\app') { Fail "the seed lost the session's working directory: $cwds" }
    $mark = Join-Path $data 'converted'
    if (-not (Test-File $mark)) { Fail 'the walk left no mark' }
    # agy runs a copy of the plugin, which a reinstall replaces, so the walk leaves nothing in the
    # plugin beyond what the hooks read.
    $listed = @(Get-ChildItem -LiteralPath (Join-Path $plugin 'scripts') | ForEach-Object { $_.Name } | Sort-Object) -join ' '
    if ($listed -cne 'common.ps1 common.sh funes-bin funes-index.ps1 funes-index.sh memory spool') { Fail "the walk wrote beside the scripts: $listed" }
    $expected = "plugin install $plugin`nmcp add --env HF_HUB_USER_AGENT_ORIGIN=funes; agent/agy funes -- funes mcp acme/kb`n"
    if ((Read-Text $log) -cne $expected) { Fail "agy was asked:`n$(Read-Text $log)" }

    # A re-run reads the transcripts written since the mark alone, and converts each unless its last
    # turn is one the local memory holds. With no `funes` to ask, as above, everything was
    # converted.
    New-FunesFake $bin @('funes')
    $pages = Join-Path $tmp 'pages'
    [void][IO.Directory]::CreateDirectory($pages)
    $env:FUNES_TEST_PAGES = $pages
    $first = $script:FunesJson.DeserializeObject($turns[0])['ts']
    $last = $script:FunesJson.DeserializeObject($turns[-1])['ts']
    $arrow = [string][char]0x2192
    $dash = [string][char]0x2014
    # The listing, most recent first: another session, then, on the page the first one's trailer
    # names, the seeded one's, ending on $until.
    function Set-Listing([string]$until) {
        Write-Text (Join-Path $pages '0') ("[2026-10-01T09:00:00Z $arrow 2026-10-01T09:30:00Z] agy /Users/me/other 4 turns other`n" +
            "  another ask`n---`n1 of 2 sessions $dash 1 older: continue with --offset 1, or narrow with --repo/--since/--until`n")
        Write-Text (Join-Path $pages '1') ("[$first $arrow $until] agy huggingface/funes-integrations 54 turns conv-seed`n" +
            "  I would like to add a funes integration bundle for agy`n---`n1 of 2 sessions $dash the oldest match reached`n")
    }
    $older = "$spool/conv-older.funes.jsonl"
    # The mark from a walk a while ago: the seeded transcript was written since, and a copy of it no
    # listing names before.
    function Set-MarkAged { Set-Stamp $mark '2026-01-01T00:00:00Z' }
    $olderLogs = Join-Path $agyDir 'brain\conv-older\.system_generated\logs'
    [void][IO.Directory]::CreateDirectory($olderLogs)
    Copy-Item -LiteralPath $transcript -Destination (Join-Path $olderLogs 'transcript_full.jsonl')
    Set-Stamp (Join-Path $olderLogs 'transcript_full.jsonl') '2025-12-31T00:00:00Z'
    [IO.File]::SetLastWriteTimeUtc($transcript, [DateTime]::UtcNow)
    Remove-Item -LiteralPath $seeded
    Set-Listing $last
    Set-MarkAged
    [void](Invoke-Setup @('add', 'acme/kb'))
    if (Test-File $older) { Fail 'a transcript older than the mark was read' }
    if (Test-File $seeded) { Fail 'a transcript whose last turn is indexed was converted again' }
    # The rows stay in the data directory, for the next walk.
    $rows = Read-Text (Join-Path $data 'indexed')
    if ($rows -cne "other 2026-10-01T09:30:00Z`nconv-seed $last`n") { Fail "the memory's rows were not kept: $rows" }
    Set-Listing $first
    Set-MarkAged
    [void](Invoke-Setup @('add', 'acme/kb'))
    if (-not (Test-File $seeded)) { Fail 'a transcript that grew since its last indexed turn was not converted' }

    # A session the memory held at the last run and holds no more, as after a rebuild: every
    # transcript is read, the mark notwithstanding.
    Write-Text (Join-Path $pages '0') ("[2026-10-01T09:00:00Z $arrow 2026-10-01T09:30:00Z] agy /Users/me/other 4 turns other`n" +
        "  another ask`n---`n1 sessions`n")
    Set-MarkAged
    [void](Invoke-Setup @('add', 'acme/kb'))
    if (-not (Test-File $older)) { Fail 'a session gone from the memory left the transcripts older than the mark unread' }

    # A conversion that fails leaves the mark where it was, and no stamp behind. Held open with no
    # sharing, the transcript cannot be read.
    $unreadableLogs = Join-Path $agyDir 'brain\conv-unreadable\.system_generated\logs'
    [void][IO.Directory]::CreateDirectory($unreadableLogs)
    $unreadable = Join-Path $unreadableLogs 'transcript_full.jsonl'
    Write-Text $unreadable "{}`n"
    Set-Listing $last
    Set-MarkAged
    $lock = [IO.File]::Open($unreadable, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try { [void](Invoke-Setup @('add', 'acme/kb')) } finally { $lock.Dispose() }
    if ([IO.File]::GetLastWriteTimeUtc($mark) -gt [DateTime]::Parse('2026-01-02T00:00:00Z').ToUniversalTime()) { Fail 'a failed conversion moved the mark' }
    # Matched by -like: Windows' own filter takes `converted.*` to match `converted` too.
    if (@(Get-ChildItem -LiteralPath $data | Where-Object { $_.Name -like 'converted.*' }).Count) { Fail 'the walk left its stamp behind' }
    Remove-Item -LiteralPath (Join-Path $agyDir 'brain\conv-unreadable') -Recurse

    # Re-run to bind the local memory: the file goes, and so does the publishing hook. With a funes
    # pinned, the hooks and recall run that one. Conversations written in the desktop app
    # (`antigravity`) and IDE (`antigravity-ide`) are seeded alongside the CLI's.
    $fixtureText = Read-Text (Join-Path $Bundle 'agy-plugin\test\session.jsonl')
    foreach ($pair in @(@('antigravity', 'conv-app'), @('antigravity-ide', 'conv-ide'))) {
        $surfaceLogs = [IO.Path]::Combine($userHome, '.gemini', $pair[0], 'brain', $pair[1], '.system_generated', 'logs')
        [void][IO.Directory]::CreateDirectory($surfaceLogs)
        Write-Text (Join-Path $surfaceLogs 'transcript_full.jsonl') $fixtureText
    }
    Set-MarkAged
    $pinned = Join-Path $tmp 'pinned dir\funes.exe'
    $env:FUNES_BIN = $pinned
    Write-Text $log ''
    [void](Invoke-Setup @('add'))
    $env:FUNES_BIN = 'funes'
    if (-not (Test-File "$spool/conv-app.funes.jsonl")) { Fail "the desktop app's transcript was not seeded" }
    if (-not (Test-File "$spool/conv-ide.funes.jsonl")) { Fail "the IDE's transcript was not seeded" }
    if ((Read-Text (Join-Path $plugin 'scripts\funes-bin')) -cne "$pinned`n") { Fail 'the pinned funes is not recorded for the hooks' }
    if (-not (Read-Text $log).Contains("-- $pinned mcp`n")) { Fail "recall is not registered with the pinned funes:`n$(Read-Text $log)" }
    if (Test-File (Join-Path $plugin 'scripts\memory')) { Fail 'the memory file was left stale' }
    if (Get-Hook 'SessionStart') { Fail 'a local install publishes' }

    # Remove: the registrations, the spool, every surface's `plugin_data\funes` directory, and never
    # the memory.
    [void][IO.Directory]::CreateDirectory((Join-Path $userHome '.funes\memory\chunks.lance'))
    Write-Text (Join-Path $userHome '.funes\memory\chunks.lance\keep') 'memory'
    $appData = Join-Path $userHome '.gemini\antigravity\plugin_data\funes'
    $ideData = Join-Path $userHome '.gemini\antigravity-ide\plugin_data\funes'
    [void][IO.Directory]::CreateDirectory($appData)
    [void][IO.Directory]::CreateDirectory($ideData)
    Write-Text (Join-Path $appData 'keep') 'app'
    Write-Text (Join-Path $ideData 'keep') 'ide'
    Write-Text $log ''
    # Run where PLUGIN_DATA names another plugin's data directory, as agy names it to that plugin's
    # hooks: that directory is not funes's to remove.
    $other = Join-Path $tmp 'other plugin data'
    [void][IO.Directory]::CreateDirectory($other)
    Write-Text (Join-Path $other 'keep') 'theirs'
    $env:PLUGIN_DATA = $other
    try { [void](Invoke-Setup @('remove')) } finally { Remove-Item Env:PLUGIN_DATA }
    if (-not (Test-File (Join-Path $other 'keep'))) { Fail "another plugin's data directory was removed" }
    if (Test-Path -LiteralPath $spool) { Fail 'the spool stays' }
    if (Test-Path -LiteralPath $data) { Fail "the CLI plugin data directory stays" }
    if (Test-Path -LiteralPath $appData) { Fail "the desktop app's plugin data directory stays" }
    if (Test-Path -LiteralPath $ideData) { Fail "the IDE's plugin data directory stays" }
    if (Test-File (Join-Path $plugin 'scripts\spool')) { Fail 'the spool record stays' }
    if (Test-File (Join-Path $plugin 'scripts\funes-bin')) { Fail 'the record of the funes to run stays' }
    if ((Read-Text (Join-Path $userHome '.funes\memory\chunks.lance\keep')) -cne 'memory') { Fail 'the memory was touched' }
    $expected = "mcp remove funes`nplugin uninstall funes`n"
    if ((Read-Text $log) -cne $expected) { Fail "agy was asked:`n$(Read-Text $log)" }
    # Already absent remains a successful no-op.
    [void](Invoke-Setup @('remove'))

    # An `agy` too old for `agy plugin` asks for an upgrade; a failed `agy plugin install` on a
    # current `agy` keeps `agy`'s error and hints at the Windows watcher lock instead. Neither
    # registers recall half-way.
    Write-Text "$log.no-plugin" ''
    Write-Text $log ''
    $run = Invoke-FunesTestScript $setup @('add')
    Remove-Item -LiteralPath "$log.no-plugin"
    if ($run.Code -eq 0 -or -not $run.Out.Contains('upgrade the Antigravity CLI')) {
        Fail "an agy without plugins did not ask for an upgrade:`n$($run.Out)"
    }
    if ((Read-Text $log).Contains('mcp add')) { Fail 'recall was registered after plugin install failed' }

    Write-Text "$log.fail-install" ''
    Write-Text $log ''
    $run = Invoke-FunesTestScript $setup @('add')
    Remove-Item -LiteralPath "$log.fail-install"
    if ($run.Code -eq 0 -or $run.Out.Contains('upgrade the Antigravity CLI') -or -not $run.Out.Contains('editor extensions')) {
        Fail "a locked plugin install misdiagnosed the failure:`n$($run.Out)"
    }
    if ((Read-Text $log).Contains('mcp add')) { Fail 'recall was registered after a locked plugin install' }
    [void](Invoke-Setup @('remove'))

    # With no `agy` on PATH, the commands that register it are spelled out, each argument as
    # PowerShell reads it back: the home holds a space. What is funes's own still goes at removal.
    $env:PATH = Get-FunesTestPath ''
    $out = Invoke-Setup @('add', 'acme/kb')
    foreach ($line in "  agy plugin install '$plugin'", "  agy mcp add --env 'HF_HUB_USER_AGENT_ORIGIN=funes; agent/agy' funes -- funes mcp acme/kb") {
        if (-not $out.Contains($line)) { Fail "the manual step is not spelled for PowerShell, wanted:`n$line`ngot:`n$out" }
    }
    $out = Invoke-Setup @('remove')
    if (-not $out.Contains('remove the registrations manually')) { Fail "no manual steps: $out" }
    if (Test-Path -LiteralPath $spool) { Fail 'the spool stays without agy' }
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output 'agy setup: ok'
