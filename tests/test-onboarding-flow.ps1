# Offline first-account and recovery contracts; every native operation is replaced by a fixture.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
foreach($module in @('common','config','diagnostics','management','onboarding','onboarding-native','onboarding-install','onboarding-ui','agent-api','mcp')){. (Join-Path $root ('src/'+$module+'.ps1'))}
. (Join-Path $root 'src/providers/codex.ps1')
$lab=Join-Path ([IO.Path]::GetTempPath()) ('hotpl8-onboarding-flow-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($lab)
$script:passed=0;$script:failed=0;$script:captures=0;$script:workers=0;$script:installs=0;$script:logins=0;$script:completed=0
function Assert($Value,$Message='assertion failed'){if(-not $Value){throw $Message}}
function Check($Name,[scriptblock]$Body){try{& $Body;$script:passed++;'PASS '+$Name}catch{$script:failed++;'FAIL '+$Name+': '+$_.Exception.Message+' at '+$_.ScriptStackTrace}}
function Reject([scriptblock]$Body){$rejected=$false;try{& $Body|Out-Null}catch{$rejected=$true};Assert $rejected 'expected rejection'}
function Start-Hotpl8OnboardingWorker {$script:workers++}
function Get-Hotpl8OnboardingDependencies($Provider){if($script:missing){'fixture-tool'}}
$script:realCandidates=${function:Get-Hotpl8OnboardingCandidates}
function Get-Hotpl8OnboardingCandidates($Directory,$Provider){@($script:candidates|Where-Object provider -EQ $Provider)}
function Install-Hotpl8OnboardingDependencies {$script:installs++;$script:missing=$false}
function Add-Hotpl8NativeClaudeAccount {$script:captures++;return $null}
function Connect-Hotpl8NativeAccount($Directory,$Operation){$script:logins++;return [pscustomobject]@{id='signed-in';provider=$Operation.provider;home=(Join-Path $Directory 'native');slot='new';label='Fixture';status='ok';enrolled=$false}}
function Complete-Hotpl8OnboardingAccount($Directory,$Operation){
    $script:completed++
    if($script:transient){throw 'synthetic temporary failure'}
    $Operation.result=[pscustomobject]@{enrolled=$true;slot='new';observed=$true;status='observed'}
    Set-Hotpl8OnboardingPhase $Directory $Operation ready 'Account connected.'
}
function BeginFixture([string]$Name,[string]$Provider='codex',[switch]$NewAccount){
    $script:directory=Join-Path $lab $Name
    $script:candidates=@();$script:missing=$false;$script:transient=$false
    return Invoke-Hotpl8Onboarding $script:directory begin '' $Provider -NewAccount:$NewAccount
}
function RunFixture($Result){Invoke-Hotpl8OnboardingWorker $script:directory $Result.operationId;Invoke-Hotpl8Onboarding $script:directory status $Result.operationId}
function Candidate([string]$Id,[bool]$Enrolled=$false,[string]$Provider='codex',[bool]$Parked=$false){
    [pscustomobject]@{id=$Id;provider=$Provider;home=(Join-Path $lab $Id);slot=$Id;label=('Fixture '+$Id);enrolled=$Enrolled;parked=$Parked;status='ok'}
}
try{
    Check 'zero-state creates the default policy and asks only for provider' {
        $r=BeginFixture empty ''; $r=RunFixture $r
        Assert ($r.phase -eq 'needs_provider' -and $r.humanRequired)
        $p=Read-Hotpl8Json (Join-Path $script:directory 'policy.json')
        Assert ($p.mode -eq 'automate' -and $p.switchEnabled -eq $true -and $p.warm -eq $false -and $p.probeEnabled -eq $false)
    }
    Check 'first setup offers warming, and only a yes turns it on' {
        $where=Join-Path $lab warming;[void][IO.Directory]::CreateDirectory($where);$path=Join-Path $where 'policy.json'
        $policy=Read-Hotpl8Json (Join-Path $root 'policy.example.json');$policy.prefer=@(1)
        Write-Hotpl8Text $path ($policy|ConvertTo-Json -Depth 24);$before=(Get-FileHash $path).Hash
        $asked=@{count=0;answer=''}
        foreach($answer in @('','n','yes')){$asked.answer=$answer;[void]@(Request-Hotpl8Warming $where {$asked.count++;$asked.answer})}
        Assert ($asked.count -eq 3 -and (Get-FileHash $path).Hash -eq $before) 'only y may change the policy'
        $asked.answer='y';$text=@(Request-Hotpl8Warming $where {$asked.count++;$asked.answer}) -join ' '
        $saved=Read-Hotpl8Json $path
        Assert ($saved.warm -eq $true -and $saved.mode -eq 'automate' -and $saved.switchEnabled -eq $true -and $text.Contains('Warming is on'))
        [void]@(Request-Hotpl8Warming $where {$asked.count++;$asked.answer})
        Assert ($asked.count -eq 4) 'warming already on must not be asked again'
    }
    Check 'warming is not offered where it could not take effect' {
        $asked=@{count=0}
        foreach($case in @('codex-only','monitor','switching-off')){
            $where=Join-Path $lab ('warming-'+$case);[void][IO.Directory]::CreateDirectory($where);$path=Join-Path $where 'policy.json'
            $policy=Read-Hotpl8Json (Join-Path $root 'policy.example.json')
            if($case -eq 'codex-only'){$policy.codex.slots=@([pscustomobject]@{id='main';home=(Join-Path $lab 'native')})}else{$policy.prefer=@(1)}
            if($case -eq 'monitor'){$policy.mode='monitor'}
            if($case -eq 'switching-off'){$policy.switchEnabled=$false}
            Write-Hotpl8Text $path ($policy|ConvertTo-Json -Depth 24);$before=(Get-FileHash $path).Hash
            $text=@(Request-Hotpl8Warming $where {$asked.count++;'y'})
            Assert (-not $text.Count -and (Get-FileHash $path).Hash -eq $before) $case
        }
        Assert ($asked.count -eq 0)
    }
    function AllowanceFixture([string]$Name,[scriptblock]$Shape={param($policy)}){
        $where=Join-Path $lab ('allowance-'+$Name);[void][IO.Directory]::CreateDirectory($where)
        $policy=[pscustomobject]@{schemaVersion=2;mode='automate';codex=[pscustomobject]@{
            slots=@([pscustomobject]@{id='work';home=(Join-Path $where 'work')},[pscustomobject]@{id='spare';home=(Join-Path $where 'spare')})
            prefer=@('work','spare');reserve=@('spare');margin5h=25;margin7d=20;margin7dWork=5
            critical=[pscustomobject]@{dwellSeconds=600}}}
        & $Shape $policy
        Write-Hotpl8Text (Join-Path $where 'policy.json') ($policy|ConvertTo-Json -Depth 24)
        return $where
    }
    function AllowanceState([string]$Where){(Get-Hotpl8Allowance (Read-Hotpl8Json (Join-Path $Where 'policy.json'))).state}
    Check 'setup offers the remaining allowance, and only 1 changes the policy' {
        $where=AllowanceFixture offered;$path=Join-Path $where 'policy.json';$original=[IO.File]::ReadAllText($path);$before=(Get-FileHash $path).Hash
        $asked=@{count=0;answer=''}
        foreach($answer in @('','2','y','yes')){$asked.answer=$answer;[void]@(Request-Hotpl8Allowance $where codex {$asked.count++;$asked.answer})}
        Assert ($asked.count -eq 4 -and (Get-FileHash $path).Hash -eq $before) 'only 1 may change the policy'
        $text=@(Request-Hotpl8Allowance $where codex {$asked.count++;'1'}) -join ' '
        $saved=Read-Hotpl8Json $path
        Assert ($saved.codex.critical.enabled -eq $true -and $saved.codex.critical.enterPercent -eq 25 -and $saved.codex.critical.exitPercent -eq 30 -and $saved.codex.critical.drainToZero -eq $true) 'the emergency settings were not saved'
        Assert ($saved.codex.critical.dwellSeconds -eq 600 -and $saved.codex.margin5h -eq 25 -and $saved.codex.margin7d -eq 20 -and $saved.codex.margin7dWork -eq 5 -and @($saved.codex.reserve)[0] -eq 'spare') 'another setting changed'
        Assert ([IO.File]::ReadAllText((Join-Path $where 'policy.previous.json')) -ceq $original) 'the earlier policy was not kept'
        Assert ($text.Contains('5-hour allowance and 5% of its week') -and $text.Contains('now uses its remaining allowance') -and $text.Contains('critical.enabled to false')) $text
        $enabled=(Get-FileHash $path).Hash
        $text=@(Request-Hotpl8Allowance $where codex {$asked.count++;'1'})
        Assert ($asked.count -eq 5 -and -not $text.Count -and (Get-FileHash $path).Hash -eq $enabled) 'nothing is asked once the allowance is used'
        # Undone as setup says to, the same choice is offered again.
        $saved.codex.critical.enabled=$false;Write-Hotpl8Text $path ($saved|ConvertTo-Json -Depth 24)
        Assert ((AllowanceState $where) -eq 'offer') 'undo left nothing to choose'
    }
    Check 'setup run again on connected accounts offers before any sign-in' {
        $where=AllowanceFixture revisit;$path=Join-Path $where 'policy.json';$before=(Get-FileHash $path).Hash
        $asked=@{questions=@();answers=@()}
        $ask={param($question) $asked.questions+=$question;$next,$rest=$asked.answers;$asked.answers=@($rest);$next}
        $asked.answers=@('','');$went=''
        $text=@(Show-Hotpl8AllowanceChoice $where codex ([ref]$went) $ask) -join ' '
        Assert ($went -eq 'done' -and $asked.questions.Count -eq 2 -and (Get-FileHash $path).Hash -eq $before) $went
        Assert ($text.Contains('Current limits kept.') -and $text.Contains('hotpl8 add -Provider codex')) $text
        $asked.answers=@('1','y');$went=''
        [void]@(Show-Hotpl8AllowanceChoice $where codex ([ref]$went) $ask)
        Assert ($went -eq 'connect' -and (Read-Hotpl8Json $path).codex.critical.drainToZero -eq $true) $went
        # Nothing left to choose, another provider, or no policy yet: setup goes on as before.
        $asked.questions=@();$went=''
        foreach($case in @(@($where,'codex'),@($where,'claude'),@((Join-Path $lab 'allowance-none'),'codex'))){[void]@(Show-Hotpl8AllowanceChoice $case[0] $case[1] ([ref]$went) $ask)}
        Assert ($went -eq '' -and $asked.questions.Count -eq 0) $went
    }
    Check 'chosen emergency settings, other providers and a changed policy are left alone' {
        $asked=@{count=0}
        $custom=AllowanceFixture custom {param($policy) $policy.codex.critical=[pscustomobject]@{enabled=$true}};$path=Join-Path $custom 'policy.json';$before=(Get-FileHash $path).Hash
        $text=@(Request-Hotpl8Allowance $custom codex {$asked.count++;'1'}) -join ' '
        Assert ($asked.count -eq 0 -and (Get-FileHash $path).Hash -eq $before -and $text.Contains('left as they are')) $text
        $offered=AllowanceFixture other;$path=Join-Path $offered 'policy.json';$before=(Get-FileHash $path).Hash
        $text=@(Request-Hotpl8Allowance $offered claude {$asked.count++;'1'})
        Assert ($asked.count -eq 0 -and -not $text.Count -and (Get-FileHash $path).Hash -eq $before) 'a Claude setup asked about Codex'
        Reject {Request-Hotpl8Allowance $offered codex {$edited=Read-Hotpl8Json $path;$edited.codex.margin5h=10;Write-Hotpl8Text $path ($edited|ConvertTo-Json -Depth 24);'1'}}
        $kept=Read-Hotpl8Json $path
        Assert ($kept.codex.margin5h -eq 10 -and $null -eq $kept.codex.critical.enabled) 'a change made while asking was written over'
    }
    Check 'the allowance choice saves in a version 3 policy and versions a legacy one only on 1' {
        $three=AllowanceFixture three {param($policy)
            $part=$policy.codex;$policy.PSObject.Properties.Remove('codex');$policy.schemaVersion=3
            $policy|Add-Member NoteProperty providers ([pscustomobject]@{codex=$part})}
        [void]@(Request-Hotpl8Allowance $three codex {'1'})
        $saved=Read-Hotpl8Json (Join-Path $three 'policy.json')
        Assert ($saved.schemaVersion -eq 3 -and $saved.providers.codex.critical.drainToZero -eq $true -and -not $saved.codex) 'not saved under providers'
        $legacy=AllowanceFixture legacy {param($policy) $policy.PSObject.Properties.Remove('schemaVersion');$policy.PSObject.Properties.Remove('mode');$policy.codex.PSObject.Properties.Remove('critical')}
        $path=Join-Path $legacy 'policy.json';$before=(Get-FileHash $path).Hash
        $actions=Get-Hotpl8Actions (Read-Hotpl8Json $path) $false
        [void]@(Request-Hotpl8Allowance $legacy codex {''})
        Assert ((Get-FileHash $path).Hash -eq $before) 'keeping the limits migrated the policy'
        [void]@(Request-Hotpl8Allowance $legacy codex {'1'})
        $saved=Read-Hotpl8Json $path;$after=Get-Hotpl8Actions $saved $false
        Assert ($saved.schemaVersion -eq 2 -and $saved.codex.critical.enabled -eq $true) 'legacy policy not versioned'
        foreach($name in @($actions.Keys)){Assert ($after[$name] -eq $actions[$name]) ('migration changed '+$name)}
    }
    Check 'doctor names what Codex holds back without changing it' {
        $where=AllowanceFixture doctor {param($policy) $policy.codex.PSObject.Properties.Remove('margin7dWork')};$path=Join-Path $where 'policy.json';$before=(Get-FileHash $path).Hash
        $rows=@(Get-Hotpl8Allowance (Read-Hotpl8Json $path))
        $text=(Format-Hotpl8Doctor (Get-Hotpl8Doctor $where) @() $rows) -join ' '
        Assert ($text.Contains('25% of its 5-hour allowance and 20% of its week') -and $text.Contains('Reserve accounts keep 25% and 20%') -and $text.Contains('margin7dWork is not set') -and $text.Contains('one work account') -and $text.Contains('hotpl8 setup -Provider codex')) $text
        Assert ((Get-FileHash $path).Hash -eq $before)
    }
    Check 'one existing account completes without any provider login' {
        $r=BeginFixture existing;$script:candidates=@(Candidate only)
        $before=$script:logins;$r=RunFixture $r
        Assert ($r.phase -eq 'ready' -and $r.account.observed -and $script:logins -eq $before)
    }
    Check 'usable single native account resolves unspecified provider' {
        $r=BeginFixture infer '';$script:candidates=@(Candidate only $false claude);$r=RunFixture $r
        Assert ($r.phase -eq 'ready' -and $r.provider -eq 'claude')
    }
    Check 'multiple native accounts require an account choice, never all-account import' {
        $r=BeginFixture multiple;$script:candidates=@((Candidate first),(Candidate second));$before=$script:completed;$r=RunFixture $r
        Assert ($r.phase -eq 'needs_account_choice' -and $r.candidates.Count -eq 2 -and $script:completed -eq $before)
        Assert (-not $r.candidates[0].PSObject.Properties['home']) 'agent result leaked native path'
        Reject {Invoke-Hotpl8Onboarding $script:directory choose_account $r.operationId '' unknown}
        $r=Invoke-Hotpl8Onboarding $script:directory choose_account $r.operationId '' second;$r=RunFixture $r
        Assert ($r.phase -eq 'ready')
    }
    Check 'an account the owner parked is never enrolled, offered or captured again by setup' {
        $r=BeginFixture parkedonly claude;$script:candidates=@(Candidate rested $false claude $true)
        $before=$script:completed;$captures=$script:captures;$r=RunFixture $r
        Assert ($r.phase -eq 'needs_sign_in' -and $script:completed -eq $before -and -not $r.candidates.Count) 'parked account was enrolled or offered'
        Assert ($script:captures -eq $captures) 'the current sign-in was captured over a parked account'
        $r=BeginFixture parkedpair codex;$script:candidates=@((Candidate rested $false codex $true),(Candidate fresh))
        $r=RunFixture $r
        Assert ($r.phase -eq 'ready' -and $r.account.observed) 'the one unparked account should enroll alone'
        $r=BeginFixture parkedchoice codex;$script:candidates=@((Candidate rested $false codex $true),(Candidate first),(Candidate second))
        $r=RunFixture $r
        Assert ($r.phase -eq 'needs_account_choice' -and $r.candidates.Count -eq 2 -and 'rested' -notin @($r.candidates.id))
        Reject {Invoke-Hotpl8Onboarding $script:directory choose_account $r.operationId '' rested}
        $r=BeginFixture parkedinfer '';$script:candidates=@(Candidate rested $false claude $true);$r=RunFixture $r
        Assert ($r.phase -eq 'needs_provider') 'discovery resolved intent from a parked account'
    }
    Check 'setup candidates mark parked accounts by slot and identity, not a reused slot' {
        $where=Join-Path $lab parkedmark;[void][IO.Directory]::CreateDirectory($where)
        $policy=Read-Hotpl8Json (Join-Path $root 'policy.example.json');$policy.prefer=@(1)
        Write-Hotpl8Text (Join-Path $where 'policy.json') ($policy|ConvertTo-Json -Depth 24)
        $kept=Get-Hotpl8Hash ('kept@example.test|org')
        Write-Hotpl8Text (Join-Path $where 'parked.json') (([pscustomobject]@{schemaVersion=1;accounts=@(
            [pscustomobject]@{provider='claude';slot='2';identity=$kept},
            [pscustomobject]@{provider='claude';slot='4';identity=(Get-Hotpl8Hash 'gone@example.test|org')},
            [pscustomobject]@{provider='claude';slot='6'})})|ConvertTo-Json -Depth 6)
        $inventory=[pscustomobject]@{schemaVersion=1;accounts=@(
            [pscustomobject]@{number=1;email='one@example.test';organizationUuid='org'},
            [pscustomobject]@{number=2;email='kept@example.test';organizationUuid='org'},
            [pscustomobject]@{number=3;email='kept@example.test';organizationUuid='org'},
            [pscustomobject]@{number=4;email='new@example.test';organizationUuid='org'},
            [pscustomobject]@{number=5;email='five@example.test';organizationUuid='org'},
            [pscustomobject]@{number=6})}
        # Dynamic scope: the real candidate reader resolves these fixtures from this block.
        function Resolve-CswapExecutable {'cswap-fixture'}
        function Invoke-Hotpl8Process {[pscustomobject]@{exitCode=0;output=($inventory|ConvertTo-Json -Depth 6)}}
        $found=@(& $script:realCandidates $where claude)
        $parked=@($found|Where-Object parked|ForEach-Object slot)
        # 2 and 6 by slot, 3 by identity (cswap renumbered it); 4's slot now holds another account.
        Assert (($parked -join ',') -eq '2,3,6') ('parked: '+($parked -join ','))
        Assert (@($found|Where-Object {$_.slot -eq '1' -and $_.enrolled -and -not $_.parked}).Count -eq 1)
    }
    Check 'a parked Codex account is its folder and its identity, not a folder another account signed into' {
        $where=Join-Path $lab parkedcodex;[void][IO.Directory]::CreateDirectory($where)
        $policy=Read-Hotpl8Json (Join-Path $root 'policy.example.json')
        Write-Hotpl8Text (Join-Path $where 'policy.json') ($policy|ConvertTo-Json -Depth 24)
        $named=Join-Path $where 'named';$plain=Join-Path $where 'home';$gone=Join-Path $where 'gone'
        foreach($folder in $named,(Join-Path $plain '.codex')){[void][IO.Directory]::CreateDirectory($folder)}
        Write-Hotpl8Text (Join-Path $where 'parked.json') (([pscustomobject]@{schemaVersion=1;accounts=@(
            [pscustomobject]@{provider='codex';slot='a';home=$named;identity=(Get-Hotpl8Hash 'parked-a')},
            [pscustomobject]@{provider='codex';slot='b';home=$gone;identity=(Get-Hotpl8Hash 'parked-b')})})|ConvertTo-Json -Depth 6)
        # Dynamic scope: the real candidate reader resolves these fixtures from this block.
        function Get-Hotpl8UserHome {$plain}
        function Read-CodexQuota([string]$AccountHome) {[pscustomobject]@{status='ok';standardTransport=$true;identityKey=(Get-Hotpl8Hash $script:signedIn[$AccountHome])}}
        $prior=$env:CODEX_HOME;$env:CODEX_HOME=$named
        try{
            # Another account signed into the parked folder; the parked one signed in at ~/.codex.
            $script:signedIn=@{$named='other';(Join-Path $plain '.codex')='parked-b'}
            $found=@(& $script:realCandidates $where codex)
            Assert ((@($found|Where-Object parked|ForEach-Object home) -join ',') -eq (Join-Path $plain '.codex')) ('parked: '+(@($found|ForEach-Object {$_.home+'='+$_.parked}) -join ','))
            # The parked account still in its own folder.
            $script:signedIn=@{$named='parked-a';(Join-Path $plain '.codex')='other'}
            $found=@(& $script:realCandidates $where codex)
            Assert ((@($found|Where-Object parked|ForEach-Object home) -join ',') -eq $named) ('parked: '+(@($found|ForEach-Object {$_.home+'='+$_.parked}) -join ','))
        }finally{$env:CODEX_HOME=$prior}
    }
    Check 'missing dependencies require a single explicit install authorization' {
        $r=BeginFixture dependency;$script:missing=$true;$before=$script:installs;$r=RunFixture $r
        Assert ($r.phase -eq 'needs_install_authorization' -and $script:installs -eq $before)
        Reject {Invoke-Hotpl8Onboarding $script:directory install $r.operationId}
        $r=Invoke-Hotpl8Onboarding $script:directory install $r.operationId -AllowInstall;$r=RunFixture $r
        Assert ($script:installs -eq ($before+1) -and $r.phase -eq 'needs_sign_in')
    }
    Check 'no local login asks for native sign-in then completes automatically' {
        $r=BeginFixture login;$r=RunFixture $r;Assert ($r.phase -eq 'needs_sign_in')
        $before=$script:logins;$r=Invoke-Hotpl8Onboarding $script:directory sign_in $r.operationId;$r=RunFixture $r
        Assert ($r.phase -eq 'ready' -and $script:logins -eq ($before+1))
    }
    Check 'temporary failure after login retries verification without another login' {
        $r=BeginFixture retry;$r=RunFixture $r
        $r=Invoke-Hotpl8Onboarding $script:directory sign_in $r.operationId;$script:transient=$true;$r=RunFixture $r
        Assert ($r.phase -eq 'pending')
        $script:transient=$false;$before=$script:logins
        $r=Invoke-Hotpl8Onboarding $script:directory retry $r.operationId;$r=RunFixture $r
        Assert ($r.phase -eq 'ready' -and $script:logins -eq $before)
    }
    Check 'begin with the same operation ID is idempotent' {
        $r=BeginFixture repeat;$before=$script:workers
        $again=Invoke-Hotpl8Onboarding $script:directory begin $r.operationId codex
        Assert ($again.operationId -eq $r.operationId -and $script:workers -eq $before)
        Reject {Invoke-Hotpl8Onboarding $script:directory begin $r.operationId claude}
    }
    Check 'returning human resumes unfinished setup without operation bookkeeping' {
        $r=BeginFixture resume;$r=RunFixture $r
        $again=Invoke-Hotpl8Onboarding $script:directory begin '' codex
        Assert ($again.operationId -eq $r.operationId)
    }
    Check 'first setup resumes the same operation after native sign-in starts' {
        $r=BeginFixture resumelogin;$r=RunFixture $r
        $r=Invoke-Hotpl8Onboarding $script:directory sign_in $r.operationId
        $saved=Read-Hotpl8Onboarding $script:directory $r.operationId
        Assert (-not $saved.newAccount) 'sign-in must preserve first-setup intent'
        $again=Invoke-Hotpl8Onboarding $script:directory begin '' codex
        Assert ($again.operationId -eq $r.operationId) 'setup lost its native login operation'
        $saved.phase='pending';Save-Hotpl8Onboarding $script:directory $saved
        $again=Invoke-Hotpl8Onboarding $script:directory begin '' codex
        Assert ($again.operationId -eq $r.operationId) 'setup lost interrupted sign-in progress'
    }
    Check 'canceled operation cannot restart or become ready from a late worker result' {
        $r=BeginFixture cancel;$saved=Read-Hotpl8Onboarding $script:directory $r.operationId
        $r=Invoke-Hotpl8Onboarding $script:directory cancel $r.operationId
        Assert ($r.phase -eq 'canceled')
        Set-Hotpl8OnboardingPhase $script:directory $saved ready 'late result'
        $r=Invoke-Hotpl8Onboarding $script:directory retry $r.operationId
        Assert ($r.phase -eq 'canceled' -and -not $r.handoff)
    }
    Check 'new-account intent reuses an unenrolled account and skips an already enrolled one' {
        $r=BeginFixture add codex -NewAccount;$script:candidates=@((Candidate old $true),(Candidate fresh));$r=RunFixture $r
        Assert ($r.phase -eq 'ready')
        $r=BeginFixture addlogin codex -NewAccount;$script:candidates=@(Candidate old $true);$r=RunFixture $r
        Assert ($r.phase -eq 'needs_sign_in')
    }
    Check 'an account whose sign-in has ended is never connected without a sign-in' {
        # A parked Claude account is unenrolled, so it used to be the lone candidate an
        # addition picked by itself: reported connected, still unreadable, and no sign-in.
        foreach($case in @(@{name='parked';add=$true;enrolled=$false;status='relogin_required'},@{name='nocreds';add=$true;enrolled=$false;status='no_credentials'},@{name='lone';add=$false;enrolled=$false;status='relogin_required'},@{name='enrolled';add=$false;enrolled=$true;status='relogin_required'})){
            $dead=Candidate ('dead-'+$case.name) $case.enrolled claude;$dead.status=$case.status
            $r=BeginFixture ('signin-'+$case.name) claude -NewAccount:$case.add
            $script:candidates=@($(if($case.add){Candidate live $true claude}),$dead|Where-Object {$_})
            $before=$script:completed;$r=RunFixture $r
            Assert ($r.phase -eq 'needs_sign_in' -and $r.nextActions -contains 'sign_in' -and $script:completed -eq $before) ($case.name+' finished as '+$r.phase)
        }
        $before=$script:logins;$r=Invoke-Hotpl8Onboarding $script:directory sign_in $r.operationId;$r=RunFixture $r
        Assert ($r.phase -eq 'ready' -and $script:logins -eq ($before+1)) 'sign-in did not complete'
    }
    Check 'renewing goes straight to a Claude sign-in, even with a usable account, and never joins another request' {
        $r=BeginFixture renew claude
        $script:candidates=@(Candidate kept $true claude)
        Reject {Invoke-Hotpl8Onboarding $script:directory begin '' codex -Renew}
        Reject {Invoke-Hotpl8Onboarding $script:directory status $r.operationId -Renew}
        Reject {Invoke-Hotpl8Onboarding $script:directory begin '' claude -Renew}
        Reject {Invoke-Hotpl8Onboarding $script:directory begin '' claude claude-2 -Renew -NewAccount}
        $renew=Invoke-Hotpl8Onboarding $script:directory begin '' claude claude-2 -Renew
        $other=Invoke-Hotpl8Onboarding $script:directory begin '' claude claude-3 -Renew
        Assert ($other.operationId -ne $renew.operationId) 'two renewal slots shared a login'
        Reject {Invoke-Hotpl8Onboarding $script:directory begin $renew.operationId claude claude-3 -Renew}
        Assert ($renew.operationId -ne $r.operationId) 'a renewal joined an ordinary setup'
        Assert ((Invoke-Hotpl8Onboarding $script:directory begin '' claude claude-2 -Renew).operationId -eq $renew.operationId) 'a renewal did not resume itself'
        Reject {Invoke-Hotpl8Onboarding $script:directory begin $renew.operationId claude}
        $before=$script:logins;$renew=RunFixture $renew
        Assert ($renew.phase -eq 'ready' -and $script:logins -eq ($before+1)) ('renewal finished as '+$renew.phase+' without a sign-in')
    }
    Check 'retry after a different browser identity keeps the target and uses a fresh login' {
        $d=Join-Path $lab 'renew-retry'
        $r=Invoke-Hotpl8Onboarding $d begin '' claude claude-2 -Renew
        $op=Read-Hotpl8Onboarding $d $r.operationId
        $op.selected=Candidate rejected $false claude
        Set-Hotpl8OnboardingPhase $d $op failed 'Different account.'
        $r=Invoke-Hotpl8Onboarding $d retry $r.operationId
        $op=Read-Hotpl8Onboarding $d $r.operationId
        Assert ($op.renewId -eq 'claude-2' -and $op.attempt -eq 1 -and -not $op.selected -and $op.action -eq 'login')
    }
    Check 'renew offers the accounts whose sign-in ends within 7 days or needs sign-in' {
        $now=[datetimeoffset]'2026-12-13T12:00:00Z'
        $snapshot=[pscustomobject]@{slots=@(
            [pscustomobject]@{slot=1;label='In use';active=$true;registered=$true;status='ok';signInEndsAt='2026-12-16T12:00:00Z'},
            [pscustomobject]@{slot=2;label='Later';active=$false;registered=$true;status='ok';signInEndsAt='2027-01-02T12:00:00Z'},
            [pscustomobject]@{slot=3;label='Signed out';active=$false;registered=$true;status='relogin_required';signInEndsAt=$null},
            [pscustomobject]@{slot=4;label='Soon';active=$false;registered=$true;status='ok';signInEndsAt=[datetime]::Parse('2026-12-18T12:00:00Z',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AdjustToUniversal)},
            [pscustomobject]@{slot=5;label='Not ours';active=$false;registered=$false;status='ok';signInEndsAt='2026-12-14T12:00:00Z'})}
        $due=@(Get-Hotpl8RenewalTargets $snapshot -Now $now)
        Assert (($due.slot -join ',') -eq '1,3,4') ('due: '+($due.slot -join ','))
        Assert ($due[0].active -and -not $due[1].active -and $due[2].endsAt) 'active or date lost'
        Assert ((@(Get-Hotpl8RenewalTargets $snapshot -All -Now $now).slot -join ',') -eq '1,2,3,4') '-All'
        Assert ((@(Get-Hotpl8RenewalTargets $snapshot -Slot 2 -Now $now).slot -join ',') -eq '2') '-Slot'
    }
    Check 'renew checks the active sign-in without treating a stale saved copy as a logout' {
        $d=Join-Path $lab 'active-end';[void][IO.Directory]::CreateDirectory($d)
        $path=Join-Path $d 'status.json'
        $row=@{slot=1;active=$true;label='Everyday';status='relogin_required';signInEndsAt=$null;plan=@{identityKey=(Get-Hotpl8Hash 'owner@example.invalid|org-a')}}
        $snapshot=@{slots=@($row)}
        Write-Hotpl8Text $path ($snapshot|ConvertTo-Json -Depth 6)
        $before=[IO.File]::ReadAllText($path)
        $late=[datetimeoffset]::UtcNow.AddDays(16)
        $info=@{loggedIn=$true;authMethod='claude.ai';apiProvider='firstParty';email='owner@example.invalid';orgId='org-a';storedClaudeAiLogin=$true;storedLoginOrganizationUuid='org-a';loginExpiresAt=$late.ToString('o')}
        function Show-Hotpl8Onboarding {throw 'active renewal opened a browser'}
        function Get-Hotpl8ClaudeExecutable {return 'fixture'}
        $script:statusReads=0
        function Invoke-Hotpl8NativeCapture($Executable,$Arguments,$AccountHome,$TimeoutMs,[switch]$PreserveProfileBindings){
            $script:statusReads++
            if($Executable -ne 'fixture' -or ($Arguments -join ' ') -ne 'auth status --json' -or -not $PreserveProfileBindings -or $TimeoutMs -ne 5000){throw 'unexpected call'}
            return @{exitCode=0;output=($info|ConvertTo-Json)}
        }
        $said=(Show-Hotpl8Renewal $d) -join ' '
        Assert ($said.Contains((Format-Hotpl8SignInDate $late)) -and $said -like '*Everyday*Claude Swap*/usage*' -and $said -notmatch '/login|owner@|org-a') $said
        Assert ($script:statusReads -eq 1 -and [IO.File]::ReadAllText($path) -ceq $before)
        Assert (((Show-Hotpl8Renewal $d -Slot 1) -join ' ') -like '*/usage*/login*')
        Assert (((Show-Hotpl8Renewal $d -All) -join ' ') -like '*/usage*/login*')
        $reads=$script:statusReads
        Show-Hotpl8Renewal $d -Slot 2|Out-Null
        Assert ($script:statusReads -eq $reads) 'checked a different slot'
        $row.status='ok'
        Write-Hotpl8Text $path ($snapshot|ConvertTo-Json -Depth 6)
        $said=(Show-Hotpl8Renewal $d) -join ' '
        Assert ($said -like 'No Claude sign-in is due*' -and $said.Contains((Format-Hotpl8SignInDate $late))) $said
        $info.loginExpiresAt=[datetimeoffset]::UtcNow.AddDays(3).ToString('o')
        Assert (((Show-Hotpl8Renewal $d) -join ' ') -like '*Everyday ends*run /login*')
        foreach($change in @(@{email='other@example.invalid'},@{orgId='org-b';storedLoginOrganizationUuid='org-b'},@{storedLoginOrganizationUuid='org-b'},@{loggedIn=$false},@{storedClaudeAiLogin=$false},@{authMethod='apiKey'},@{apiProvider='other'},@{loginExpiresAt=$null},@{loginExpiresAt='bad'})){
            $saved=$info.Clone()
            foreach($key in $change.Keys){$info[$key]=$change[$key]}
            Assert ($null -eq (Get-Hotpl8ActiveSignInEnd $snapshot)) ('unexpected date for '+($change.Keys -join ','))
            $info=$saved
        }
        function Invoke-Hotpl8NativeCapture {throw 'process_timeout'}
        $row.status='no_credentials'
        Write-Hotpl8Text $path ($snapshot|ConvertTo-Json -Depth 6)
        $said=(Show-Hotpl8Renewal $d) -join ' '
        Assert ($said -like '*Check /usage*If Claude Code asks*/login*' -and $said -notlike '*process_timeout*') $said
        $soon=[datetimeoffset]::UtcNow.AddDays(2)
        $row.signInEndsAt=$soon.ToString('o')
        Write-Hotpl8Text $path ($snapshot|ConvertTo-Json -Depth 6)
        $said=(Show-Hotpl8Renewal $d) -join ' '
        Assert ($said.Contains((Format-Hotpl8SignInDate $soon)) -and $said -like '*last recorded*Everyday*could not confirm*Check /usage*' -and $said -notlike '*Claude Code reports*') $said
    }
    Check 'renew leaves the account in use to /login and reports where each renewal ended' {
        $d=Join-Path $lab 'renewal';[void][IO.Directory]::CreateDirectory($d)
        $none=(Show-Hotpl8Renewal $d) -join "`n"
        Assert ($none -like '*hotpl8 refresh*') 'no snapshot'
        Write-Hotpl8Text (Join-Path $d 'status.json') '{"slots":[]}'
        Assert (((Show-Hotpl8Renewal $d) -join ' ') -like '*hotpl8 add -Provider claude*')
        Write-Hotpl8Text (Join-Path $d 'status.json') '{"slots":[{"slot":1,"active":true,"status":"ok","signInEndsAt":null}]}'
        Assert (((Show-Hotpl8Renewal $d) -join ' ') -like '*no visible end date*/login*')
        $soon=[datetimeoffset]::UtcNow.AddDays(3).ToString('o');$late=[datetimeoffset]::UtcNow.AddDays(30).ToString('o')
        Write-Hotpl8Text (Join-Path $d 'status.json') (@{active=1;slots=@(@{slot=1;label='Everyday';active=$true;registered=$true;status='ok';signInEndsAt=$soon},@{slot=2;label='Reserve';active=$false;registered=$true;status='ok';signInEndsAt=$late})}|ConvertTo-Json -Depth 6)
        $script:renewals=0
        function Show-Hotpl8Onboarding {$script:renewals++}
        $said=(Show-Hotpl8Renewal $d) -join "`n"
        Assert ($said -like '*Everyday is the account Claude Code is using now*run /login and sign in as Everyday*' -and $script:renewals -eq 0) $said
        function Show-Hotpl8Onboarding([string]$Directory,[string]$Provider,[switch]$Renew,[ref]$Outcome,[string]$RenewSlot) {
            Assert ($Renew -and $RenewSlot -eq '2') 'the requested slot did not reach onboarding'
            $script:renewals++
            $Outcome.Value=[pscustomobject]@{phase='ready';account=[pscustomobject]@{slot=$script:signedIn;signInEndsAt='2027-01-12T12:00:00Z'}}
        }
        $script:signedIn='2';$said=(Show-Hotpl8Renewal $d -Slot 2) -join "`n"
        Assert ($said -like '*Sign in again to Reserve*Reserve is signed in again. Its sign-in now ends Jan 12, 2027.*' -and $script:renewals -eq 1) $said
        $script:signedIn='1';$said=(Show-Hotpl8Renewal $d -Slot 2) -join "`n"
        Assert ($said -like '*different account, so Reserve was not renewed*hotpl8 renew -Slot 2*') $said
        $said=(Show-Hotpl8Renewal $d -Slot 9) -join "`n"
        Assert ($said -like '*no Claude account 9*') $said
        # An account enrolled without a label is named by its slot, and an unfinished
        # renewal of an account that is not due yet says how to reach that account again.
        Write-Hotpl8Text (Join-Path $d 'status.json') (@{active=1;slots=@(@{slot=1;label='';active=$true;registered=$true;status='ok';signInEndsAt=$soon},@{slot=2;label='';active=$false;registered=$true;status='ok';signInEndsAt=$late})}|ConvertTo-Json -Depth 6)
        $said=(Show-Hotpl8Renewal $d) -join "`n"
        Assert ($said -like '*Slot 1 is the account Claude Code is using now*sign in to that account.*') $said
        $script:signedIn='1';$said=(Show-Hotpl8Renewal $d -Slot 2) -join "`n"
        Assert ($said -like '*Sign in again to Slot 2 (*so Slot 2 was not renewed. Run hotpl8 renew -Slot 2 and use that account*') $said
        function Show-Hotpl8Onboarding([string]$Directory,[string]$Provider,[switch]$Renew,[ref]$Outcome) {$Outcome.Value=[pscustomobject]@{phase='awaiting_sign_in'}}
        $said=(Show-Hotpl8Renewal $d -Slot 2) -join "`n"
        Assert ($said -like '*Not signed in again yet. Run hotpl8 renew -Slot 2 to try again.') $said
    }
    Check 'the terminal starts a separate targeted operation per slot and continues after a mismatch' {
        $d=Join-Path $lab 'renew-batch';Initialize-Hotpl8Onboarding $d
        Write-Hotpl8Text (Join-Path $d 'status.json') '{"slots":[{"slot":1,"status":"relogin_required"},{"slot":2,"status":"no_credentials"}]}'
        function Start-Hotpl8OnboardingWorker($Directory,$Id){
            $op=Read-Hotpl8Onboarding $Directory $Id
            if($op.renewId -eq 'claude-1'){Set-Hotpl8OnboardingPhase $Directory $op failed 'Wrong browser account.';return}
            Assert ($op.renewId -eq 'claude-2')
            $op.result=[pscustomobject]@{slot='2';enrolled=$true;reconnected=$true}
            Set-Hotpl8OnboardingPhase $Directory $op ready 'Usage available.'
        }
        $said=(Show-Hotpl8Renewal $d) -join ' '
        Assert ($said -like '*Wrong browser account.*hotpl8 renew -Slot 1*Slot 2 is signed in again.*') $said
        Assert (@(Get-ChildItem (Join-Path $d 'onboarding') -Filter '*.json').Count -eq 2)
    }
    Check 'a duplicate account offers another login in a new native profile' {
        $r=BeginFixture duplicateflow
        $op=Read-Hotpl8Onboarding $script:directory $r.operationId
        $op.phase='already_connected';$op.selected=Candidate old $true;$op.action='enroll'
        Save-Hotpl8Onboarding $script:directory $op
        $r=Invoke-Hotpl8Onboarding $script:directory sign_in $r.operationId
        $saved=Read-Hotpl8Onboarding $script:directory $r.operationId
        Assert ($saved.action -eq 'login' -and -not $saved.selected -and $saved.attempt -eq 1)
    }
    Check 'a pasted sign-in code is handed to the live login once and never stored' {
        $r=BeginFixture paste claude -NewAccount
        Reject {Invoke-Hotpl8Onboarding $script:directory submit_code $r.operationId -Code 'fixture-code#state'}
        $op=Read-Hotpl8Onboarding $script:directory $r.operationId
        $op.phase='awaiting_sign_in';$op.action='login'
        $op.handoff=[pscustomobject]@{url='https://claude.com/cai/oauth/authorize?fixture=1';code=$null;kind='paste_code';codeReceived=$false;expiresAt=[datetimeoffset]::UtcNow.AddMinutes(15).ToString('o')}
        Save-Hotpl8Onboarding $script:directory $op
        Assert ('submit_code' -in (Invoke-Hotpl8Onboarding $script:directory status $r.operationId).nextActions)
        Reject {Invoke-Hotpl8Onboarding $script:directory submit_code $r.operationId -Code 'short'}
        Reject {Invoke-Hotpl8Onboarding $script:directory submit_code $r.operationId -Code "fixture-code`nsecond-line"}
        # Claude reads only `code#state`; anything else would leave it waiting silently.
        foreach($partial in @('wrongcode123','fixture-code#','#fixture-state','fixture#code#state','fixture code#state')){
            Reject {Invoke-Hotpl8Onboarding $script:directory submit_code $r.operationId -Code $partial}
        }
        Assert (-not (Test-Path ((Get-Hotpl8OnboardingPath $script:directory $r.operationId)+'.code'))) 'partial code was handed to the worker'
        $r=Invoke-Hotpl8Onboarding $script:directory submit_code $r.operationId -Code ' fixture-code#state '
        $path=Get-Hotpl8OnboardingPath $script:directory $r.operationId
        Assert ($r.message -eq 'Code received. Finishing sign-in.' -and 'submit_code' -notin $r.nextActions)
        Assert ((Get-Content ($path+'.code') -Raw) -ceq 'fixture-code#state') 'code was not handed to the worker'
        Assert (-not ((Get-Content $path -Raw) -match 'fixture-code')) 'code persisted in operation state'
        # Once the worker relays a code, a second one would never reach the login.
        $op.handoff.codeReceived=$true;Save-Hotpl8Onboarding $script:directory $op
        Assert ('submit_code' -notin (Invoke-Hotpl8Onboarding $script:directory status $r.operationId).nextActions)
        Reject {Invoke-Hotpl8Onboarding $script:directory submit_code $r.operationId -Code 'fixture-code#state'}
        $op.handoff.codeReceived=$false;Save-Hotpl8Onboarding $script:directory $op
        $null=Invoke-Hotpl8Onboarding $script:directory submit_code $r.operationId -Code 'https://platform.claude.com/oauth/code/callback?code=fixture-code&state=fixture-state'
        Assert ((Get-Content ($path+'.code') -Raw) -ceq 'fixture-code#fixture-state') 'callback address was not read as a code'
        # Only the shape is checked here; Claude itself judges a short or wrong code.
        $null=Invoke-Hotpl8Onboarding $script:directory submit_code $r.operationId -Code 'abc#def'
        Assert ((Get-Content ($path+'.code') -Raw) -ceq 'abc#def') 'a well-formed short code was refused'
        $op.handoff.kind='browser';Save-Hotpl8Onboarding $script:directory $op
        Reject {Invoke-Hotpl8Onboarding $script:directory submit_code $r.operationId -Code 'fixture-code#state'}
    }
    Check 'an interrupted login retries its native sign-in before enrollment' {
        $r=BeginFixture interrupted
        $op=Read-Hotpl8Onboarding $script:directory $r.operationId
        $op.phase='pending';$op.selected=Candidate interrupted;$op.action='login'
        Save-Hotpl8Onboarding $script:directory $op
        $r=Invoke-Hotpl8Onboarding $script:directory retry $r.operationId
        Assert ((Read-Hotpl8Onboarding $script:directory $r.operationId).action -eq 'login')
    }
    Check 'collector persists deferred completion while status stays read-only' {
        $r=BeginFixture deferred codex -NewAccount
        $op=Read-Hotpl8Onboarding $script:directory $r.operationId
        $op.phase='pending';$op.selected=Candidate deferred;$op.action='enroll'
        $op.result=[pscustomobject]@{enrolled=$true;observed=$false;alreadyPresent=$false;status='checking_usage'}
        Save-Hotpl8Onboarding $script:directory $op
        $policy=Read-Hotpl8Json (Join-Path $script:directory 'policy.json')
        $policy.codex.slots=@([pscustomobject]@{id='deferred';home=$op.selected.home;label='Fixture'})
        $policy.codex.prefer=@('deferred')
        Write-Hotpl8Text (Join-Path $script:directory 'policy.json') ($policy|ConvertTo-Json -Depth 20)
        $snapshot=@{providers=@{codex=@{slots=@(@{id='deferred';status='ok';observedAt=[datetimeoffset]::UtcNow.ToString('o')})}}}
        Write-Hotpl8Text (Join-Path $script:directory 'status.json') ($snapshot|ConvertTo-Json -Depth 12)
        $path=Get-Hotpl8OnboardingPath $script:directory $r.operationId
        $before=(Get-FileHash $path).Hash
        $status=Invoke-Hotpl8Onboarding $script:directory status $r.operationId
        Assert ($status.phase -eq 'ready') ('fresh single account remained '+$status.phase)
        Assert ((Get-FileHash $path).Hash -eq $before) 'read-only status wrote operation state'
        $lock=[IO.File]::Open(($path+'.worker'),'OpenOrCreate','ReadWrite','None')
        try{Complete-Hotpl8ObservedOnboarding $script:directory;Assert ((Read-Hotpl8Json $path).phase -eq 'pending') 'collector raced a live worker'}finally{$lock.Dispose()}
        Complete-Hotpl8ObservedOnboarding $script:directory
        Assert ((Read-Hotpl8Json $path).phase -eq 'ready') 'collector did not save completion'
        Remove-Item (Join-Path $script:directory 'status.json')
        $next=Invoke-Hotpl8Onboarding $script:directory begin '' codex -NewAccount
        Assert ($next.operationId -ne $r.operationId) 'a later add resumed an already completed account'
    }
    Check 'invalid requests create no installation state' {
        $absent=Join-Path $lab invalid
        Reject {Invoke-Hotpl8Onboarding $absent begin '../outside' codex}
        Reject {Invoke-Hotpl8Onboarding $absent boom '' codex}
        Assert (-not (Test-Path $absent))
    }
    Check 'read-only onboarding status creates no missing operation' {
        $absent=Join-Path $lab absent
        Reject {Invoke-Hotpl8Onboarding $absent status ('a'*32)}
        Assert (-not (Test-Path $absent))
    }
    Check 'MCP onboarding is opt-in and keeps existing read-only clients unchanged' {
        Assert (@(Get-Hotpl8McpTools $false).Count -eq 2)
        Assert (@(Get-Hotpl8McpTools $false $true|Where-Object name -EQ hotpl8_onboard).Count -eq 1)
        $request=[pscustomobject]@{apiVersion=1;operation='onboarding';arguments=[pscustomobject]@{action='begin'}}
        $response=Invoke-Hotpl8AgentRequest $request $lab $false $false
        Assert (-not $response.ok -and $response.error.code -eq 'permission_denied')
    }
    Check 'agent rejects arbitrary paths commands and mistyped write authorization' {
        foreach($argsValue in @(@{action='begin';path='/arbitrary'},@{action='begin';allowInstall='true'},@{action='sign_in'},@{action='begin';provider='shell'},@{action='submit_code';operationId=('a'*32)},@{action='begin';code='fixture-code#state'},@{action='submit_code';operationId=('a'*32);code=12345678},@{action='begin';provider='codex';renew=$true},@{action='begin';renew=$true},@{action='status';operationId=('a'*32);renew=$true},@{action='begin';provider='claude';renew='true'},@{action='begin';provider='claude';renew=$true},@{action='begin';provider='claude';renew=$true;candidateId='claude-0'},@{action='begin';provider='claude';renew=$true;candidateId='claude-2';newAccount=$true})){
            $request=[pscustomobject]@{apiVersion=1;operation='onboarding';arguments=([pscustomobject]$argsValue)}
            $response=Invoke-Hotpl8AgentRequest $request $lab
            Assert (-not $response.ok -and $response.error.code -eq 'invalid_arguments')
        }
    }
    Check 'agent capabilities work before installation and advertise allowed onboarding' {
        $request=[pscustomobject]@{apiVersion=1;operation='capabilities';arguments=[pscustomobject]@{}}
        $response=Invoke-Hotpl8AgentRequest $request (Join-Path $lab neverinstalled)
        Assert ($response.ok -and 'onboarding' -in $response.data.operations -and -not $response.data.policyPresent)
        $response=Invoke-Hotpl8AgentRequest $request (Join-Path $lab neverinstalled) $false $false
        Assert ('onboarding' -notin $response.data.operations)
    }
}finally{Remove-Item -LiteralPath $lab -Recurse -Force}
'Onboarding flow: '+$script:passed+' passed, '+$script:failed+' failed.'
if($script:failed){exit 1}
