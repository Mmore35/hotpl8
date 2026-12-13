# Real child processes with synthetic native auth; no browser, network, or production state.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
foreach($module in @('common','config','diagnostics','management','onboarding','onboarding-native')){. (Join-Path $root ('src/'+$module+'.ps1'))}
. (Join-Path $root 'src/providers/codex.ps1')
$lab=Join-Path ([IO.Path]::GetTempPath()) ('hotpl8-native-fixture-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($lab)
$script:node=(Get-Command node -ErrorAction Stop).Source
$script:nativeFactory=${function:New-Hotpl8OnboardingProcess}
function Resolve-CodexExecutable {return $script:node}
function New-Hotpl8OnboardingProcess($Executable,$Arguments,$AccountHome,$Provider){
    $fixture=if($Provider -eq 'claude'){'onboarding-claude-fixture.mjs'}else{'onboarding-native-fixture.mjs'}
    & $script:nativeFactory $script:node @((Join-Path $PSScriptRoot $fixture)) $AccountHome $Provider
}
# An account's identity is read by the compiled program, which starts the Codex it is given
# and never a script in its place. So the fixture gets a program of its own, which starts
# it with the reader's pipes and CODEX_HOME, and every read here is given that program:
# none is left to find the machine's own Codex.
$script:codex=Join-Path $lab $(if($env:OS -eq 'Windows_NT'){'codex-fixture.exe'}else{'codex-fixture'})
$script:codexFixture=Join-Path $PSScriptRoot 'onboarding-native-fixture.mjs'
if($env:OS -eq 'Windows_NT'){
    $quoted={param($Text) '@"'+$Text.Replace('"','""')+'"'}
    Add-Type -OutputAssembly $script:codex -OutputType ConsoleApplication -TypeDefinition ('public static class CodexFixture { public static int Main() { var start = new System.Diagnostics.ProcessStartInfo('+(& $quoted $script:node)+', "\"" + '+(& $quoted $script:codexFixture)+' + "\""); start.UseShellExecute = false; using (var node = System.Diagnostics.Process.Start(start)) { node.WaitForExit(); return node.ExitCode; } } }')
}else{
    [IO.File]::WriteAllText($script:codex,"#!/bin/sh`nexec '"+$script:node+"' '"+$script:codexFixture+"'`n")
    & chmod 700 $script:codex
    if($LASTEXITCODE -ne 0){throw 'The Codex fixture could not be made runnable.'}
}
$script:readAccount=${function:Read-CodexQuota}
function Read-CodexQuota([string]$AccountHome,[string]$Executable,[int]$TimeoutMs,[string]$WorkingDirectory,[switch]$IdentityOnly){
    & $script:readAccount $AccountHome $script:codex $TimeoutMs $WorkingDirectory -IdentityOnly:$IdentityOnly
}
function Assert($Value,$Message='assertion failed'){if(-not $Value){throw $Message}}
$script:passed=0;$script:failed=0
function Check($Name,[scriptblock]$Body){try{& $Body;$script:passed++;'PASS '+$Name}catch{$script:failed++;'FAIL '+$Name+': '+$_.Exception.Message+' at '+$_.ScriptStackTrace}}
function Fixture($Name,$Options=@{},[switch]$Authenticated){
    $h=Join-Path $lab $Name;[void][IO.Directory]::CreateDirectory($h)
    Write-Hotpl8Text (Join-Path $h 'fixture.json') ($Options|ConvertTo-Json) -NoBom
    if($Authenticated){Write-Hotpl8Text (Join-Path $h 'auth.json') '{"tokens":{"account_id":"workspace-fixture"}}' -NoBom}
    return $h
}
function Operation($Directory,$NativeHome){
    Initialize-Hotpl8Onboarding $Directory
    $op=[pscustomobject]@{schemaVersion=1;id=[guid]::NewGuid().ToString('N');provider='codex';selected=[pscustomobject]@{id='fixture';provider='codex';home=$NativeHome;slot='';label='';enrolled=$false};deviceCode=$false;newAccount=$false;phase='preparing';message='';updatedAt='';handoff=$null;result=$null}
    Save-Hotpl8Onboarding $Directory $op;return $op
}
try{
    Check 'private state directory can be secured again by every later request' {
        # Each onboarding request re-secures its state folder. Windows PowerShell's
        # Set-Acl failed that second pass without SeSecurityPrivilege (non-elevated users).
        $p=Join-Path $lab 'private'
        foreach($pass in 1..2){$null=New-Hotpl8PrivateDirectory $p}
        if($env:OS -eq 'Windows_NT'){
            $acl=Get-Acl -LiteralPath $p
            $rules=@($acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))
            $expected=@([Security.Principal.WindowsIdentity]::GetCurrent().User.Value,'S-1-5-18','S-1-5-32-544')|Sort-Object
            Assert ($acl.AreAccessRulesProtected -and $rules.Count -eq 3) 'inherited or extra access remains'
            Assert ((@($rules|ForEach-Object {$_.IdentityReference.Value})|Sort-Object) -join ',' -eq ($expected -join ',')) 'unexpected principal'
            Assert (-not @($rules|Where-Object {$_.AccessControlType -ne 'Allow' -or $_.FileSystemRights -ne 'FullControl'}).Count)
        }else{
            Assert ((Get-Item -LiteralPath $p).UnixFileMode -eq [IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
        }
    }
    Check 'identity verification succeeds while quota is unavailable and never requests quota' {
        $h=Fixture identity @{quotaFailure=$true} -Authenticated
        $r=Read-CodexQuota $h '' 5000 -IdentityOnly
        Assert ($r.status -eq 'ok' -and $r.identityVerified)
        Assert (-not ((Get-Content (Join-Path $h 'calls.jsonl') -Raw) -match 'rateLimits'))
        $r=Read-CodexQuota $h '' 5000
        Assert ($r.status -eq 'rate_limited')
    }
    Check 'API keys and incomplete identities cannot create subscription capacity' {
        $h=Fixture apikey @{apiKey=$true} -Authenticated
        Assert ((Read-CodexQuota $h '' 5000 -IdentityOnly).status -eq 'subscription_login_required')
        $h=Fixture incomplete @{nullEmail=$true} -Authenticated
        Assert (-not (Read-CodexQuota $h '' 5000 -IdentityOnly).identityVerified)
    }
    Check 'native browser login completion persists in its dedicated home and re-entry skips login' {
        $h=Fixture browser;$d=Join-Path $lab browser-state;$op=Operation $d $h
        $selected=Connect-Hotpl8NativeAccount $d $op
        Assert ($selected.home -eq $h -and (Test-Path (Join-Path $h 'auth.json')))
        $null=Connect-Hotpl8NativeAccount $d $op
        $calls=@(Get-Content (Join-Path $h 'calls.jsonl')|Where-Object {$_ -eq '"account/login/start"'})
        Assert ($calls.Count -eq 1) 're-entry repeated native sign-in'
    }
    Check 'device-code login exposes the native handoff and completion' {
        $h=Fixture device;$d=Join-Path $lab device-state;$op=Operation $d $h;$op.deviceCode=$true
        $null=Connect-Hotpl8NativeAccount $d $op
        Assert ($op.handoff.code -eq 'TEST-ONLY' -and (Test-Path (Join-Path $h 'auth.json')))
    }
    Check 'cancel stops native login without persisting credentials' {
        $h=Fixture cancel;$d=Join-Path $lab cancel-state;$op=Operation $d $h
        Write-Hotpl8Text (Join-Path $h 'fixture.json') (@{cancelPath=((Get-Hotpl8OnboardingPath $d $op.id)+'.cancel')}|ConvertTo-Json) -NoBom
        $null=Connect-Hotpl8NativeAccount $d $op
        Assert (-not (Test-Path (Join-Path $h 'auth.json')))
        Assert ((Get-Content (Join-Path $h 'calls.jsonl') -Raw) -match 'account/login/cancel')
    }
    Check 'duplicate subscription in another home is enrolled once and without quota' {
        $h=Fixture first @{} -Authenticated;$d=Join-Path $lab duplicate-state;$op=Operation $d $h
        Register-Hotpl8OnboardingCodex $d $op
        $h2=Fixture second @{} -Authenticated;$second=Operation $d $h2
        Register-Hotpl8OnboardingCodex $d $second
        $p=Read-Hotpl8Json (Join-Path $d 'policy.json')
        Assert (@($p.codex.slots).Count -eq 1 -and $second.selected.enrolled -and $op.selected.slot -eq $second.selected.slot)
        $second.newAccount=$true
        Complete-Hotpl8OnboardingAccount $d $second
        Assert ($second.phase -eq 'already_connected' -and $second.result.alreadyPresent) 'duplicate must not be announced as a new account'
    }
    Check 'signing in again to an enrolled Claude account that needed sign-in, or renewing one, reconnects it and reads its new end' {
        # The observe-only refresh is a separate process; supply its fresh snapshot instead.
        function Invoke-Hotpl8Process {[pscustomobject]@{exitCode=0;output=''}}
        foreach($case in @(@{status='relogin_required';phase='ready';reconnected=$true},@{status='ok';phase='already_connected';reconnected=$false},@{status='ok';phase='ready';reconnected=$true;renew=$true})){
            $d=Join-Path $lab ('reconnect-'+$case.status+$(if($case.renew){'-renew'}));$op=Operation $d (Join-Path $lab 'unused')
            $policy=Read-Hotpl8Json (Join-Path $d 'policy.json');$policy.prefer=@('1')
            Write-Hotpl8Text (Join-Path $d 'policy.json') ($policy|ConvertTo-Json -Depth 20)
            Write-Hotpl8Text (Join-Path $d 'status.json') (@{slots=@(@{slot='1';status='ok';observedAt=[datetimeoffset]::UtcNow.ToString('o');signInEndsAt='2027-01-12T12:00:00Z'})}|ConvertTo-Json -Depth 8)
            # A renewal is no addition; it asked to sign in again to an account that is fine.
            $op|Add-Member NoteProperty renewId 'claude-1'
            $op.provider='claude';$op.newAccount=-not $case.renew;$op|Add-Member NoteProperty renew ([bool]$case.renew) -Force
            $op|Add-Member NoteProperty candidates @([pscustomobject]@{id='claude-1';provider='claude';label='Claude account 1';home='';slot='1';enrolled=$true;status=$case.status}) -Force
            $op.selected=[pscustomobject]@{id='claude-1';provider='claude';label='Claude account 1';home='';slot='1';enrolled=$false;status='ok'}
            Complete-Hotpl8OnboardingAccount $d $op
            Assert ($op.phase -eq $case.phase -and $op.result.reconnected -eq $case.reconnected -and $op.result.alreadyPresent -ne $case.reconnected) ($case.status+' finished as '+$op.phase)
            if($op.phase -eq 'ready'){Assert (([datetimeoffset]$op.result.signInEndsAt).ToUnixTimeSeconds() -eq ([datetimeoffset]'2027-01-12T12:00:00Z').ToUnixTimeSeconds()) ('sign-in end: '+$op.result.signInEndsAt)}
        }
    }
    Check 'renew checks the selected account before capture and cannot enroll another account' {
        $d=Join-Path $lab 'renew-identity';$op=Operation $d (Join-Path $lab 'unused')
        $op.provider='claude';$op|Add-Member NoteProperty renew $true
        $op|Add-Member NoteProperty renewId 'claude-2'
        $op.selected.slot='2';$op.selected.provider='claude'
        $policy=Read-Hotpl8Json (Join-Path $d 'policy.json');$policy.prefer=@('1','2')
        Write-Hotpl8Text (Join-Path $d 'policy.json') ($policy|ConvertTo-Json -Depth 20)
        $script:inventory=@{schemaVersion=1;activeAccountNumber=1;accounts=@(
            @{number=1;email='first@example.invalid';organizationUuid='org'},
            @{number=2;email='second@example.invalid';organizationUuid='org'},
            @{number=3;email='parked@example.invalid';organizationUuid='org'})}
        function Get-Hotpl8ClaudeExecutable {'fixture'}
        function Resolve-CswapExecutable {'fixture'}
        function Get-CswapReadTimeoutMs {1000}
        function Invoke-Hotpl8Process {[pscustomobject]@{exitCode=0;output=($script:inventory|ConvertTo-Json -Depth 5)}}
        $script:captures=0
        function Invoke-Hotpl8NativeCapture($Executable,$Arguments){
            if($Arguments[0] -eq 'add'){$script:captures++;return [pscustomobject]@{exitCode=0}}
            [pscustomobject]@{exitCode=0;output=($script:identity|ConvertTo-Json)}
        }
        foreach($case in @(
            @{email='first';org='org';active=1},@{email='unknown';org='org';active=1},
            @{email='second';org='other';active=1},@{email='second';org='org';active=2},
            @{email='parked';org='org';active=1;slot='3'})){
            $op.renewId=if($case.slot){'claude-'+$case.slot}else{'claude-2'}
            $op.phase='awaiting_sign_in';$op.handoff=@{url='fixture'}
            $script:identity=@{loggedIn=$true;authMethod='claude.ai';email=($case.email+'@example.invalid');orgId=$case.org}
            $script:inventory.activeAccountNumber=$case.active
            $result=Add-Hotpl8NativeClaudeAccount $d $op
            Assert (-not $result -and $op.phase -eq 'failed' -and -not $op.handoff -and $script:captures -eq 0) 'wrong account reached capture'
        }
        $op.renewId='claude-2';$op.phase='awaiting_sign_in'
        $script:identity.email='second@example.invalid'
        $selected=Add-Hotpl8NativeClaudeAccount $d $op
        Assert ($selected.slot -eq '2' -and $script:captures -eq 1) 'matching identity did not renew'
        $op.selected.slot='3'
        Complete-Hotpl8OnboardingAccount $d $op
        Assert ($op.phase -eq 'failed' -and -not $op.result -and ((Read-Hotpl8Json (Join-Path $d 'policy.json')).prefer -join ',') -eq '1,2') 'renew enrolled a different account'
    }
    Check 'uncertain peer identity preserves candidate without adding capacity' {
        $h=Fixture peer @{} -Authenticated;$d=Join-Path $lab pending-state;$op=Operation $d $h
        Register-Hotpl8OnboardingCodex $d $op
        Remove-Item (Join-Path $h 'auth.json')
        $h2=Fixture pending @{} -Authenticated;$candidate=Operation $d $h2
        $rejected=$false;try{Register-Hotpl8OnboardingCodex $d $candidate}catch{$rejected=$true}
        Assert $rejected
        Assert ((Test-Path (Join-Path $h2 'auth.json')) -and @( (Read-Hotpl8Json (Join-Path $d 'policy.json')).codex.slots).Count -eq 1)
    }
    function ClaudeLogin([string]$Name,$Options=@{}){
        function Get-Hotpl8ClaudeExecutable {return $script:node}
        function Add-Hotpl8NativeClaudeAccount($Directory,$Operation){
            if(Test-Path (Join-Path $Operation.selected.home 'fixture-auth-completed')){return $Operation.selected}
            return $null
        }
        $h=Fixture $Name;$d=Join-Path $lab ($Name+'-state');$op=Operation $d $h;$op.provider='claude';$op.selected.provider='claude'
        Write-Hotpl8Text (Join-Path $h 'fixture.json') ((@{operationPath=(Get-Hotpl8OnboardingPath $d $op.id)}+$Options)|ConvertTo-Json) -NoBom
        try{$selected=Connect-Hotpl8NativeAccount $d $op}catch{
            $detail=Read-Hotpl8Json (Join-Path $h 'fixture-failure.json')
            if($detail){Write-Host ('Synthetic Claude fixture: '+($detail|ConvertTo-Json -Compress -Depth 5))}
            throw
        }
        return [pscustomobject]@{selected=$selected;operation=$op;home=$h;codePath=((Get-Hotpl8OnboardingPath $d $op.id)+'.code')}
    }
    Check 'complete Claude fallback URL is available across pipe chunks before native login exits' {
        $r=ClaudeLogin claude
        Assert ($r.selected -and $r.operation.handoff.url -eq 'https://claude.com/cai/oauth/authorize?fixture=1' -and $r.operation.handoff.kind -eq 'paste_code')
    }
    Check 'the link Claude hands BROWSER reaches the handoff as localUrl, and the shim is gone afterwards' {
        $r=ClaudeLogin claude-local
        $handoff=Get-Content (Join-Path $r.home 'fixture-handoff-1') -Raw|ConvertFrom-Json
        Assert ($handoff.localUrl -ceq 'https://claude.com/cai/oauth/authorize?fixture=1&redirect_uri=http%3A%2F%2Flocalhost%3A54541%2Fcallback&state=s') ('localUrl: '+$handoff.localUrl)
        Assert ($handoff.url -ceq 'https://claude.com/cai/oauth/authorize?fixture=1' -and $handoff.kind -eq 'paste_code') 'the paste link must stay'
        Assert ((Get-Content (Join-Path $r.home 'fixture-message-1') -Raw) -like '*finishes by itself*') 'the wait still asks for a code'
        Assert (-not @(Get-ChildItem -LiteralPath $r.home -Filter 'hotpl8-sign-in*').Count -and -not (Test-Path (Join-Path $r.home 'sign-in.link'))) 'the shim or its link was left behind'
    }
    Check 'without a link from BROWSER the paste link is handed over alone' {
        $r=ClaudeLogin claude-no-browser @{browser='none'}
        $handoff=Get-Content (Join-Path $r.home 'fixture-handoff-1') -Raw|ConvertFrom-Json
        Assert ($r.selected -and $handoff.url -ceq 'https://claude.com/cai/oauth/authorize?fixture=1' -and -not $handoff.localUrl)
        Assert ((Get-Content (Join-Path $r.home 'fixture-message-1') -Raw) -like '*paste the code*') 'the paste instruction is missing'
    }
    Check 'a recorded link is taken only when it returns to localhost' {
        $p=Join-Path $lab 'links.txt'
        foreach($case in @(
            @{text='"https://claude.com/cai/oauth/authorize?a=1&redirect_uri=http%3A%2F%2Flocalhost%3A1234%2Fcallback"';ok=$true},
            @{text='https://claude.ai/oauth/authorize?redirect_uri=http://localhost:99/callback&x=1';ok=$true},
            @{text='https://claude.com/cai/oauth/authorize?redirect_uri=https%3A%2F%2Fplatform.claude.com%2Foauth%2Fcode%2Fcallback';ok=$false},
            @{text='https://evil.example/oauth?redirect_uri=http%3A%2F%2Flocalhost%3A1%2Fcallback';ok=$false},
            @{text='https://claude.com/x?redirect_uri=http%3A%2F%2Flocalhost.evil.example%3A1%2Fcallback';ok=$false})){
            [IO.File]::WriteAllText($p,$case.text+"`r`n")
            Assert ([bool](Read-Hotpl8SignInLink $p) -eq $case.ok) ($case.text+' read wrongly')
        }
    }
    Check 'a pasted Claude code reaches the waiting native login through its open input once' {
        $r=ClaudeLogin claude-paste @{paste='accept'}
        Assert ($r.selected -and $r.operation.handoff.codeReceived) 'code was not relayed'
        Assert ((Get-Content (Join-Path $r.home 'fixture-code-1') -Raw) -ceq 'fixture-code-1#state')
        Assert (-not (Test-Path $r.codePath)) 'relayed code was left on disk'
        Assert (-not ((Get-Content ($r.codePath -replace '\.code$','') -Raw) -match 'fixture-code')) 'code persisted in operation state'
    }
    Check 'a rejected Claude code starts a fresh native login with a new link and says why' {
        $r=ClaudeLogin claude-reject @{paste='reject-once'}
        Assert ($r.selected -and (Get-Content (Join-Path $r.home 'fixture-starts') -Raw).Trim() -eq '2') 'login was not restarted'
        Assert ($r.operation.handoff.url -eq 'https://claude.com/cai/oauth/authorize?fixture=2')
        # A plan refusal happens only in the browser and yields no code, so the wait names it.
        Assert ((Get-Content (Join-Path $r.home 'fixture-message-1') -Raw) -like '*paid plan is required*cancel setup*') 'plan refusal not explained'
        Assert ((Get-Content (Join-Path $r.home 'fixture-message-2') -Raw) -like 'Claude did not accept that code.*earlier sign-in page*') 'restart reason not shown'
    }
    Check 'an incomplete Claude code reopens the same login for another paste' {
        $r=ClaudeLogin claude-incomplete @{paste='incomplete-once'}
        Assert ($r.selected -and (Get-Content (Join-Path $r.home 'fixture-starts') -Raw).Trim() -eq '1') 'login was restarted'
        Assert ((Get-Content (Join-Path $r.home 'fixture-code-1') -Raw) -ceq "fixture-code-1`nfixture-code-1#state") 'second code was not relayed'
        Assert ((Get-Content (Join-Path $r.home 'fixture-reopened-message') -Raw) -like 'That code was incomplete.*') 'incomplete code not reported'
    }
    Check 'detached worker survives the short-lived JSON caller' {
        $d=Join-Path $lab detached
        $shell=(Get-Process -Id $PID).Path
        $psi=New-Object Diagnostics.ProcessStartInfo
        $psi.FileName=$shell;$psi.UseShellExecute=$false
        $argv=@('-NoProfile','-File',(Join-Path $root 'hotpl8.ps1'),'setup','-Provider','claude','-AsJson','-StateDirectory',$d)
        $psi.Arguments=(@($argv|ForEach-Object{ConvertTo-NativeArgument $_}) -join ' ')
        $psi.RedirectStandardInput=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
        # Dependency discovery stops before any native account access or installation.
        $psi.EnvironmentVariables['PATH']=''
        foreach($key in @('HOME','USERPROFILE')){$psi.EnvironmentVariables[$key]=$lab}
        $psi.EnvironmentVariables.Remove('HOTPL8_NATIVE_BIN')
        # Cold Windows PowerShell/compiler startup can exceed 15 seconds on CI.
        # The separate held-worker check below proves response-pipe independence.
        $elapsed=[Diagnostics.Stopwatch]::StartNew()
        $r=Invoke-Hotpl8ProcessInfo $psi 90000
        Write-Host ('JSON onboarding caller elapsed: '+[math]::Round($elapsed.Elapsed.TotalSeconds,1)+'s')
        Assert ($r.exitCode -eq 0) 'JSON caller did not exit promptly'
        $response=$r.output|ConvertFrom-Json
        $path=Get-Hotpl8OnboardingPath $d $response.operationId
        $clock=[Diagnostics.Stopwatch]::StartNew();$released=$false
        do{
            Start-Sleep -Milliseconds 200
            $saved=Read-Hotpl8Json $path
            if($saved.phase -eq 'needs_install_authorization'){
                $probe=$null
                try{$probe=[IO.File]::Open(($path+'.worker'),'Open','ReadWrite','None');$released=$true}catch{}finally{if($probe){$probe.Dispose()}}
            }
        }while(-not $released -and $clock.Elapsed.TotalSeconds -lt 30)
        Assert ($released -and $saved.phase -eq 'needs_install_authorization') 'worker did not finish after its parent exited'
    }
    if($env:OS -eq 'Windows_NT'){
        Check 'detached Windows worker releases caller pipes and supports native UTF-8 JSON transport' {
            $h=Fixture detached-native @{} -Authenticated
            $child=Join-Path $lab 'detached-native.ps1';$result=Join-Path $lab 'detached-native.json'
            $release=Join-Path $lab 'release-worker';$ended=Join-Path $lab 'worker-ended'
            Write-Hotpl8Text $child @'
param($Root,$Codex,$AccountHome,$Result,$Release,$Ended)
$ErrorActionPreference='Stop'
. (Join-Path $Root 'src/common.ps1')
. (Join-Path $Root 'src/providers/codex.ps1')
$read=Read-CodexQuota $AccountHome $Codex 12000 -IdentityOnly
Write-Hotpl8Text $Result (@{status=$read.status;verified=[bool]$read.identityVerified}|ConvertTo-Json) -NoBom
# Stay alive until the test has consumed the caller's response and releases us.
$clock=[Diagnostics.Stopwatch]::StartNew()
while(-not (Test-Path $Release) -and $clock.Elapsed.TotalSeconds -lt 150){Start-Sleep -Milliseconds 100}
Write-Hotpl8Text $Ended 'done' -NoBom
'@ -NoBom
            $argv=@('-NoProfile','-File',$child,'-Root',$root,'-Codex',$script:codex,'-AccountHome',$h,'-Result',$result,'-Release',$release,'-Ended',$ended)
            $workerArguments=(@($argv|ForEach-Object{ConvertTo-NativeArgument $_})) -join ' '
            $parent=Join-Path $lab 'worker-caller.ps1'
            $argumentsPath=Join-Path $lab 'worker-arguments.json'
            Write-Hotpl8Text $argumentsPath (@{arguments=$workerArguments}|ConvertTo-Json) -NoBom
            Write-Hotpl8Text $parent @'
param($Root,$ArgumentsPath)
$ErrorActionPreference='Stop'
. (Join-Path $Root 'src/common.ps1')
. (Join-Path $Root 'src/onboarding-process.ps1')
Start-Hotpl8WindowsWorker (Get-Process -Id $PID).Path (Read-Hotpl8Json $ArgumentsPath).arguments
[Console]::Write('{"started":true}')
'@ -NoBom
            $psi=New-Object Diagnostics.ProcessStartInfo
            $psi.FileName=(Get-Process -Id $PID).Path;$psi.UseShellExecute=$false
            $psi.Arguments=(@(@('-NoProfile','-File',$parent,'-Root',$root,'-ArgumentsPath',$argumentsPath)|ForEach-Object{ConvertTo-NativeArgument $_})) -join ' '
            $psi.RedirectStandardInput=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
            try{
                $response=Invoke-Hotpl8ProcessInfo $psi 90000
                Assert ($response.exitCode -eq 0 -and ($response.output|ConvertFrom-Json).started) 'caller response unavailable while worker lives'
                $clock=[Diagnostics.Stopwatch]::StartNew()
                while(-not (Test-Path $result) -and $clock.Elapsed.TotalSeconds -lt 30){Start-Sleep -Milliseconds 200}
                Assert (Test-Path $result) 'detached native worker did not return a result'
                Assert (-not (Test-Path $ended)) 'worker ended before caller independence was established'
                $read=Read-Hotpl8Json $result
                Assert ($read.status -eq 'ok' -and $read.verified) ('detached native transport: '+$read.status)
            }finally{
                Write-Hotpl8Text $release 'release' -NoBom
                $clock=[Diagnostics.Stopwatch]::StartNew()
                while(-not (Test-Path $ended) -and $clock.Elapsed.TotalSeconds -lt 10){Start-Sleep -Milliseconds 100}
            }
        }
    }
    Check 'bounded process capture rejects excessive output and timeout' {
        $shell=(Get-Process -Id $PID).Path
        foreach($case in @(@{command="[Console]::Write(('x'*1100000))";budget=10000},@{command='Start-Sleep -Seconds 30';budget=500})){
            $psi=& $script:nativeFactory $shell @('-NoProfile','-Command',$case.command) '' claude
            $rejected=$false;try{$null=Invoke-Hotpl8ProcessInfo $psi $case.budget}catch{$rejected=$true}
            Assert $rejected
        }
    }
}finally{Remove-Item -LiteralPath $lab -Recurse -Force}
'Native onboarding: '+$script:passed+' passed, '+$script:failed+' failed.'
if($script:failed){exit 1}
