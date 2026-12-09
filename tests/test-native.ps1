# version, status, explain and the tray's view are the compiled reader's alone. This checks
# the ways a request reaches it -- through the PowerShell entry, and as the words a user
# typed, which the launchers hand it before they start PowerShell -- and what a copy without
# a reader it can start says instead of an answer. Offline, against a synthetic release.
# What the reader answers from a set of files is tests/test-native-parity.ps1.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
. (Join-Path $root 'src/common.ps1')
. (Join-Path $root 'src/lifecycle.ps1')
. (Join-Path $root 'src/native.ps1')
. (Join-Path $PSScriptRoot 'parity/cases.ps1')
$windows=$env:OS -eq 'Windows_NT'
if(-not $windows -and -not $IsMacOS){throw 'This suite requires Windows or macOS.'}
$relative=if($windows){'bin/windows/hotpl8-native.exe'}else{'bin/macos/hotpl8-native'}
$real=Join-Path $root $relative
if(-not [IO.File]::Exists($real)){throw 'Build the native reader first: scripts/build-native.ps1'}
$shell=(Get-Process -Id $PID).Path
$lab=Join-Path ([IO.Path]::GetTempPath()) ('hotpl8-native-test-'+[guid]::NewGuid().ToString('N'))
$release=Join-Path $lab 'release with spaces'
$reader=Join-Path $release $relative
$entry=Join-Path $release 'hotpl8.ps1'
$log=Join-Path $lab 'calls.log'
$fake=Join-Path $lab $(if($windows){'fake.exe'}else{'fake'})
$buildFile=Join-Path $release 'build-info.json'
$fixtureSha='a'*40
$line=[Environment]::NewLine
$noReader='HotPl8: This copy has no compiled reader it can start, and this command is answered by it. A release ships one; in a checkout, build it with scripts/build-native.ps1.'+$line
$noPolicy='HotPl8: No valid policy.json. Run hotpl8 setup or see docs/install.md.'+$line
# The launchers start Windows PowerShell by its whole path under SystemRoot, so a stand-in
# for it is a Windows directory that holds one. The launchers of before started the
# PowerShell on PATH by name; for those a stand-in is put before it.
$stub=Join-Path $lab 'stub'
$stubRoot=Join-Path $lab 'windows'
$desktop=if($windows){Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'}
$names=@('HOTPL8_TEST_NATIVE_LOG','HOTPL8_TEST_NATIVE_OUTPUT','HOTPL8_TEST_NATIVE_EXIT')
# What install.ps1 writes beside an ordinary installation's app directory.
$shim='@"%~dp0app\hotpl8.cmd" %*'+"`r`n"
$prior=@{};foreach($name in $names){$prior[$name]=[Environment]::GetEnvironmentVariable($name)}
$script:passed=0;$script:failed=0
function Assert($Value,$Message='assertion failed'){if(-not $Value){throw $Message}}
function Check($Name,[scriptblock]$Body){try{& $Body;$script:passed++;'PASS '+$Name}catch{$script:failed++;'FAIL '+$Name+': '+$_.Exception.Message+' at '+$_.ScriptStackTrace}}
function Set-Reader([string]$Source) {
    if([IO.File]::Exists($reader)){[IO.File]::Delete($reader)}
    if(-not $Source){return}
    [void][IO.Directory]::CreateDirectory((Split-Path $reader -Parent))
    [IO.File]::Copy($Source,$reader)
    if(-not $windows){[IO.File]::SetUnixFileMode($reader,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')}
}
function Set-Build([string]$Sha) {
    if([IO.File]::Exists($buildFile)){[IO.File]::Delete($buildFile)}
    if($Sha){Write-Hotpl8Text $buildFile ('{"protocol":1,"product":"hotpl8","repository":"example/hotpl8","sha":"'+$Sha+'","channel":"main"}') -NoBom}
}
# What a start printed, what it said on the error stream and how it ended.
function Invoke-Entry([string[]]$Arguments) {
    Invoke-Hotpl8NativeProcess $shell (@('-NoProfile','-ExecutionPolicy','Bypass','-File',$entry)+$Arguments)
}
function Invoke-Reader([string[]]$Arguments) { Invoke-Hotpl8NativeProcess $reader $Arguments }
# An answer of the reader as PowerShell's output shows it: every line ended the platform's way.
function ConvertTo-EntryOutput([string]$Text) { $Text.Replace("`n",$line) }
# Two starts read the clock twice. The instant an answer was computed at always differs and
# is left out; anything else that changed between them is asked again, and a difference
# that is still there on the third try is a difference.
# So is an age in seconds, as a frame's `read 50s ago`: the readings here are a moment old,
# and in a Mac job the entry's start alone can take a second, so the two starts of every try
# drew `50s` and `51s`. The number is left out, and that line's padding with it, which
# moves when the number gains a digit; the same line in minutes is still compared.
function Hide-Clock([string]$Text) {
    $Text=[regex]::Replace($Text,'(?<="computedAt": ")[^"]+','')
    [regex]::Replace($Text,'(?m)^.*\b\d+s ago.*$',{param($m)[regex]::Replace([regex]::Replace($m.Value,'\b\d+s ago','?s ago'),' {2,}',' ')})
}
function Assert-SameAnswer([string]$Label,[scriptblock]$Through,[scriptblock]$Direct) {
    for($try=1;;$try++){
        $got=& $Through;$wanted=& $Direct
        if($got.exitCode -eq 0 -and $got.errors -eq '' -and $got.output.Contains($line) -and (Hide-Clock $got.output) -ceq (Hide-Clock $wanted)){return}
        if($try -ge 3){throw ($Label+': exit '+$got.exitCode+' <'+$got.output+'> <'+$got.errors+'>, expected <'+$wanted+'>')}
    }
}
# The stand-in reader answers a sentinel unless a case overrides one setting.
function Use-Fake([hashtable]$Settings=@{}) {
    Set-Reader $fake
    $values=@{HOTPL8_TEST_NATIVE_LOG=$log;HOTPL8_TEST_NATIVE_OUTPUT="native-sentinel`n";HOTPL8_TEST_NATIVE_EXIT='0'}
    foreach($key in $Settings.Keys){$values[$key]=$Settings[$key]}
    foreach($key in $values.Keys){[Environment]::SetEnvironmentVariable($key,$values[$key])}
    [IO.File]::WriteAllText($log,'')
}
function Get-Calls {@([IO.File]::ReadAllLines($log))}
# What cmd makes of a line typed at it: the status it ends with and the bytes each stream was
# given, a character for a byte. The line reaches cmd as it is written here. It can be typed
# from a directory of the case's, and without variables this process has.
function Invoke-Typed([string]$Typed,[hashtable]$Environment=@{},[string]$From,[string[]]$Without=@()) {
    $out=Join-Path $lab 'typed.out';$err=Join-Path $lab 'typed.err'
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=$env:ComSpec
    $info.Arguments='/d /s /c "'+$Typed+' < NUL > "'+$out+'" 2> "'+$err+'""'
    $info.UseShellExecute=$false;$info.CreateNoWindow=$true
    if($From){$info.WorkingDirectory=$From}
    foreach($key in $Environment.Keys){$info.EnvironmentVariables[$key]=$Environment[$key]}
    foreach($key in $Without){$info.EnvironmentVariables.Remove($key)}
    $process=[Diagnostics.Process]::Start($info)
    try{$process.WaitForExit();$code=$process.ExitCode}finally{$process.Dispose()}
    $bytes=[Text.Encoding]::GetEncoding(28591)
    [pscustomobject]@{exitCode=$code;output=$bytes.GetString([IO.File]::ReadAllBytes($out));errors=$bytes.GetString([IO.File]::ReadAllBytes($err))}
}
# Two whole starts that must end the same way with the same bytes on both streams, the
# instant aside and asked again as above. Gives back the first of them.
function Assert-SameStart([string]$Label,[scriptblock]$Through,[scriptblock]$Direct) {
    for($try=1;;$try++){
        $got=& $Through;$wanted=& $Direct
        if($got.exitCode -eq $wanted.exitCode -and (Hide-Clock $got.output) -ceq (Hide-Clock $wanted.output) -and $got.errors -ceq $wanted.errors){return $got}
        if($try -ge 3){throw ($Label+': exit '+$got.exitCode+' <'+$got.output+'> <'+$got.errors+'>, expected exit '+$wanted.exitCode+' <'+$wanted.output+'> <'+$wanted.errors+'>')}
    }
}
try{
    [void][IO.Directory]::CreateDirectory($release)
    foreach($file in @(Get-Hotpl8ReleaseFiles $root|Where-Object{-not $_.StartsWith('bin/')})){
        $target=Join-Path $release $file
        [void][IO.Directory]::CreateDirectory((Split-Path $target -Parent))
        [IO.File]::Copy((Join-Path $root $file),$target)
    }
    $version=(Get-Content (Join-Path $release 'VERSION') -Raw).Trim()
    $emptyState=Join-Path $lab 'empty state';[void][IO.Directory]::CreateDirectory($emptyState)
    # Fictional readings, observed a moment ago by this machine's clock.
    $state=Join-Path $lab 'state with spaces';[void][IO.Directory]::CreateDirectory($state)
    $plain=@(Get-Hotpl8ParityCases|Where-Object{$_.name -ceq 'plain'})[0]
    foreach($name in $plain.files.Keys){Write-Hotpl8Text (Join-Path $state $name) (Expand-Hotpl8ParityText $plain.files[$name] ([datetimeoffset]::UtcNow))}
    $previewPolicy=Join-Path $lab 'preview-policy.json'
    Write-Hotpl8Text $previewPolicy (Edit-Hotpl8ParityText (Expand-Hotpl8ParityText $plain.files['policy.json'] ([datetimeoffset]::UtcNow)) '"mode":"monitor"' '"mode":"automate"')
    # The same readings under labels no code page holds whole.
    $farState=Join-Path $lab 'far state';[void][IO.Directory]::CreateDirectory($farState)
    $far=@(Get-Hotpl8ParityCases|Where-Object{$_.name -ceq 'labels outside ASCII'})[0]
    foreach($name in $far.files.Keys){Write-Hotpl8Text (Join-Path $farState $name) (Expand-Hotpl8ParityText $far.files[$name] ([datetimeoffset]::UtcNow))}
    # A program that stands in for a reader, and on Windows for PowerShell: it records the
    # words it was started with and ends as its environment says.
    if($windows){
        $source=Join-Path $PSScriptRoot 'native-fake.cs'
        if($PSVersionTable.PSEdition -eq 'Core'){
            # PowerShell 7 cannot build a program; the Windows PowerShell beside it can.
            $compile="Add-Type -TypeDefinition ([IO.File]::ReadAllText('"+$source.Replace("'","''")+"')) -OutputAssembly '"+$fake.Replace("'","''")+"' -OutputType ConsoleApplication"
            $null=Invoke-Hotpl8Process $desktop @('-NoProfile','-ExecutionPolicy','Bypass','-Command',$compile) 60000
        }else{Add-Type -TypeDefinition ([IO.File]::ReadAllText($source)) -OutputAssembly $fake -OutputType ConsoleApplication}
        if(-not [IO.File]::Exists($fake)){throw 'Could not build the stand-in program.'}
        [void][IO.Directory]::CreateDirectory($stub);[IO.File]::Copy($fake,(Join-Path $stub 'powershell.exe'))
        $stubShell=Join-Path $stubRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        [void][IO.Directory]::CreateDirectory((Split-Path $stubShell -Parent));[IO.File]::Copy($fake,$stubShell)
    }else{
        $script=@('#!/bin/sh','if [ -n "$HOTPL8_TEST_NATIVE_LOG" ]; then (IFS="|"; printf ''%s\n'' "$*" >> "$HOTPL8_TEST_NATIVE_LOG"); fi','printf ''%s'' "$HOTPL8_TEST_NATIVE_OUTPUT"; printf ''fixture diagnostic'' >&2; exit "${HOTPL8_TEST_NATIVE_EXIT:-0}"','')
        [IO.File]::WriteAllText($fake,($script -join "`n"))
        [IO.File]::SetUnixFileMode($fake,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    }
    Set-Reader $real;Set-Build $fixtureSha

    Check 'the hand-over calls no command that would load a module first' {
        # Each of these costs a fresh Windows PowerShell 50 to 80 ms on first use.
        $tree=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'src/native.ps1'),[ref]$null,[ref]$null)
        $used=@($tree.FindAll({param($node) $node -is [Management.Automation.Language.CommandAst]},$true)|ForEach-Object{$_.GetCommandName()}|Where-Object{$_}|Sort-Object -Unique)
        $extra=@($used|Where-Object{$_ -notin @('ForEach-Object','Invoke-Hotpl8NativeProcess','Get-Hotpl8NativePath','Exit-Hotpl8Native')})
        Assert (-not $extra.Count) ('src/native.ps1 calls '+($extra -join ', '))
        $text=[IO.File]::ReadAllText((Join-Path $root 'hotpl8.ps1'))
        $handOver=$text.Substring(0,$text.IndexOf(". (Join-Path `$PSScriptRoot 'src/common.ps1')",[StringComparison]::Ordinal))
        $tree=[Management.Automation.Language.Parser]::ParseInput($handOver+'}catch{}',[ref]$null,[ref]$null)
        $used=@($tree.FindAll({param($node) $node -is [Management.Automation.Language.CommandAst]},$true)|ForEach-Object{$_.GetCommandName()}|Where-Object{$_}|Sort-Object -Unique)
        Assert (($used -join ',') -ceq 'Exit-Hotpl8Native,Exit-Hotpl8NativeCodex,Where-Object') ('the hand-over in hotpl8.ps1 calls '+($used -join ', '))
    }
    Check 'the built reader names the commit it was built from' {
        $identity=Invoke-Hotpl8NativeProcess $real @('self-check')
        Assert ($identity.exitCode -eq 0 -and $identity.output -cmatch '\Ahotpl8-native sha=([a-f0-9]{40}|unknown)\n\z') $identity.output
        if($env:GITHUB_ACTIONS -eq 'true'){Assert ($identity.output -cnotmatch 'unknown') 'Continuous integration tests the reader it built from a commit.'}
    }
    Check 'version names a release and its commit, or a checkout' {
        $result=Invoke-Entry @('version')
        Assert ($result.exitCode -eq 0 -and $result.errors -eq '' -and $result.output -ceq ($version+' main '+$fixtureSha.Substring(0,12)+$line)) $result.output
        $result=Invoke-Entry @('version','-AsJson')
        $value=$result.output|ConvertFrom-Json
        Assert ($result.exitCode -eq 0 -and $value.version -ceq $version -and $value.build.sha -ceq $fixtureSha) $result.output
        Assert ((@($value.build.PSObject.Properties.Name) -join ',') -ceq 'protocol,product,repository,sha,channel')
        Set-Build ''
        # The Mac launcher's Codex binding changes nothing.
        $result=Invoke-Entry @('version','-CodexExecutable',$real)
        Assert ($result.exitCode -eq 0 -and $result.errors -eq '' -and $result.output -ceq ($version+$line)) $result.output
        Set-Build $fixtureSha
    }
    Check 'status and explain through the entry are the reader''s answers' {
        foreach($command in 'status','explain'){
            foreach($json in $false,$true){
                $asked=@($command,'--root',$release,'--state',$state);$typed=@($command,'-StateDirectory',$state)
                if($json){$asked+='-AsJson';$typed+='-AsJson'}
                Assert-SameAnswer ($typed -join ' ') {Invoke-Entry $typed} {ConvertTo-EntryOutput (Invoke-Reader $asked).output}
            }
        }
        $asked=@('status','--root',$release,'--state',$state,'--policy',$previewPolicy)
        Assert ((Invoke-Reader @('status','--root',$release,'--state',$state)).output.Contains('monitor only') -and -not (Invoke-Reader $asked).output.Contains('monitor only')) 'the preview policy does not show'
        Assert-SameAnswer 'a preview policy' {Invoke-Entry @('status','-PreviewPolicy',$previewPolicy,'-StateDirectory',$state,'-CodexExecutable',$real)} {ConvertTo-EntryOutput (Invoke-Reader $asked).output}
        # A parameter the three do not read takes the long way round to the same answer.
        Assert-SameAnswer 'status -NoColor' {Invoke-Entry @('status','-NoColor','-StateDirectory',$state)} {ConvertTo-EntryOutput (Invoke-Reader @('status','--root',$release,'--state',$state)).output}
        Assert-SameAnswer 'explain -ReducedMotion -AsJson' {Invoke-Entry @('explain','-ReducedMotion','-StateDirectory',$state,'-AsJson')} {ConvertTo-EntryOutput (Invoke-Reader @('explain','--root',$release,'--state',$state,'-AsJson')).output}
    }
    Check 'the dashboard is the reader''s frame, from the words a user types and through the entry' {
        # Nothing here is a terminal, so each is given one frame as text and waits on no key.
        foreach($view in 'watch','nyan'){
            $asked=@($view,'--root',$release,'--state',$state)
            $frame=(Invoke-Reader $asked).output
            Assert ($frame.StartsWith([string][char]0x256D) -and $frame.Contains('Everyday') -and -not $frame.Contains([string][char]27)) $frame
            Assert ($frame.Contains('hotpl8 / nyan') -eq ($view -eq 'nyan')) $frame
            # A frame is drawn with characters outside ASCII, and on Windows a user's words are
            # answered in the console's code page: those starts are compared byte for byte below.
            if($windows){continue}
            Assert-SameAnswer ('user '+$view) {Invoke-Reader @('user',$view,'-StateDirectory',$state,'-ReducedMotion','-NoColor')} {ConvertTo-EntryOutput (Invoke-Reader $asked).output}
            Assert-SameAnswer ('entry '+$view) {Invoke-Entry @($view,'-StateDirectory',$state,'-CodexExecutable',$real)} {ConvertTo-EntryOutput (Invoke-Reader $asked).output}
            Assert-SameAnswer ('entry '+$view+' -NoColor') {Invoke-Entry @($view,'-NoColor','-ReducedMotion','-StateDirectory',$state)} {ConvertTo-EntryOutput (Invoke-Reader $asked).output}
        }
        if(-not $windows){
            # With no command the dashboard is meant.
            Assert-SameAnswer 'user' {Invoke-Reader @('user','-StateDirectory',$state)} {ConvertTo-EntryOutput (Invoke-Reader @('watch','--root',$release,'--state',$state)).output}
            Assert-SameAnswer 'a preview policy' {Invoke-Entry @('watch','-PreviewPolicy',$previewPolicy,'-StateDirectory',$state)} {ConvertTo-EntryOutput (Invoke-Reader @('watch','--root',$release,'--state',$state,'--policy',$previewPolicy)).output}
        }
        Assert ((Invoke-Reader @('watch','--root',$release,'--state',$state)).output -cne (Invoke-Reader @('watch','--root',$release,'--state',$state,'--policy',$previewPolicy)).output) 'the preview policy does not show'
        # A state with no policy is refused by the reader asked for a frame of it. The words a
        # user types are left to PowerShell there, which sets the first account up.
        $result=Invoke-Reader @('watch','--root',$release,'--state',$emptyState)
        Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and (ConvertTo-EntryOutput $result.errors) -ceq $noPolicy) ([string]$result.exitCode+' '+$result.output+$result.errors)
    }
    Check 'text arrives one line at a time and JSON as one value' {
        $lines=(Invoke-Reader @('explain','--root',$release,'--state',$state)).output.Split("`n").Count-1
        $call="& '"+$entry.Replace("'","''")+"' explain -StateDirectory '"+$state.Replace("'","''")+"'"
        $result=Invoke-Hotpl8NativeProcess $shell @('-NoProfile','-ExecutionPolicy','Bypass','-Command',('$all=@('+$call+');$all.Count;@($all|Where-Object{$_ -match "[\r\n]"}).Count'))
        Assert ($lines -gt 5 -and $result.output -ceq (@([string]$lines,'0','') -join $line)) $result.output
        $result=Invoke-Hotpl8NativeProcess $shell @('-NoProfile','-ExecutionPolicy','Bypass','-Command',('$all=@('+$call+' -AsJson);$all.Count;$all[0].GetType().Name;($all[0]|ConvertFrom-Json).generatedAt.Length -gt 0'))
        Assert ($result.output -ceq (@('1','String','True','') -join $line)) $result.output
    }
    Check 'a refusal is said in the reader''s words and ends with 1' {
        foreach($arguments in @(@('status'),@('explain','-AsJson'),@('status','-NoColor'))){
            $result=Invoke-Entry ($arguments+@('-StateDirectory',$emptyState))
            Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -ceq $noPolicy) (($arguments -join ' ')+': '+$result.exitCode+' '+$result.output+$result.errors)
        }
        # A parameter that belongs to another command is the entry's to refuse, as for any command.
        $result=Invoke-Entry @('status','-StateDirectory',$state,'-TrustRevision','x')
        Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -like 'HotPl8: TrustRevision is for preview and observe only.*') $result.errors
        $result=Invoke-Entry @('status','-StateDirectory',$state,'-Scenario','x')
        Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -like 'HotPl8: Scenario and Baseline are observe-only.*') $result.errors
        $result=Invoke-Entry @('version','-PreviewPolicy',$previewPolicy)
        Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -like 'HotPl8: PreviewPolicy is display-only.*') $result.errors
    }
    Check 'tray -Once through the entry is the reader''s answer' {
        $asked=@('tray','--root',$release,'--state',$state)
        $value=(Invoke-Reader $asked).output|ConvertFrom-Json
        Assert ((@($value.PSObject.Properties.Name) -join ',') -ceq 'providerOverview,title,details,alerts,notify') 'the members of the tray''s view changed'
        Assert ($value.title -clike 'HotPl8 - *' -and $value.details.Contains('Claude Everyday: ok') -and $value.notify -eq $false -and @($value.alerts).Count -eq 0) $value.details
        Assert-SameAnswer 'tray -Once' {Invoke-Entry @('tray','-Once','-StateDirectory',$state,'-CodexExecutable',$real)} {ConvertTo-EntryOutput (Invoke-Reader $asked).output}
        # A parameter the view does not read takes the long way round to the same answer.
        Assert-SameAnswer 'tray -Once -NoColor' {Invoke-Entry @('tray','-Once','-NoColor','-StateDirectory',$state)} {ConvertTo-EntryOutput (Invoke-Reader $asked).output}
        $result=Invoke-Entry @('tray','-Once','-StateDirectory',$emptyState)
        Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -ceq $noPolicy) ([string]$result.exitCode+' '+$result.output+$result.errors)
        # The window is PowerShell's, so the words a user types for the tray are left to it.
        foreach($words in @(@('tray'),@('tray','-Once'))){
            $result=Invoke-Reader (@('user')+$words+@('-StateDirectory',$state))
            Assert ($result.exitCode -eq 64 -and $result.output -eq '' -and $result.errors -eq '') (($words -join ' ')+': '+$result.exitCode+' '+$result.output+$result.errors)
        }
    }
    Check 'the words a user types are answered without PowerShell' {
        $result=Invoke-Reader @('user','version')
        Assert ($result.exitCode -eq 0 -and $result.errors -eq '' -and $result.output -ceq ($version+' main '+$fixtureSha.Substring(0,12)+$line)) $result.output
        Assert-SameAnswer 'user explain' {Invoke-Reader @('user','Explain','-statedirectory',$state)} {ConvertTo-EntryOutput (Invoke-Reader @('explain','--root',$release,'--state',$state)).output}
        Assert-SameAnswer 'user status -AsJson' {Invoke-Reader @('user','status','-AsJson','-StateDirectory',$state,'-PreviewPolicy',$previewPolicy,'-CodexExecutable',$real)} {ConvertTo-EntryOutput (Invoke-Reader @('status','--root',$release,'--state',$state,'--policy',$previewPolicy,'-AsJson')).output}
        $result=Invoke-Reader @('user','status','-StateDirectory',$emptyState)
        Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -ceq $noPolicy) $result.errors
    }
    Check 'every other request is left to PowerShell with 64 and nothing printed' {
        foreach($words in @(@(),@('watch'),@('refresh'),@('watch','-StateDirectory',$emptyState),@('nyan','-StateDirectory',$emptyState,'-NoColor'),@('nyan','-AsJson','-StateDirectory',$state),@('watch','-NoColor','-NoColor','-StateDirectory',$state),@('watch','-Slot','main','-StateDirectory',$state),@('status','-NoColor'),@('status','-Slot','main'),@('version','-StateDirectory',$state),@('status','--now','2026-09-12T12:00:00Z'))){
            $result=Invoke-Reader (@('user')+$words)
            Assert ($result.exitCode -eq 64 -and $result.output -eq '' -and $result.errors -eq '') (($words -join ' ')+': '+$result.exitCode+' '+$result.output+$result.errors)
        }
        # A reader that is not inside a release has nothing to answer about.
        $alone=Join-Path $lab ('alone/'+$relative)
        [void][IO.Directory]::CreateDirectory((Split-Path $alone -Parent));[IO.File]::Copy($real,$alone)
        if(-not $windows){[IO.File]::SetUnixFileMode($alone,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')}
        $result=Invoke-Hotpl8NativeProcess $alone @('user','version')
        Assert ($result.exitCode -eq 64 -and $result.output -eq '' -and $result.errors -eq '') ([string]$result.exitCode+' '+$result.output)
    }
    Check 'a start that is not a request is refused, not guessed at' {
        $result=Invoke-Reader @()
        Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -ceq "HotPl8: The reader was started without a request.`n") $result.errors
        foreach($words in @(@('refresh','--root',$release),@('status'),@('status','--root',$release,'-NoColor'),@('version','--root',$release,'--state',$state),@('status','--root',$release,'--dump'))){
            $result=Invoke-Reader $words
            Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -clike 'HotPl8: The reader was started with words it does not take: *') (($words -join ' ')+': '+$result.exitCode+' '+$result.output+$result.errors)
        }
    }
    Check 'a copy without a reader it can start says so and answers nothing' {
        Set-Reader ''
        foreach($arguments in @(@('version'),@('status','-StateDirectory',$state),@('explain','-AsJson','-StateDirectory',$state),@('status','-NoColor','-StateDirectory',$state),@('tray','-Once','-StateDirectory',$state),@('tray','-Once','-NoColor','-StateDirectory',$state))){
            $result=Invoke-Entry $arguments
            Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -ceq $noReader) (($arguments -join ' ')+': '+$result.exitCode+' '+$result.output+$result.errors)
        }
        # Nothing else asks for it.
        $result=Invoke-Entry @('help')
        Assert ($result.exitCode -eq 0 -and $result.errors -eq '' -and $result.output -match 'refresh: collect quotas') $result.errors
        # A file that is not a program fails to start.
        $corrupt=Join-Path $lab 'corrupt'
        [IO.File]::WriteAllBytes($corrupt,[byte[]](1..64))
        Set-Reader $corrupt
        $result=Invoke-Entry @('version')
        Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -ceq $noReader) $result.errors
        if(-not $windows){
            Set-Reader $real
            [IO.File]::SetUnixFileMode($reader,[IO.UnixFileMode]'UserRead,UserWrite')
            $result=Invoke-Entry @('version')
            Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -ceq $noReader) $result.errors
        }
        Set-Reader $real
    }
    Check 'the live preview shows the dashboard a candidate''s reader draws, and nothing in its place' {
        # delivery/live-preview.ps1 runs from the installed release against a candidate's source.
        $demo=Join-Path $lab 'preview state';[void][IO.Directory]::CreateDirectory($demo)
        $url='https://github.com/example/hotpl8/pull/1'
        $arguments=@('-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $root 'delivery/live-preview.ps1'),'-SourceDirectory',$release,'-StateDirectory',$demo,'-PrUrl',$url,'-Revision',$fixtureSha)
        $asked='user|nyan|-StateDirectory|'+$demo
        Use-Fake
        $result=Invoke-Hotpl8NativeProcess $shell $arguments
        Assert ($result.exitCode -eq 0 -and $result.output.Contains('native-sentinel') -and -not $result.output.Contains('Demo Everyday') -and $result.output.Contains('Preview ended: '+$url)) $result.output
        Assert (((Get-Calls) -join ';') -ceq $asked) ((Get-Calls) -join ';')
        Assert ((@([IO.Directory]::GetFiles($demo)|ForEach-Object{[IO.Path]::GetFileName($_)}|Sort-Object) -join ',') -ceq 'policy.json,status.json')
        # A dashboard that fails is shown failing.
        Use-Fake @{HOTPL8_TEST_NATIVE_OUTPUT='';HOTPL8_TEST_NATIVE_EXIT='3'}
        $result=Invoke-Hotpl8NativeProcess $shell $arguments
        Assert ($result.exitCode -eq 3 -and $result.errors.Contains('Candidate reader exited with 3.') -and -not $result.output.Contains('Demo Everyday') -and $result.output.Contains('Preview ended: '+$url)) ($result.output+$result.errors)
        # A reader from before it drew the dashboard leaves it to PowerShell, and a candidate
        # may ship no reader at all: either has nothing to preview, and the preview says so.
        Use-Fake @{HOTPL8_TEST_NATIVE_OUTPUT='';HOTPL8_TEST_NATIVE_EXIT='64'}
        $result=Invoke-Hotpl8NativeProcess $shell $arguments
        Assert ($result.exitCode -eq 1 -and $result.errors.Contains('left the dashboard to PowerShell') -and -not $result.output.Contains('Demo Everyday') -and $result.output.Contains('Preview ended: '+$url)) ($result.output+$result.errors)
        foreach($name in $names){[Environment]::SetEnvironmentVariable($name,'')}
        Set-Reader ''
        $result=Invoke-Hotpl8NativeProcess $shell $arguments
        Assert ($result.exitCode -eq 1 -and $result.errors.Contains('ships no compiled reader for this system') -and -not $result.output.Contains('Demo Everyday') -and $result.output.Contains('Preview ended: '+$url)) ($result.output+$result.errors)
        # This build's reader draws the fictional accounts: one plain frame where no terminal is.
        Set-Reader $real
        $result=Invoke-Hotpl8NativeProcess $shell $arguments
        Assert ($result.exitCode -eq 0 -and $result.errors -eq '' -and $result.output.Contains('Demo Everyday') -and $result.output.Contains('Demo Work') -and $result.output.Contains('Preview ended: '+$url)) ($result.output+$result.errors)
    }
    Check 'a launcher that sessions are started from keeps the text it shipped with' {
        # cmd comes back to a command file by position after every line, so text that is
        # installed where sessions run from is never changed. A launcher that has to change
        # ships under a new name, and the one-line hand-off names it: docs/install.md, "The
        # launcher". A new digest here is that mistake, not an update to make.
        # hotpl8-launch.cmd and delivery/launch.cmd start PowerShell by a bare name, which cmd
        # looks for in the current directory before PATH. They stay as they shipped, for the
        # sessions still running from them; hotpl8-launch2.cmd and delivery/launch2.cmd took
        # their place, and the two hand-offs name those.
        $pins=@{'hotpl8.cmd'='0CD8E941FE5ACD7E9EF292D2E771F37C213E684D5FB0BADA5EE9B84E12D74B65';'hotpl8-launch.cmd'='43F0883120321A3486CD6679BADFDEAD9863028FA7665B046D2A5D2F8D476013';'hotpl8-launch2.cmd'='E0D2C4C7ADDE38A5EFF49BB209CEE972CB896C7E1EA20B8335F9F6205E51875B';'delivery/launch.cmd'='AF6CA4572B7E09C3889F262C2E9503850439138CCCD4FCB0C937ADBB01F4E356';'delivery/launch2.cmd'='ADA232BC22158ADC5ACC5C87E07FCC0F744E92F712989C7B5B8DEF0AC6493074';'delivery/hotpl8.cmd'='532D7D69CDA55171937ACF4400251926B46941598EDB6D5EC60489888788D80B'}
        foreach($name in $pins.Keys){Assert ((Get-FileHash -LiteralPath (Join-Path $root $name) -Algorithm SHA256).Hash -eq $pins[$name]) ($name+' is not the text that shipped')}
        Assert ([IO.File]::ReadAllText((Join-Path $root 'hotpl8.cmd')) -ceq ('@"%~dp0hotpl8-launch2.cmd" %*'+"`r`n") -and [IO.File]::ReadAllText((Join-Path $root 'delivery/hotpl8.cmd')) -ceq ('@"%~dp0launch2.cmd" %*'+"`r`n")) 'a hand-off names a launcher of before'
        # A hand-off is shorter than the place cmd comes back to in the launchers installed before it.
        foreach($name in 'hotpl8.cmd','delivery/hotpl8.cmd'){Assert ([IO.File]::ReadAllBytes((Join-Path $root $name)).Length -lt 80) ($name+' is too long')}
        Assert ($shim.Length -lt 80 -and [IO.File]::ReadAllText((Join-Path $root 'install.ps1')).Contains("`$shim='"+$shim.TrimEnd()+"'+[Environment]::NewLine")) 'install.ps1 writes another hand-off'
    }
    if($windows){
        Check 'a session started from a launcher of before ends once, as it would have' {
            # The three texts sessions were started from before the reader was asked first, each
            # with what is now put in its place while the session is still running.
            $ended="exit /b %errorlevel%`r`n"
            $changes=@(
                @(("@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0hotpl8.ps1`" %*`r`n"+$ended),[IO.File]::ReadAllBytes((Join-Path $root 'hotpl8.cmd')),$true),
                @(("@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0app\hotpl8.ps1`" %*`r`n"+$ended),[Text.Encoding]::ASCII.GetBytes($shim),$true),
                @(("@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0launch.ps1`" -Entry hotpl8 %*`r`n"+$ended),[IO.File]::ReadAllBytes((Join-Path $root 'delivery/hotpl8.cmd')),$true),
                # The mistake the hand-offs are there to prevent: the launcher's own text in that place.
                @(("@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0hotpl8.ps1`" %*`r`n"+$ended),[IO.File]::ReadAllBytes((Join-Path $root 'hotpl8-launch.cmd')),$false))
            $number=0
            foreach($change in $changes){
                $number++;$session=Join-Path $lab ('session'+$number);[void][IO.Directory]::CreateDirectory($session)
                $launcher=Join-Path $session 'hotpl8.cmd';$go=Join-Path $session 'go';$err=Join-Path $session 'err'
                [IO.File]::WriteAllText($launcher,$change[0]);[IO.File]::WriteAllText($log,'')
                $info=[Diagnostics.ProcessStartInfo]::new()
                $info.FileName=$env:ComSpec
                $info.Arguments='/d /s /c ""'+$launcher+'" watch -ReducedMotion < NUL > NUL 2> "'+$err+'""'
                $info.UseShellExecute=$false;$info.CreateNoWindow=$true
                $settings=@{PATH=$stub+';'+$env:PATH;HOTPL8_TEST_NATIVE_LOG=$log;HOTPL8_TEST_NATIVE_OUTPUT='';HOTPL8_TEST_NATIVE_EXIT='7';HOTPL8_TEST_NATIVE_UNTIL=$go}
                foreach($key in $settings.Keys){$info.EnvironmentVariables[$key]=$settings[$key]}
                $process=[Diagnostics.Process]::Start($info)
                try{
                    # The session is running once the stand-in has written down its words.
                    for($wait=0;$wait -lt 2000 -and -not [IO.FileInfo]::new($log).Length;$wait++){Start-Sleep -Milliseconds 10}
                    [IO.File]::WriteAllBytes($launcher,$change[1]);[IO.File]::WriteAllText($go,'')
                    if(-not $process.WaitForExit(60000)){$process.Kill();throw 'the session did not end'}
                    $code=$process.ExitCode
                }finally{$process.Dispose()}
                $calls=@(Get-Calls);$errors=[IO.File]::ReadAllText($err)
                $clean=($code -eq 7 -and $calls.Count -eq 1 -and $calls[0].EndsWith('|watch|-ReducedMotion') -and $errors -ceq 'fixture diagnostic')
                Assert ($clean -eq $change[2]) ('change '+$number+': exit '+$code+', '+$calls.Count+' starts, <'+$errors+'>')
            }
            # A session started through a hand-off of before is running from the launcher that
            # hand-off named, which keeps its text. The hand-off is given its new line while
            # that session runs, and the session ends once, as it would have.
            foreach($before in @(@('hotpl8.cmd','hotpl8-launch.cmd','hotpl8.ps1|watch|-ReducedMotion'),@('delivery/hotpl8.cmd','delivery/launch.cmd','launch.ps1|-Entry|hotpl8|watch|-ReducedMotion'))){
                $number++;$session=Join-Path $lab ('session'+$number);[void][IO.Directory]::CreateDirectory($session)
                $launcher=Join-Path $session 'hotpl8.cmd';$go=Join-Path $session 'go';$err=Join-Path $session 'err'
                $named=Split-Path $before[1] -Leaf
                [IO.File]::WriteAllText($launcher,('@"%~dp0'+$named+'" %*'+"`r`n"));[IO.File]::WriteAllText($log,'')
                [IO.File]::Copy((Join-Path $root $before[1]),(Join-Path $session $named))
                $info=[Diagnostics.ProcessStartInfo]::new()
                $info.FileName=$env:ComSpec
                $info.Arguments='/d /s /c ""'+$launcher+'" watch -ReducedMotion < NUL > NUL 2> "'+$err+'""'
                $info.UseShellExecute=$false;$info.CreateNoWindow=$true
                $settings=@{PATH=$stub+';'+$env:PATH;HOTPL8_TEST_NATIVE_LOG=$log;HOTPL8_TEST_NATIVE_OUTPUT='';HOTPL8_TEST_NATIVE_EXIT='7';HOTPL8_TEST_NATIVE_UNTIL=$go}
                foreach($key in $settings.Keys){$info.EnvironmentVariables[$key]=$settings[$key]}
                $process=[Diagnostics.Process]::Start($info)
                try{
                    for($wait=0;$wait -lt 2000 -and -not [IO.FileInfo]::new($log).Length;$wait++){Start-Sleep -Milliseconds 10}
                    [IO.File]::WriteAllBytes($launcher,[IO.File]::ReadAllBytes((Join-Path $root $before[0])));[IO.File]::WriteAllText($go,'')
                    if(-not $process.WaitForExit(60000)){$process.Kill();throw 'the session did not end'}
                    $code=$process.ExitCode
                }finally{$process.Dispose()}
                $calls=@(Get-Calls);$errors=[IO.File]::ReadAllText($err)
                Assert ($code -eq 7 -and $calls.Count -eq 1 -and $calls[0].EndsWith($before[2]) -and $errors -ceq 'fixture diagnostic') ($before[0]+': exit '+$code+', '+$calls.Count+' starts, <'+$errors+'>')
            }
            # rollback.ps1 puts an older release under app and leaves the hand-off beside it:
            # that release's hotpl8.cmd is the first of these texts, and it is what answers.
            $back=Join-Path $lab 'rolled back';[void][IO.Directory]::CreateDirectory((Join-Path $back 'app'))
            [IO.File]::WriteAllText((Join-Path $back 'hotpl8.cmd'),$shim);[IO.File]::WriteAllText((Join-Path $back 'app\hotpl8.cmd'),$changes[0][0])
            Use-Fake @{HOTPL8_TEST_NATIVE_OUTPUT='';HOTPL8_TEST_NATIVE_EXIT='7'}
            $result=Invoke-Typed ('"'+(Join-Path $back 'hotpl8.cmd')+'" status -AsJson') @{PATH=$stub+';'+$env:PATH}
            Assert ($result.exitCode -eq 7 -and ((Get-Calls) -join ';') -ceq ('-NoProfile|-ExecutionPolicy|Bypass|-File|'+(Join-Path $back 'app\hotpl8.ps1')+'|status|-AsJson')) ([string]$result.exitCode+' '+((Get-Calls) -join ';')+' '+$result.errors)
            foreach($name in $names){[Environment]::SetEnvironmentVariable($name,'')}
            Set-Reader $real
        }
        Check 'the launcher prints what PowerShell printed, byte for byte' {
            $launcher='"'+(Join-Path $release 'hotpl8.cmd')+'"';$slow='"'+$desktop+'" -NoProfile -ExecutionPolicy Bypass -File "'+$entry+'"'
            # Windows PowerShell writes a file or a pipe in the console's code page, which holds part of these labels.
            Assert ((Invoke-Reader @('status','--root',$release,'--state',$farState)).output -cmatch '[^\x00-\x7f]') 'the labels are plain'
            foreach($words in @(('status -StateDirectory "'+$farState+'"'),('Explain -statedirectory "'+$farState+'"'),('explain -StateDirectory "'+$farState+'" -AsJson'))){
                $got=Assert-SameStart $words {Invoke-Typed ($launcher+' '+$words)} {Invoke-Typed ($slow+' '+$words)}
                Assert ($got.exitCode -eq 0 -and $got.errors -eq '' -and $got.output.EndsWith("`r`n")) ($words+': '+$got.exitCode+' '+$got.errors)
            }
            # The dashboard's frame is drawn with such characters whatever the labels are.
            $frames=@{}
            foreach($words in @(('watch -StateDirectory "'+$farState+'"'),('NYAN -statedirectory "'+$farState+'" -NoColor -ReducedMotion'),('-StateDirectory "'+$state+'"'),('watch -StateDirectory "'+$state+'" -PreviewPolicy "'+$previewPolicy+'"'))){
                $got=Assert-SameStart $words {Invoke-Typed ($launcher+' '+$words)} {Invoke-Typed ($slow+' '+$words)}
                Assert ($got.exitCode -eq 0 -and $got.errors -eq '' -and $got.output.EndsWith("`r`n") -and $got.output.Contains('hotpl8') -and -not $got.output.Contains([string][char]27)) ($words+': '+$got.exitCode+' '+$got.errors+$got.output)
                Assert ($got.output.Contains('hotpl8 / nyan') -eq $words.StartsWith('NYAN')) ($words+': '+$got.output)
                $frames[$words]=$got.output
            }
            Assert (@($frames.Values|Select-Object -Unique).Count -eq 4) 'two of the four frames are one frame'
            $words='status -StateDirectory "'+$emptyState+'"'
            $got=Assert-SameStart $words {Invoke-Typed ($launcher+' '+$words)} {Invoke-Typed ($slow+' '+$words)}
            Assert ($got.exitCode -eq 1 -and $got.output -eq '' -and $got.errors -ceq $noPolicy) ($words+': '+$got.exitCode+' '+$got.errors)
        }
        Check 'the launcher starts PowerShell with the words the reader leaves to it, and only then' {
            $launcher='"'+(Join-Path $release 'hotpl8.cmd')+'"';$started='-NoProfile|-ExecutionPolicy|Bypass|-File|'+$entry
            $path=@{SystemRoot=$stubRoot}
            Use-Fake @{HOTPL8_TEST_NATIVE_OUTPUT='';HOTPL8_TEST_NATIVE_EXIT='99'};Set-Reader $real
            foreach($words in @('version',('status -StateDirectory "'+$state+'"'),('Explain -asjson -statedirectory "'+$state+'"'))){
                $result=Invoke-Typed ($launcher+' '+$words) $path
                Assert ($result.exitCode -eq 0 -and $result.errors -eq '' -and $result.output.Length -gt 0 -and -not (Get-Calls).Count) ($words+': '+$result.exitCode+' '+$result.errors+((Get-Calls) -join ';'))
            }
            $result=Invoke-Typed ($launcher+' status -StateDirectory "'+$emptyState+'"') $path
            Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -ceq $noPolicy -and -not (Get-Calls).Count) ([string]$result.exitCode+' '+$result.errors)
            # Everything else is PowerShell's, in the same words, and ends as PowerShell ended.
            foreach($pair in @(@('refresh -Slot main','|refresh|-Slot|main'),@(('status -NoColor -StateDirectory "'+$state+'"'),('|status|-NoColor|-StateDirectory|'+$state)),@('',''))){
                [IO.File]::WriteAllText($log,'')
                $result=Invoke-Typed ($launcher+' '+$pair[0]) $path
                Assert ($result.exitCode -eq 99 -and $result.output -eq '' -and ((Get-Calls) -join ';') -ceq ($started+$pair[1])) ($pair[0]+': '+$result.exitCode+' '+((Get-Calls) -join ';'))
            }
            # So is a copy with no reader: the entry says what is missing.
            Set-Reader '';[IO.File]::WriteAllText($log,'')
            $result=Invoke-Typed ($launcher+' version') $path
            Assert ($result.exitCode -eq 99 -and ((Get-Calls) -join ';') -ceq ($started+'|version')) ([string]$result.exitCode+' '+((Get-Calls) -join ';'))
            # A reader ends with 0 for an answer and 1 for a refusal. Any other status, a crash
            # among them, is no answer of its own, and PowerShell is asked.
            foreach($status in 0,1,2,64,255,-1,-1073740791){
                Use-Fake @{HOTPL8_TEST_NATIVE_EXIT=[string]$status}
                $result=Invoke-Typed ($launcher+' refresh') $path
                $asked=if($status -in 0,1){@('user|refresh')}else{@('user|refresh',($started+'|refresh'))}
                Assert ($result.exitCode -eq $status -and $result.output -ceq ("native-sentinel`n"*$asked.Count) -and ((Get-Calls) -join ';') -ceq ($asked -join ';')) ([string]$status+': '+$result.exitCode+' '+((Get-Calls) -join ';'))
            }
            foreach($name in $names){[Environment]::SetEnvironmentVariable($name,'')}
            Set-Reader $real
        }
        Check 'a file called powershell in the current folder is not what a launcher starts' {
            # cmd, like everything that starts programs its way, looks for a bare name in the
            # current directory before PATH. A repository or a download can hold a file of that
            # name, and hotpl8 is typed in such folders all day.
            $folder=Join-Path $lab 'someone elses folder';[void][IO.Directory]::CreateDirectory($folder)
            $taken=Join-Path $folder 'taken'
            foreach($name in 'powershell.cmd','powershell.bat'){[IO.File]::WriteAllText((Join-Path $folder $name),"@echo taken> `"%~dp0taken`"`r`n@exit /b 66`r`n")}
            # The variable that turns that search off is a setting of the user's, not ours.
            $without=@('NoDefaultCurrentDirectoryInExePath')
            # The file is one cmd would start: a bare name typed in that folder starts it.
            $result=Invoke-Typed 'powershell -NoProfile' @{} $folder $without
            Assert ($result.exitCode -eq 66 -and [IO.File]::Exists($taken)) ('the file in the current folder was not started: '+$result.exitCode)
            [IO.File]::Delete($taken)
            $doors=Join-Path $lab 'managed doors';[void][IO.Directory]::CreateDirectory($doors)
            foreach($pair in @(@('delivery/hotpl8.cmd','hotpl8.cmd'),@('delivery/launch2.cmd','launch2.cmd'))){[IO.File]::Copy((Join-Path $root $pair[0]),(Join-Path $doors $pair[1]))}
            Use-Fake @{HOTPL8_TEST_NATIVE_OUTPUT='';HOTPL8_TEST_NATIVE_EXIT='99'};Set-Reader ''
            foreach($door in @(@((Join-Path $release 'hotpl8.cmd'),('-NoProfile|-ExecutionPolicy|Bypass|-File|'+$entry+'|refresh|-Slot|main')),@((Join-Path $doors 'hotpl8.cmd'),('-NoProfile|-ExecutionPolicy|Bypass|-File|'+(Join-Path $doors 'launch.ps1')+'|-Entry|hotpl8|refresh|-Slot|main')))){
                [IO.File]::WriteAllText($log,'')
                $result=Invoke-Typed ('"'+$door[0]+'" refresh -Slot main') @{SystemRoot=$stubRoot} $folder $without
                Assert ($result.exitCode -eq 99 -and -not [IO.File]::Exists($taken) -and ((Get-Calls) -join ';') -ceq $door[1]) ($door[0]+': exit '+$result.exitCode+', taken '+[IO.File]::Exists($taken)+', '+((Get-Calls) -join ';'))
                # With no SystemRoot the path would begin at the current drive: nothing is started.
                [IO.File]::WriteAllText($log,'')
                $result=Invoke-Typed ('"'+$door[0]+'" refresh -Slot main') @{} $folder ($without+@('SystemRoot'))
                Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -ceq ("HotPl8: SystemRoot is not set, so Windows PowerShell cannot be found.`r`n") -and -not [IO.File]::Exists($taken) -and -not (Get-Calls).Count) ($door[0]+' without SystemRoot: exit '+$result.exitCode+' <'+$result.errors+'>')
            }
            foreach($name in $names){[Environment]::SetEnvironmentVariable($name,'')}
            Set-Reader $real
        }
        Check 'an installation that updates itself answers from the release in force' {
            # As delivery/setup.py lays one out: the launcher, the reader beside it, and releases.
            $managed=Join-Path $lab 'managed';$inForce=Join-Path $managed ('releases\'+$fixtureSha)
            [void][IO.Directory]::CreateDirectory((Join-Path $managed 'releases'))
            Copy-Item -LiteralPath $release -Destination $inForce -Recurse
            foreach($pair in @(@('delivery/hotpl8.cmd','hotpl8.cmd'),@('delivery/launch2.cmd','launch2.cmd'),@('delivery/launch.ps1','launch.ps1'),@($relative,'hotpl8-native.exe'))){[IO.File]::Copy((Join-Path $release $pair[0]),(Join-Path $managed $pair[1]))}
            Write-Hotpl8Text (Join-Path $managed 'delivery.json') (@{stateDirectory=$state}|ConvertTo-Json) -NoBom
            $point={param($Release) Write-Hotpl8Text (Join-Path $managed 'current.json') ([ordered]@{protocol=1;sha=$fixtureSha;release=$Release}|ConvertTo-Json) -NoBom}
            & $point ('releases/'+$fixtureSha)
            $script=Join-Path $managed 'launch.ps1'
            $launcher='"'+(Join-Path $managed 'hotpl8.cmd')+'"';$slow='"'+$desktop+'" -NoProfile -ExecutionPolicy Bypass -File "'+$script+'" -Entry hotpl8'
            # The state directory is the installation's, whatever the caller's environment names.
            $path=@{SystemRoot=$stubRoot;HOTPL8_STATE_DIRECTORY=$emptyState}
            Use-Fake @{HOTPL8_TEST_NATIVE_OUTPUT='';HOTPL8_TEST_NATIVE_EXIT='99'};Set-Reader $real
            $result=Invoke-Typed ($launcher+' version') $path
            Assert ($result.exitCode -eq 0 -and $result.errors -eq '' -and $result.output -ceq ($version+' main '+$fixtureSha.Substring(0,12)+$line) -and -not (Get-Calls).Count) ([string]$result.exitCode+' '+$result.output+$result.errors)
            foreach($words in 'status','explain -AsJson'){
                $got=Assert-SameStart $words {Invoke-Typed ($launcher+' '+$words) $path} {Invoke-Typed ($slow+' '+$words)}
                Assert ($got.exitCode -eq 0 -and $got.errors -eq '' -and -not (Get-Calls).Count) ($words+': '+$got.exitCode+' '+$got.errors+((Get-Calls) -join ';'))
            }
            # A launcher that keeps no copy beside it names the installation to the release's own
            # program, as a Mac's does: the same answer, and 64 for what is PowerShell's.
            $named='"'+(Join-Path $inForce $relative)+'" ask "'+$managed+'"'
            $result=Invoke-Typed ($named+' version -CodexExecutable codex') $path
            Assert ($result.exitCode -eq 0 -and $result.errors -eq '' -and $result.output -ceq ($version+' main '+$fixtureSha.Substring(0,12)+$line) -and -not (Get-Calls).Count) ('named: '+$result.exitCode+' '+$result.output+$result.errors)
            foreach($words in 'refresh -Slot main','status -Live',''){
                $result=Invoke-Typed ($(if($words){$named+' '+$words}else{'"'+(Join-Path $inForce $relative)+'" ask'})) $path
                Assert ($result.exitCode -eq 64 -and $result.output -eq '' -and $result.errors -eq '' -and -not (Get-Calls).Count) ('named '+$words+': '+$result.exitCode+' '+$result.output+$result.errors)
            }
            # Everything else goes to launch.ps1 in the same words.
            $result=Invoke-Typed ($launcher+' refresh -Slot main') $path
            Assert ($result.exitCode -eq 99 -and ((Get-Calls) -join ';') -ceq ('-NoProfile|-ExecutionPolicy|Bypass|-File|'+$script+'|-Entry|hotpl8|refresh|-Slot|main')) ([string]$result.exitCode+' '+((Get-Calls) -join ';'))
            # launch2.cmd hands launch.ps1 whole words, a word's own double quotes and an empty
            # word among them. (The stand-in PowerShell here never runs launch.ps1 itself; the
            # next Check does.)
            [IO.File]::WriteAllText($log,'')
            $result=Invoke-Typed ($launcher+' agent -RequestJson "{\"a\":\"b c\"}" -Label "" -Path "C:\x y\\"') $path
            Assert ($result.exitCode -eq 99 -and ((Get-Calls) -join ';') -ceq ('-NoProfile|-ExecutionPolicy|Bypass|-File|'+$script+'|-Entry|hotpl8|agent|-RequestJson|{"a":"b c"}|-Label||-Path|C:\x y\')) ([string]$result.exitCode+' '+((Get-Calls) -join ';'))
            foreach($name in $names){[Environment]::SetEnvironmentVariable($name,'')}
            # What is out of the ordinary is launch.ps1's to report, in the words it has for it:
            # an update in progress,
            $update=[IO.File]::Open((Join-Path $managed 'runtime.lock'),'OpenOrCreate','ReadWrite','None')
            try{$result=Invoke-Typed ($launcher+' status')}finally{$update.Dispose()}
            Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors.Contains('HotPl8 is updating; retry shortly.')) ([string]$result.exitCode+' '+$result.output+$result.errors)
            # a pointer that names no release,
            & $point 'releases/other'
            $result=Invoke-Typed ($launcher+' status')
            Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors.Contains('Invalid installed release pointer.')) ([string]$result.exitCode+' '+$result.output+$result.errors)
            & $point ('releases/'+$fixtureSha)
            # and a release whose reader does not start.
            [IO.File]::Delete((Join-Path $inForce $relative))
            $result=Invoke-Typed ($launcher+' status')
            Assert ($result.exitCode -eq 1 -and $result.output -eq '' -and $result.errors -ceq $noReader) ([string]$result.exitCode+' '+$result.output+$result.errors)
        }
        Check 'launch.ps1 hands the release every word whole, and a caller in the session its output' {
            # Under the real Windows PowerShell 5.1, against a release whose entry repeats each
            # word it got, the folder it runs in, and ends 7. Windows PowerShell 5.1 once handed
            # `agent -RequestJson '{"a":1}'` on as {a:1} and dropped an empty word.
            $own=Join-Path $lab 'own launch';$sha='b'*40;$inForce=Join-Path $own ('releases\'+$sha)
            [void][IO.Directory]::CreateDirectory($inForce);[void][IO.Directory]::CreateDirectory((Join-Path $own 'app'))
            [IO.File]::Copy((Join-Path $root 'delivery/launch.ps1'),(Join-Path $own 'launch.ps1'))
            Write-Hotpl8Text (Join-Path $own 'delivery.json') (@{stateDirectory=$state}|ConvertTo-Json) -NoBom
            Write-Hotpl8Text (Join-Path $own 'current.json') ([ordered]@{protocol=1;sha=$sha;release='releases/'+$sha}|ConvertTo-Json) -NoBom
            Write-Hotpl8Text (Join-Path $inForce 'hotpl8.ps1') ((@('foreach($word in $args){''<''+$word+''>''}','''in ''+(Get-Location).Path','exit 7') -join "`r`n")+"`r`n")
            # What delivery/setup.py writes for the app path that scheduled tasks and shortcuts name.
            Write-Hotpl8Text (Join-Path $own 'app\hotpl8.ps1') ("& (Join-Path (Split-Path `$PSScriptRoot -Parent) 'launch.ps1') -Entry hotpl8 @args`nexit `$LASTEXITCODE`n") -NoBom
            # Started as a program, from a command line that holds each word whole.
            $words=@('agent','-RequestJson','{"a":"b c"}','-Label','','-Path','C:\x y\','%PATH%','a\\"b')
            $result=Invoke-Hotpl8NativeProcess $desktop (@('-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $own 'launch.ps1'))+$words)
            $want=(@($words|ForEach-Object{'<'+$_+'>'})+@('in '+(Get-Location).Path)) -join "`r`n"
            Assert ($result.exitCode -eq 7 -and $result.errors -eq '' -and $result.output.TrimEnd() -ceq $want) ('started: '+$result.exitCode+' <'+$result.output+'> <'+$result.errors+'>')
            # Called in a PowerShell session through the app path: the release's output is the
            # caller's to keep, it runs in the caller's folder, and nothing is left in the session.
            $caller=Join-Path $lab 'caller.ps1'
            Write-Hotpl8Text $caller ((@('param($Shim,$From)','Set-Location -LiteralPath $From','$out=& $Shim agent -RequestJson ''{"a":"b c"}'' -Label ''''','''code ''+$LASTEXITCODE','''kept ''+@($out).Count','$out','''left <''+$env:HOTPL8_LAUNCH_WORDS+''>''') -join "`r`n")+"`r`n")
            $result=Invoke-Hotpl8NativeProcess $desktop @('-NoProfile','-ExecutionPolicy','Bypass','-File',$caller,(Join-Path $own 'app\hotpl8.ps1'),$inForce)
            $want=(@('code 7','kept 6','<agent>','<-RequestJson>','<{"a":"b c"}>','<-Label>','<>',('in '+$inForce),'left <>')) -join "`r`n"
            Assert ($result.exitCode -eq 0 -and $result.errors -eq '' -and $result.output.TrimEnd() -ceq $want) ('in session: '+$result.exitCode+' <'+$result.output+'> <'+$result.errors+'>')
        }
    }
}finally{
    foreach($name in $names){[Environment]::SetEnvironmentVariable($name,$prior[$name])}
    $full=[IO.Path]::GetFullPath($lab)
    if($full.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath())) -and (Split-Path $full -Leaf) -match '^hotpl8-native-test-[a-f0-9]{32}$' -and (Test-Path -LiteralPath $full)){Remove-Item -LiteralPath $full -Recurse -Force}
}
'Native: '+$script:passed+' passed, '+$script:failed+' failed.'
if($script:failed){exit 1}
