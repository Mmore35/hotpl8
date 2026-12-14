# Watch a candidate's compiled reader over simulated time beside its baseline's, and judge
# the scenario the agent wrote from the PR's claim. Offline, fictional state, no accounts.
# live_preview.py puts the candidate's reader at its release path under the source, as for
# the live preview, and finds the baseline release. Nothing but the two readers is started,
# and, for a scenario with `ticks`, each side's own collector in the lab: observe-ticks.ps1.
# The scenario format, the verdict rule and the exit codes are docs/observe-scenarios.md.
# Exit: 0 PASS, 10 FAIL, 1 the observation could not be made (an invalid scenario).
param([Parameter(Mandatory=$true)][string]$Candidate,
      [Parameter(Mandatory=$true)][string]$Baseline,
      [Parameter(Mandatory=$true)][string]$Scenario,
      [Parameter(Mandatory=$true)][string]$Report,
      [string]$CandidateSha = '',
      [string]$BaselineSha = '',
      [int]$Pr = 0)
$ErrorActionPreference = 'Stop'
# PowerShell names are not case-sensitive: $Report is the folder; the report itself is $summary.
$candidateRoot = [IO.Path]::GetFullPath($Candidate)
$baselineRoot = [IO.Path]::GetFullPath($Baseline)
$reportRoot = [IO.Path]::GetFullPath($Report)
# The fixture is the candidate's: a PR that changes the fixture changes both sides' input.
. (Join-Path $candidateRoot 'src/common.ps1')
. (Join-Path $candidateRoot 'tests/fixtures/screenshots.ps1')
# The tick runner is this release's, not the candidate's: it is what keeps the collector in the lab.
. (Join-Path $PSScriptRoot 'observe-ticks.ps1')

$utf8 = New-Object Text.UTF8Encoding($false)
function Write-ObserveFile([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}
function Stop-ObserveInvalid([string]$Message) {
    [Console]::Error.WriteLine('Invalid observe scenario: ' + $Message)
    exit 1
}
function Get-ObserveSpan([string]$Text) {
    # +5h, -20h, 90m, 1.5d, 0
    if ($Text -match '^\s*([+-]?)\s*(\d+(?:\.\d+)?)\s*([smhd]?)\s*$') {
        $value = [double]$Matches[2]
        if ($Matches[1] -eq '-') { $value = -$value }
        switch ($Matches[3]) {
            's' { return [timespan]::FromSeconds($value) }
            'm' { return [timespan]::FromMinutes($value) }
            'd' { return [timespan]::FromDays($value) }
            default { return [timespan]::FromHours($value) }
        }
    }
    Stop-ObserveInvalid ('not a time offset: ' + $Text)
}
# "@now-20h" is an ISO time, "@epoch+2h" Unix seconds, both against the fixture's own clock.
# $Now is the fixture's [datetimeoffset]; untyped, as PowerShell 7 will not leave a typed one out.
function Resolve-ObserveValue($Value, $Now) {
    if ($Value -is [string]) {
        if ($Value -match '^@now(.*)$') { return $Now.Add($(if ($Matches[1]) { Get-ObserveSpan $Matches[1] } else { [timespan]::Zero })).ToString('o') }
        if ($Value -match '^@epoch(.*)$') { return $Now.Add($(if ($Matches[1]) { Get-ObserveSpan $Matches[1] } else { [timespan]::Zero })).ToUnixTimeSeconds() }
        return $Value
    }
    if ($Value -is [array]) { return ,@($Value | ForEach-Object { Resolve-ObserveValue $_ $Now }) }
    if ($Value -is [Management.Automation.PSCustomObject]) {
        $copy = [ordered]@{}
        foreach ($property in $Value.PSObject.Properties) { $copy[$property.Name] = Resolve-ObserveValue $property.Value $Now }
        return [pscustomobject]$copy
    }
    return $Value
}
function Get-ObserveMember($Node, [string]$Key) {
    if ($Node -is [Collections.IDictionary]) { return $Node[$Key] }
    if ($Node -is [array]) { return $Node[[int]$Key] }
    $property = $Node.PSObject.Properties[$Key]
    if ($property) { return $property.Value }
    return $null
}
function Set-ObserveMember($Node, [string]$Key, $Value, [bool]$Remove) {
    if ($Node -is [Collections.IDictionary]) { if ($Remove) { $Node.Remove($Key) } else { $Node[$Key] = $Value }; return }
    if ($Node -is [array]) {
        if ($Remove -or $Key -notmatch '^\d+$' -or [int]$Key -ge $Node.Count) { Stop-ObserveInvalid ('an array element is set by an existing index: ' + $Key) }
        $Node[[int]$Key] = $Value; return
    }
    if ($Remove) { $Node.PSObject.Properties.Remove($Key) } else { $Node | Add-Member -Force -NotePropertyName $Key -NotePropertyValue $Value }
}
# A dotted path into the JSON text a reader answered: slots.0.status
function Get-ObserveJson([string]$Text, [string]$Path) {
    try { $node = $Text | ConvertFrom-Json } catch { return '(not JSON)' }
    foreach ($key in $Path.Split('.')) {
        if ($null -eq $node) { return '(missing)' }
        if ($node -is [array]) {
            if ($key -notmatch '^\d+$' -or [int]$key -ge $node.Count) { return '(missing)' }
            $node = $node[[int]$key]
        } else {
            $property = $node.PSObject.Properties[$key]
            if (-not $property) { return '(missing)' }
            $node = $property.Value
        }
    }
    if ($null -eq $node) { return 'null' }
    if ($node -is [bool]) { return $node.ToString().ToLowerInvariant() }
    if ($node -is [string] -or $node -is [ValueType]) { return [string]$node }
    return ($node | ConvertTo-Json -Depth 20 -Compress)
}

# --- The scenario -------------------------------------------------------------------------
try { $plan = [IO.File]::ReadAllText([IO.Path]::GetFullPath($Scenario)) | ConvertFrom-Json } catch { Stop-ObserveInvalid 'it is not JSON' }
if (-not ($plan.claim -is [string]) -or -not $plan.claim.Trim()) { Stop-ObserveInvalid 'claim: say in one line what the PR changes' }
$change = if ($plan.change) { [string]$plan.change } else { 'visible' }
if ($change -notin @('visible', 'none')) { Stop-ObserveInvalid 'change is "visible" or "none"' }
if ($change -eq 'none' -and -not ([string]$plan.reason).Trim()) { Stop-ObserveInvalid 'a "change": "none" scenario says why in "reason"' }
# Filtered first: @($null).Count is 1, so a scenario with no checks would otherwise have one.
if ($change -eq 'visible' -and @($plan.checks | Where-Object { $_ }).Count -eq 0) { Stop-ObserveInvalid 'a visible change needs at least one check' }

# Every surface, on both sides, at every step. A capture the scenario adds is named by its id.
$captures = New-Object Collections.Generic.List[object]
foreach ($size in '100x26', '80x24', '60x40') {
    foreach ($mode in 'plain', 'ansi') { $captures.Add([pscustomobject]@{ id = "watch-$size-$mode"; surface = 'watch'; size = $size; mode = $mode; at = 0; frozen = $false; offset = 0 }) }
}
foreach ($at in 0.5, 1.25) { $captures.Add([pscustomobject]@{ id = "watch-100x26-plain-at$at"; surface = 'watch'; size = '100x26'; mode = 'plain'; at = $at; frozen = $false; offset = 0 }) }
$captures.Add([pscustomobject]@{ id = 'watch-100x26-plain-frozen'; surface = 'watch'; size = '100x26'; mode = 'plain'; at = 0; frozen = $true; offset = 0 })
$captures.Add([pscustomobject]@{ id = 'watch-60x40-plain-frozen-offset3'; surface = 'watch'; size = '60x40'; mode = 'plain'; at = 0; frozen = $true; offset = 3 })
foreach ($surface in 'status', 'status-json', 'explain', 'tray') { $captures.Add([pscustomobject]@{ id = $surface; surface = $surface }) }
foreach ($extra in @($plan.captures | Where-Object { $_ })) {
    if (-not ([string]$extra.id -match '^[A-Za-z0-9_.-]+$') -or ($captures | Where-Object { $_.id -eq $extra.id })) { Stop-ObserveInvalid ('capture id missing or repeated: ' + $extra.id) }
    if ($extra.surface -notin @('watch', 'nyan', 'status', 'status-json', 'explain', 'tray')) { Stop-ObserveInvalid ('unknown surface: ' + $extra.surface) }
    if ($extra.surface -in @('watch', 'nyan') -and -not ([string]$extra.size -match '^\d+x\d+$')) { Stop-ObserveInvalid ('a dashboard capture has a size such as 100x26: ' + $extra.id) }
    $captures.Add([pscustomobject]@{ id = [string]$extra.id; surface = [string]$extra.surface; size = [string]$extra.size
        mode = $(if ($extra.mode -eq 'ansi') { 'ansi' } else { 'plain' }); at = $(if ($null -ne $extra.at) { [double]$extra.at } else { 0 })
        frozen = [bool]$extra.frozen; offset = $(if ($extra.offset) { [int]$extra.offset } else { 0 }) })
}

$fixtureCommand = Get-Command Get-Hotpl8ScreenshotFixture
$fixtureSwitches = @{ FixedClock = $true }
foreach ($name in 'Operations', 'TwoAccounts') {
    $wanted = $plan.fixture -and $plan.fixture.PSObject.Properties[$name.Substring(0,1).ToLowerInvariant() + $name.Substring(1)] -and [bool]$plan.fixture.($name.Substring(0,1).ToLowerInvariant() + $name.Substring(1))
    if ($wanted) {
        if (-not $fixtureCommand.Parameters.ContainsKey($name)) { Stop-ObserveInvalid ('this candidate''s fixture has no ' + $name) }
        $fixtureSwitches[$name] = $true
    }
}
$fixture = Get-Hotpl8ScreenshotFixture @fixtureSwitches
$fixtureNow = [datetimeoffset]$fixture.now
foreach ($patch in @($plan.patches | Where-Object { $_ })) {
    if ($patch.file -notin @('status', 'policy')) { Stop-ObserveInvalid 'a patch names its file: "status" or "policy"' }
    if (-not ([string]$patch.path)) { Stop-ObserveInvalid 'a patch names its path, such as slots.0.used5h' }
    $keys = ([string]$patch.path).Split('.')
    $node = $fixture.($patch.file)
    for ($i = 0; $i -lt $keys.Count - 1; $i++) {
        $node = Get-ObserveMember $node $keys[$i]
        if ($null -eq $node) { Stop-ObserveInvalid ('no such place in the fixture: ' + $patch.path) }
    }
    $remove = $patch.PSObject.Properties['remove'] -and [bool]$patch.remove
    Set-ObserveMember $node $keys[-1] $(if ($remove) { $null } else { Resolve-ObserveValue $patch.value $fixtureNow }) $remove
}
# Collector ticks: each side's own collector wakes `count` times, back to back, on the real
# clock, against a stub cswap that answers `list` with `cswap` and files seeded in the lab
# home, both sides at once; the steps are then drawn from what the ticks wrote, as offsets
# from when the ticks began.
$ticks = $null
if ($plan.PSObject.Properties['ticks']) {
    $t = $plan.ticks
    if (-not ($t -is [Management.Automation.PSCustomObject])) { Stop-ObserveInvalid 'ticks is an object with cswap, and optionally count, home and policy' }
    $count = if ($null -ne $t.count) { $t.count } else { 2 }
    if (-not ($count -is [int] -or $count -is [long]) -or $count -lt 1 -or $count -gt 5) { Stop-ObserveInvalid 'ticks.count is a whole number from 1 to 5' }
    if (-not ($t.cswap -is [Management.Automation.PSCustomObject])) { Stop-ObserveInvalid 'ticks.cswap is what cswap list --json answers: an object with accounts' }
    # The steps are drawn from what the ticks wrote, so a status patch would never reach one, and
    # ticks.policy replaces the fixture's policy whole: refuse what would only look applied.
    $patched = @($plan.patches | Where-Object { $_ })
    if (@($patched | Where-Object { $_.file -eq 'status' }).Count) { Stop-ObserveInvalid 'a scenario with ticks draws status from what the ticks wrote: set the cswap answer or a home file, not a status patch' }
    if ($t.PSObject.Properties['policy'] -and @($patched | Where-Object { $_.file -eq 'policy' }).Count) { Stop-ObserveInvalid 'ticks.policy replaces the policy whole: put the change in it, not in a policy patch' }
    $seeds = @()
    foreach ($seed in @($t.home | Where-Object { $_ })) {
        $path = [string]$seed.path
        if (-not $path -or [IO.Path]::IsPathRooted($path) -or $path -match '(^|[\\/])\.\.([\\/]|$)' -or $path -match ':') { Stop-ObserveInvalid ('a home file is a relative path inside the home: ' + $path) }
        $hasValue = [bool]$seed.PSObject.Properties['value']; $hasText = [bool]$seed.PSObject.Properties['text']
        if ($hasValue -eq $hasText) { Stop-ObserveInvalid ('a home file has a value (JSON) or a text: ' + $path) }
        $seeds += $seed
    }
    if ($t.PSObject.Properties['policy']) {
        if (-not ($t.policy -is [Management.Automation.PSCustomObject])) { Stop-ObserveInvalid 'ticks.policy is a policy object' }
        $fixture.policy = $t.policy
    }
    $ticks = [pscustomobject]@{ count = [int]$count; cswap = $t.cswap; home = $seeds }
    # Observe never lets a collector act: whatever the policy says, it only looks.
    Set-ObserveMember $fixture.policy 'mode' 'monitor' $false
}
$policyText = $fixture.policy | ConvertTo-Json -Depth 30
$statusText = $fixture.status | ConvertTo-Json -Depth 30

$steps = New-Object Collections.Generic.List[object]
foreach ($step in @($(if ($plan.steps) { $plan.steps } else { @([pscustomobject]@{ name = 'start'; at = '0' }) }))) {
    if (-not ([string]$step.name -match '^[A-Za-z0-9_.+-]+$') -or ($steps | Where-Object { $_.name -eq $step.name })) { Stop-ObserveInvalid ('step name missing or repeated: ' + $step.name) }
    $span = $(if ($null -ne $step.at) { Get-ObserveSpan ([string]$step.at) } else { [timespan]::Zero })
    # With ticks a step's time is an offset from when the ticks began, set as they run.
    $at = if ($ticks) { $null } else { $fixtureNow.Add($span).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }
    $steps.Add([pscustomobject]@{ name = [string]$step.name; now = $at; span = $span })
}
if ($ticks -and ($steps | Where-Object { $_.name -eq 'ticks' })) { Stop-ObserveInvalid 'the step name ticks is the collector''s own' }
# What each tick left, under the step "ticks": tickN-status, tickN-collector, tickN-events
# (its new event lines), tickN-printed, and cswap-calls (every request cswap was given).
$tickCaptures = @()
if ($ticks) {
    for ($k = 1; $k -le $ticks.count; $k++) { foreach ($part in 'status', 'collector', 'events', 'printed') { $tickCaptures += "tick$k-$part" } }
    $tickCaptures += 'cswap-calls'
}
function ConvertTo-ObserveExpected($Value) {
    if ($Value -is [bool]) { return $(if ($Value) { 'present' } else { 'absent' }) }
    return [string]$Value
}
$checks = @($plan.checks | Where-Object { $_ })
foreach ($check in $checks) {
    if ($ticks -and $check.step -eq 'ticks') {
        if ($check.capture -notin $tickCaptures) { Stop-ObserveInvalid ('a check at the step ticks names one of ' + ($tickCaptures -join ', ') + ', not ' + $check.capture) }
    } else {
        if (-not ($steps | Where-Object { $_.name -eq $check.step })) { Stop-ObserveInvalid ('a check names a step that is not in the timeline: ' + $check.step) }
        if (-not ($captures | Where-Object { $_.id -eq $check.capture })) { Stop-ObserveInvalid ('a check names a capture that is not taken: ' + $check.capture) }
    }
    $kinds = @('text', 'match', 'json' | Where-Object { $check.PSObject.Properties[$_] })
    if ($kinds.Count -ne 1) { Stop-ObserveInvalid 'a check tests one of text, match or json' }
    if ($null -eq $check.candidate -or $null -eq $check.baseline) { Stop-ObserveInvalid 'a check declares what it expects of both the candidate and the baseline' }
}
# A check that expects the same of both sides cannot show the change, so it is no evidence for it.
if ($change -eq 'visible' -and -not @($checks | Where-Object { (ConvertTo-ObserveExpected $_.candidate) -cne (ConvertTo-ObserveExpected $_.baseline) }).Count) {
    Stop-ObserveInvalid 'a visible change needs a check that expects something different of the candidate and the baseline'
}

# --- Running a reader ---------------------------------------------------------------------
$lab = Join-Path $reportRoot 'lab'
$state = Join-Path $lab 'state'
$home_ = Join-Path $lab 'home'
foreach ($directory in $state, $home_, (Join-Path $home_ 'AppData/Local'), (Join-Path $home_ 'AppData/Roaming'), (Join-Path $home_ 'Temp')) { [void][IO.Directory]::CreateDirectory($directory) }
# Only these two programs run; none of them is pointed at real state or a real account home.
foreach ($key in 'HOTPL8_INSTALL_DIRECTORY', 'HOTPL8_REDUCED_MOTION', 'NO_COLOR', 'GH_TOKEN', 'GITHUB_TOKEN', 'OPENAI_API_KEY', 'ANTHROPIC_API_KEY', 'CODEX_HOME', 'CLAUDE_CONFIG_DIR') {
    [Environment]::SetEnvironmentVariable($key, $null)
}
$env:HOTPL8_STATE_DIRECTORY = $state
$env:USERPROFILE = $home_; $env:HOME = $home_
$env:LOCALAPPDATA = Join-Path $home_ 'AppData/Local'; $env:APPDATA = Join-Path $home_ 'AppData/Roaming'
$env:TEMP = Join-Path $home_ 'Temp'; $env:TMP = $env:TEMP
$platform = if ($env:OS -eq 'Windows_NT') { 'windows' } else { 'macos' }
$readerName = 'bin/' + $platform + '/hotpl8-native' + $(if ($platform -eq 'windows') { '.exe' } else { '' })
$sides = [ordered]@{ candidate = $candidateRoot; baseline = $baselineRoot }

function Get-ObserveArguments($Capture, [string]$Root, [string]$Now) {
    $arguments = @(switch ($Capture.surface) {
        'watch' { @('watch') }
        'status-json' { @('status') }
        default { @($Capture.surface) }
    })
    $arguments += @('--root', $Root, '--state', $state, '--now', $Now, '--zone', '0')
    if ($Capture.surface -in @('watch', 'nyan')) {
        $arguments += @('--size', $Capture.size, '--at', ([string]$Capture.at), "--$($Capture.mode)")
        if ($Capture.frozen) { $arguments += '--frozen' }
        if ($Capture.offset) { $arguments += @('--offset', [string]$Capture.offset) }
    }
    if ($Capture.surface -eq 'status-json') { $arguments += '-AsJson' }
    return $arguments
}
function Format-ObserveArgument([string]$Word) {
    if ($Word -and $Word -notmatch '[\s"]') { return $Word }
    return '"' + ($Word -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}
# The lab's and the release's own paths are written as <lab> and <root>, so the two sides
# compare and no user path is kept.
function Hide-ObservePaths([string]$Text, [string]$Root) {
    # Each side's tick lab is the lab to its collector, so both read as <lab>.
    $pairs = @(foreach ($own in $tickLab.Values) { , @($own, '<lab>') }) + @(, @($lab, '<lab>')) + @(, @($Root, '<root>'))
    foreach ($pair in $pairs) {
        foreach ($form in @($pair[0], $pair[0].Replace('\', '/'), $pair[0].Replace('\', '\\'))) {
            $Text = [regex]::Replace($Text, [regex]::Escape($form), $pair[1].Replace('$', '$$'), 'IgnoreCase')
        }
    }
    return $Text
}
function Invoke-ObserveReader([string]$Root, $Capture, [string]$Now) {
    $reader = Join-Path $Root $readerName
    if (-not [IO.File]::Exists($reader)) { return [pscustomobject]@{ exit = $null; output = ''; problem = 'ships no compiled reader for this system' } }
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $reader
    $info.Arguments = ((Get-ObserveArguments $Capture $Root $Now) | ForEach-Object { Format-ObserveArgument $_ }) -join ' '
    $info.UseShellExecute = $false; $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true; $info.RedirectStandardInput = $true
    $info.StandardOutputEncoding = $utf8; $info.StandardErrorEncoding = $utf8
    $info.WorkingDirectory = $lab
    try { $process = [Diagnostics.Process]::Start($info) } catch { return [pscustomobject]@{ exit = $null; output = ''; problem = 'did not start: ' + $_.Exception.Message } }
    try {
        $process.StandardInput.Close()
        $out = $process.StandardOutput.ReadToEndAsync(); $err = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) {
            try { $process.Kill() } catch {}
            return [pscustomobject]@{ exit = $null; output = ''; problem = 'did not answer within 30 s' }
        }
        $process.WaitForExit()
        $output = Hide-ObservePaths $out.Result $Root
        $problem = $null
        if ($process.ExitCode -ne 0) { $problem = ('exit ' + $process.ExitCode + ': ' + (Hide-ObservePaths $err.Result $Root)).Trim() }
        elseif (-not $output.Trim()) { $problem = 'answered nothing' }
        return [pscustomobject]@{ exit = $process.ExitCode; output = $output; problem = $problem }
    } finally { $process.Dispose() }
}

# --- Observing ----------------------------------------------------------------------------
$seen = @{}
$problems = New-Object Collections.Generic.List[string]
$wrote = New-Object Collections.Generic.List[string]
$tickLab = [ordered]@{}
$ticked = @{}
function Reset-ObserveDirectory([string]$Path) {
    if ([IO.Directory]::Exists($Path)) { [IO.Directory]::Delete($Path, $true) }
    [void][IO.Directory]::CreateDirectory($Path)
}
if ($ticks) {
    # The collector reads the real clock, so the two sides wake together: each in its own lab,
    # from one origin, the whole second the ticks begin, against which their input's times
    # resolve. Tick k starts on both sides at once, when both have finished tick k-1, so what
    # each collector stamps, and every forecast it makes from it, is of the same moment. What
    # is left of the milliseconds between them, ISO times and ages under a minute, is written
    # as <time> and <s>.
    $clock = [datetimeoffset]::UtcNow
    $origin = [datetimeoffset]::FromUnixTimeSeconds($clock.ToUnixTimeSeconds() + 1)
    $programs = @{}; $eventsSeen = @{}
    foreach ($side in $sides.Keys) {
        # Each side's collector starts from the same input: the policy, no snapshot, the seeded home.
        $own = Join-Path $lab "tick-$side"
        Reset-ObserveDirectory $own
        foreach ($directory in 'state', 'home/AppData/Local', 'home/AppData/Roaming', 'home/Temp') { [void][IO.Directory]::CreateDirectory((Join-Path $own $directory)) }
        Write-ObserveFile (Join-Path $own 'state/policy.json') $policyText
        foreach ($seed in $ticks.home) {
            $text = if ($seed.PSObject.Properties['text']) { [string]$seed.text } else { (Resolve-ObserveValue $seed.value $origin) | ConvertTo-Json -Depth 30 -Compress }
            Write-ObserveFile (Join-Path (Join-Path $own 'home') ([string]$seed.path)) $text
        }
        $programs[$side] = New-ObserveTickPrograms $own ((Resolve-ObserveValue $ticks.cswap $origin) | ConvertTo-Json -Depth 30 -Compress)
        $tickLab[$side] = $own
        $eventsSeen[$side] = 0
    }
    $wait = ($origin - [datetimeoffset]::UtcNow).TotalMilliseconds
    if ($wait -gt 0) { Start-Sleep -Milliseconds ([int][math]::Ceiling($wait)) }
    for ($k = 1; $k -le $ticks.count; $k++) {
        $running = @{}
        foreach ($side in $sides.Keys) {
            $own = $tickLab[$side]
            $running[$side] = Start-ObserveTick (Join-Path $sides[$side] $readerName) $sides[$side] (Join-Path $own 'state') $own $programs[$side]
        }
        foreach ($side in $sides.Keys) {
            $result = Wait-ObserveTick $running[$side]
            if ($result.problem) { $problems.Add("$side at tick ${k}: $(Hide-ObservePaths $result.problem $sides[$side])") }
            $own = Join-Path $tickLab[$side] 'state'
            $read = { param($name) $path = Join-Path $own $name; if ([IO.File]::Exists($path)) { [IO.File]::ReadAllText($path) } else { '' } }
            $lines = @(((& $read 'events.jsonl') -split "`r?`n") | Where-Object { $_ })
            $parts = [ordered]@{ status = (& $read 'status.json'); collector = (& $read 'collector.json')
                events = (($lines | Select-Object -Skip $eventsSeen[$side]) -join "`n"); printed = ('exit ' + $result.exit + "`n" + $result.output) }
            $eventsSeen[$side] = $lines.Count
            foreach ($part in $parts.Keys) {
                $text = Hide-ObserveTickNoise (Hide-ObservePaths $parts[$part] $sides[$side])
                $seen["$side|ticks|tick$k-$part"] = [pscustomobject]@{ exit = 0; output = $text; problem = $null }
                Write-ObserveFile (Join-Path $reportRoot "frames/$side/ticks/tick$k-$part$(if ($part -in 'status', 'collector') { '.json' } else { '.txt' })") $text
            }
        }
    }
    foreach ($side in $sides.Keys) {
        $calls = @(Get-ObserveTickCalls $tickLab[$side])
        $seen["$side|ticks|cswap-calls"] = [pscustomobject]@{ exit = 0; output = ($calls -join "`n"); problem = $null }
        Write-ObserveFile (Join-Path $reportRoot "frames/$side/ticks/cswap-calls.txt") ($calls -join "`n")
        # Observe-only: the one request a collector may make of cswap is to list.
        foreach ($call in $calls | Where-Object { $_ -ne 'cswap list --json' } | Select-Object -Unique) { $problems.Add("$side asked cswap for more than a list: $call") }
        $ticked[$side] = Join-Path $tickLab[$side] 'state'
    }
    # A step at 0 is drawn the first whole second after the last tick: drawn earlier, the
    # collectors' own records would lie in their readers' future.
    $after = [timespan]::FromSeconds([math]::Ceiling(([datetimeoffset]::UtcNow - $origin).TotalSeconds) + 1)
}
foreach ($step in $steps) {
    foreach ($side in $sides.Keys) {
        # Each side starts from the same fresh input, at the same path: the fixture, or what its ticks wrote.
        foreach ($file in [IO.Directory]::GetFiles($state)) { [IO.File]::Delete($file) }
        if ($ticks) {
            foreach ($file in [IO.Directory]::GetFiles($ticked[$side])) { [IO.File]::Copy($file, (Join-Path $state ([IO.Path]::GetFileName($file)))) }
            $now = $origin.Add($after).Add($step.span).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
            $step.now = $now
        } else {
            Write-ObserveFile (Join-Path $state 'policy.json') $policyText
            Write-ObserveFile (Join-Path $state 'status.json') $statusText
            $now = $step.now
        }
        $input_ = @([IO.Directory]::GetFiles($state) | ForEach-Object { [IO.Path]::GetFileName($_) })
        foreach ($capture in $captures) {
            $result = Invoke-ObserveReader $sides[$side] $capture $now
            if ($ticks) { $result.output = Hide-ObserveTickNoise $result.output }
            $seen["$side|$($step.name)|$($capture.id)"] = $result
            $extension = if ($capture.surface -in @('status-json', 'tray')) { '.json' } else { '.txt' }
            Write-ObserveFile (Join-Path $reportRoot "frames/$side/$($step.name)/$($capture.id)$extension") $result.output
            if ($result.problem) { $problems.Add("$side at $($step.name), $($capture.id): $($result.problem)") }
        }
        $left = @([IO.Directory]::GetFiles($state) | ForEach-Object { [IO.Path]::GetFileName($_) } | Where-Object { $_ -notin $input_ })
        if ($left) { $wrote.Add("$side at $($step.name) wrote " + ($left -join ', ')) }
    }
}

function Get-ObserveResult($Check, [string]$Side) {
    $result = $seen["$Side|$($Check.step)|$($Check.capture)"]
    if ($result.problem) { return '(no answer)' }
    if ($Check.PSObject.Properties['text']) { return $(if ($result.output.Contains([string]$Check.text)) { 'present' } else { 'absent' }) }
    if ($Check.PSObject.Properties['match']) { return $(if ($result.output -match [string]$Check.match) { 'present' } else { 'absent' }) }
    return Get-ObserveJson $result.output ([string]$Check.json)
}
$checkResults = @()
foreach ($check in $checks) {
    $kind = @('text', 'match', 'json' | Where-Object { $check.PSObject.Properties[$_] })[0]
    $observed = [ordered]@{ candidate = Get-ObserveResult $check 'candidate'; baseline = Get-ObserveResult $check 'baseline' }
    $expected = [ordered]@{ candidate = ConvertTo-ObserveExpected $check.candidate; baseline = ConvertTo-ObserveExpected $check.baseline }
    if ($kind -ne 'json') {
        foreach ($side in 'candidate', 'baseline') { if ($expected[$side] -notin @('present', 'absent')) { Stop-ObserveInvalid ('a text or match check expects present or absent, not ' + $expected[$side]) } }
    }
    $checkResults += [pscustomobject][ordered]@{
        name = $(if ($check.name) { [string]$check.name } else { "$($check.step) $($check.capture) $kind" })
        step = [string]$check.step; capture = [string]$check.capture; test = [ordered]@{ kind = $kind; value = [string]$check.$kind }
        expected = $expected; observed = $observed
        met = ($observed.candidate -ceq $expected.candidate -and $observed.baseline -ceq $expected.baseline)
    }
}
$differences = @()
foreach ($step in $steps) {
    foreach ($capture in $captures) {
        if ($seen["candidate|$($step.name)|$($capture.id)"].output -cne $seen["baseline|$($step.name)|$($capture.id)"].output) { $differences += "$($step.name) $($capture.id)" }
    }
}
foreach ($id in $tickCaptures) {
    if ($seen["candidate|ticks|$id"].output -cne $seen["baseline|ticks|$id"].output) { $differences += "ticks $id" }
}
$failed = @($checkResults | Where-Object { -not $_.met })
$reasons = @()
if ($problems.Count) { $reasons += 'not every surface answered on both sides' }
if ($failed.Count) { $reasons += ("{0} of {1} checks not met" -f $failed.Count, $checkResults.Count) }
if ($change -eq 'none' -and $differences.Count) { $reasons += ("{0} captures differ from the baseline, and none should" -f $differences.Count) }
$verdict = if ($reasons.Count) { 'FAIL' } else { 'PASS' }

# --- The report ---------------------------------------------------------------------------
$notObserved = @('real key input (Space, arrows, Q) in a live terminal', 'a real terminal resize while open', 'restoring the terminal on exit')
if ($ticks) {
    $notObserved += ('the real cswap, Codex and PowerShell (the {0} collector ticks ran observe-only against a stub cswap; nothing else was started)' -f $ticks.count)
    $notObserved += 'scheduled wakes spread over real time (the ticks ran back to back)'
} else {
    $notObserved += 'the collector, scheduled wakes and provider tools (this scenario ran the reader only; see ticks)'
}
if ($platform -eq 'windows') { $notObserved += 'macOS (Mac CI covers it)' } else { $notObserved += 'Windows (Windows CI covers it)' }
$copy = Join-Path $reportRoot 'scenario.json'
if ([IO.Path]::GetFullPath($Scenario) -ne $copy) { Write-ObserveFile $copy ([IO.File]::ReadAllText([IO.Path]::GetFullPath($Scenario))) }
$summary = [ordered]@{
    verdict = $verdict; reasons = $reasons; pr = $Pr; claim = [string]$plan.claim; change = $change; reason = [string]$plan.reason
    candidate = [ordered]@{ sha = $CandidateSha; reader = 'candidate/' + $readerName }
    baseline = [ordered]@{ sha = $BaselineSha; reader = 'baseline/' + $readerName }
    platform = $platform; fixtureNow = $fixtureNow.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
    ticks = $(if ($ticks) { [ordered]@{ count = $ticks.count; began = $origin.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ'); stepsAfter = $after.ToString(); captures = $tickCaptures } } else { $null })
    steps = @($steps | ForEach-Object { [ordered]@{ name = $_.name; now = $_.now; after = $_.span.ToString() } }); captures = @($captures | ForEach-Object { $_.id })
    checks = @($checkResults); problems = $problems.ToArray(); differences = @($differences); stateWrites = $wrote.ToArray()
    scenario = 'scenario.json'; frames = 'frames/<side>/<step>/<capture>'; lab = 'lab/state'
    notObserved = $notObserved
}
Write-ObserveFile (Join-Path $reportRoot 'report.json') ($summary | ConvertTo-Json -Depth 10)
$short = { param($sha) if ($sha.Length -ge 7) { $sha.Substring(0, 7) } else { $sha } }
$md = New-Object Text.StringBuilder
[void]$md.AppendLine("## Observed run: $verdict")
[void]$md.AppendLine('')
[void]$md.AppendLine("Claim: $($plan.claim)")
[void]$md.AppendLine('')
if ($ticks) {
    [void]$md.AppendLine(('Candidate `{0}` against baseline `{1}` on {2}; each side''s collector ticked {3} times, then {4} steps, drawn from when the ticks began; {5} captures per side per step.' -f (& $short $CandidateSha), (& $short $BaselineSha), $platform, $ticks.count, $steps.Count, $captures.Count))
} else {
    [void]$md.AppendLine(('Candidate `{0}` against baseline `{1}` on {2}; {3} steps from the fixture''s {4}; {5} captures per side per step.' -f (& $short $CandidateSha), (& $short $BaselineSha), $platform, $steps.Count, $summary.fixtureNow, $captures.Count))
}
if ($reasons) { [void]$md.AppendLine(''); [void]$md.AppendLine('Why: ' + ($reasons -join '; ') + '.') }
[void]$md.AppendLine('')
if ($checkResults.Count) {
    [void]$md.AppendLine('| Check | Step | Candidate (expected) | Baseline (expected) | Met |')
    [void]$md.AppendLine('|---|---|---|---|---|')
    foreach ($c in $checkResults) {
        $cell = { param($o, $e) if ($o -ceq $e) { $o } else { "$o ($e)" } }
        [void]$md.AppendLine(('| {0} | {1} | {2} | {3} | {4} |' -f ($c.name -replace '\|', '/'), $c.step, (& $cell $c.observed.candidate $c.expected.candidate), (& $cell $c.observed.baseline $c.expected.baseline), $(if ($c.met) { 'yes' } else { '**no**' })))
    }
} else {
    [void]$md.AppendLine("No visible change claimed: $($plan.reason)")
}
[void]$md.AppendLine('')
[void]$md.AppendLine(('Health: {0}. Captures differing from the baseline: {1}.' -f $(if ($problems.Count) { "$($problems.Count) problems" } else { 'every surface answered on both sides with exit 0' }), $(if ($differences.Count) { $differences.Count } else { 'none' })))
foreach ($p in $problems | Select-Object -First 10) { [void]$md.AppendLine("- $p") }
if ($change -eq 'none') { foreach ($d in $differences | Select-Object -First 10) { [void]$md.AppendLine("- differs: $d") } }
[void]$md.AppendLine('')
[void]$md.AppendLine('Not observed: ' + ($notObserved -join '; ') + '.')
Write-ObserveFile (Join-Path $reportRoot 'report.md') $md.ToString()
[Console]::WriteLine("Observed: $verdict" + $(if ($reasons) { ' (' + ($reasons -join '; ') + ')' } else { '' }))
[Console]::WriteLine('Report: ' + (Join-Path $reportRoot 'report.md'))
exit $(if ($verdict -eq 'PASS') { 0 } else { 10 })
