# refresh observes; tick applies policy. Authentication belongs to native provider tools.
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0)]
    [ValidateSet('watch', 'nyan', 'status', 'refresh', 'tick', 'codex', 'auto', 'doctor', 'version', 'help', 'init', 'enroll', 'setup', 'add', 'renew', 'explain', 'accounts', 'park', 'unpark', 'pause', 'resume', 'continue', 'capabilities', 'history', 'tray', 'update-check', 'update', 'agent', 'mcp', 'delivery', 'preview', 'observe', 'resets')]
    [string]$Command = 'watch',
    [string]$Slot,
    [string]$Model,
    [string]$StateDirectory,
    [string]$PreviewPolicy,
    [switch]$Live,
    [string]$TrustRevision,
    [string]$Scenario,
    [string]$Baseline,
    [string]$CodexExecutable,
    [switch]$AsJson,
    [switch]$DryRun,
    [string]$ExcludeProvider,
    [string]$AccountHome,
    [string]$Label,
    [string]$CapacityProfile,
    [Nullable[double]]$WeeklyCapacity,
    [Nullable[double]]$FiveHourCapacity,
    [switch]$ReducedMotion,
    [switch]$NoColor,
    [string]$Provider = 'codex',
    [switch]$MigratePolicy,
    [ValidateSet('list','rename','enable','disable','reserve','work','capacity','remove','clear','dismiss')][string]$Operation = 'list',
    [ValidateRange(1,10080)][int]$Minutes = 60,
    [switch]$Interactive,
    [switch]$Once,
    [ValidateSet('stable','preview')][string]$Channel = 'stable',
    [string]$ReleaseVersion,
    [string]$InstallDirectory,
    [string]$SourceDigest,
    [string]$RequestJson,
    # `$json | hotpl8 agent` run inside a PowerShell session (a checkout on PATH) hands the
    # JSON to this script as pipeline input. An advanced script with no parameter taking
    # pipeline input rejects it, so this one exists only to accept it; see the agent branch.
    [Parameter(ValueFromPipeline = $true)][object]$AgentInput,
    [switch]$AllowAgentPause,
    [switch]$AllowAgentOnboarding,
    [string]$OperationId,
    [ValidateSet('begin','status','choose_provider','choose_account','sign_in','install','retry','cancel','submit_code')][string]$OnboardingAction='begin',
    [string]$CandidateId,
    [switch]$NewAccount,
    [switch]$InstallDependencies,
    [switch]$DeviceCode,
    [switch]$Yes,
    [string]$Redeem,
    [Nullable[int]]$SetCount,
    [ValidateSet('fable','5h','weekly','full')][string]$Kind,
    [string]$ExpiresAt,
    [switch]$OpenUsage,
    [switch]$All,
    [string]$SignInCode,
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$CodexArguments
)

$ErrorActionPreference = 'Stop'
# delivery/launch.ps1 hands this process its command line through this variable. What it
# holds (a request, a sign-in code) is not passed on to the programs started from here.
# Through .NET, not Remove-Item: a cmdlet here loads its module before the reader's hand-over
# (tests/test-native.ps1 'the hand-over calls no command that would load a module first').
[Environment]::SetEnvironmentVariable('HOTPL8_LAUNCH_WORDS', $null)
try {
    # version, status, explain and tray -Once are answered by the compiled reader, their only
    # implementation. A plain request goes there before anything else is loaded. One with other
    # parameters is checked below like any command, and then asks the same reader. So are
    # watch and nyan, once it is known that there is an account to show. codex is the reader's
    # too: it chooses the account and starts Codex, and only the options codex never took are
    # refused here.
    # No Join-Path here: see the note on modules at the top of src/native.ps1.
    . ([IO.Path]::Combine($PSScriptRoot,'src','native.ps1'))
    if(($DryRun -or $ExcludeProvider) -and $Command -ne 'auto'){
        [Console]::Error.WriteLine('HotPl8: -DryRun and -ExcludeProvider are only supported by auto.')
        exit 1
    }
    # The Mac launcher adds its Codex binding to every request; none of these reads it.
    $plain=switch($Command){
        'version'{@('Command','AsJson','CodexExecutable')}
        {$_ -in 'status','explain'}{@('Command','AsJson','StateDirectory','PreviewPolicy','CodexExecutable')}
        'tray'{if($Once){@('Command','Once','StateDirectory','CodexExecutable')}}
    }
    if($plain -and -not @($PSBoundParameters.Keys|Where-Object{$_ -notin $plain}).Count){
        Exit-Hotpl8Native $PSScriptRoot $Command $StateDirectory $PreviewPolicy ($AsJson -or $Command -eq 'tray')
    }
    if($Command -eq 'codex' -and -not ($Live -or $TrustRevision -or $PreviewPolicy -or $AccountHome -or $Label)){
        Exit-Hotpl8NativeCodex $PSScriptRoot $StateDirectory $CodexExecutable $Provider $Slot $Model $ExecutionContext.SessionState.Path.CurrentLocation.Path $CodexArguments
    }
    . (Join-Path $PSScriptRoot 'src/common.ps1')
    if($Live -and $Command -ne 'preview'){throw 'Live is preview-only.'}
    if($TrustRevision -and $Command -notin @('preview','observe')){throw 'TrustRevision is for preview and observe only.'}
    if(($Scenario -or $Baseline) -and $Command -ne 'observe'){throw 'Scenario and Baseline are observe-only.'}
    if($PreviewPolicy -and $Command -notin @('watch','nyan','status','explain')){throw 'PreviewPolicy is display-only.'}
    . (Join-Path $PSScriptRoot 'src/config.ps1')
    if($Command -eq 'auto'){
        $allowed=@('Command','CodexArguments','StateDirectory','CodexExecutable','DryRun','AsJson','ExcludeProvider')
        if(@($PSBoundParameters.Keys|Where-Object{$_ -notin $allowed}).Count -or $CodexArguments.Length -gt 1 -or
            ($CodexArguments -and $CodexArguments[0] -match '^-') -or (($AsJson -or $ExcludeProvider) -and -not $DryRun)){
            throw 'Use hotpl8 auto ["prompt"] or hotpl8 auto -DryRun [-AsJson] [-ExcludeProvider ID].'
        }
        $StateDirectory=Resolve-Hotpl8StateDirectory $StateDirectory $PSScriptRoot
        $route=Invoke-Hotpl8Rule 'auto' @{directory=$StateDirectory;exclude=$ExcludeProvider}
        if($DryRun -and $AsJson){$route|ConvertTo-Json -Compress;exit 0}
        if(-not $route.provider){throw 'No eligible account for a new session. Check hotpl8 explain or refresh stale readings.'}
        if($DryRun){$route.provider+' ['+$route.slot+']  '+$route.availablePercent+'% available ('+$route.reason+')';exit 0}
        # One literal prompt, even if its text is also a native subcommand.
        if($CodexArguments){$CodexArguments=@('--',$CodexArguments[0])}else{$CodexArguments=@()}
        if($route.family -eq 'codex'){
            # -Slot would bypass automatic eligibility. Require the validated choice to agree instead.
            Exit-Hotpl8NativeCodex $PSScriptRoot $StateDirectory $CodexExecutable $route.provider '' '' $ExecutionContext.SessionState.Path.CurrentLocation.Path $CodexArguments $route.slot
        }
        if($route.family -ne 'claude'){throw 'No launcher for this provider.'}
        . (Join-Path $PSScriptRoot 'src/onboarding-install.ps1')
        Initialize-Hotpl8OnboardingTools $StateDirectory
        $claude=(Get-Command claude -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
        if([IO.Path]::GetExtension($claude) -in @('.cmd','.bat')){throw 'Auto requires the native Claude executable.'}
        $read=Invoke-Hotpl8Process $claude @('auth','status','--json')
        if($read.exitCode -ne 0){throw 'Could not verify the native Claude sign-in.'}
        try{$login=ConvertFrom-Hotpl8Json $read.output}catch{throw 'Could not read the native Claude sign-in.'}
        # Older CLIs omit stored-login details. Never ignore contradictory details.
        $fields=$login.PSObject.Properties.Name
        if($login -is [array] -or $login.loggedIn -isnot [bool] -or -not $login.loggedIn -or
            $login.authMethod -isnot [string] -or $login.authMethod -ne 'claude.ai' -or
            $login.email -isnot [string] -or -not $login.email -or
            ('apiProvider' -in $fields -and ($login.apiProvider -isnot [string] -or $login.apiProvider -ne 'firstParty')) -or
            ('storedClaudeAiLogin' -in $fields -and ($login.storedClaudeAiLogin -isnot [bool] -or -not $login.storedClaudeAiLogin)) -or
            ('storedLoginOrganizationUuid' -in $fields -and ($login.orgId -isnot [string] -or -not $login.orgId -or
                $login.storedLoginOrganizationUuid -isnot [string] -or $login.storedLoginOrganizationUuid -ne $login.orgId))){
            throw 'Auto requires a signed-in Claude subscription.'
        }
        $expected=@{provider=$route.provider;slot=$route.slot;identity=(Get-Hotpl8Hash $login.email)
            account=(Get-Hotpl8Hash ($login.email+'|'+[string]$login.orgId))}
        $null=Invoke-Hotpl8Rule 'auto' @{directory=$StateDirectory;expected=$expected}
        $result=Invoke-Hotpl8NativeProcess $claude $CodexArguments -Attended -WorkingDirectory $ExecutionContext.SessionState.Path.CurrentLocation.Path
        exit $result.exitCode
    }
    . (Join-Path $PSScriptRoot 'src/diagnostics.ps1')
    . (Join-Path $PSScriptRoot 'src/providers/codex.ps1')
    . (Join-Path $PSScriptRoot 'src/management.ps1')
    . (Join-Path $PSScriptRoot 'src/onboarding.ps1')
    . (Join-Path $PSScriptRoot 'src/onboarding-install.ps1')
    $StateDirectory = Resolve-Hotpl8StateDirectory $StateDirectory $PSScriptRoot
    Initialize-Hotpl8OnboardingTools $StateDirectory

    if($Command -eq 'resets'){
        $allowed=@('Command','Provider','Slot','StateDirectory','CodexExecutable','AsJson','Redeem','Yes','SetCount','Kind','ExpiresAt','OpenUsage')
        if(@($PSBoundParameters.Keys|Where-Object{$_ -notin $allowed}).Count){throw 'See hotpl8 help for reset options.'}
        if($OpenUsage){
            if($Provider -ne 'claude' -or $Slot -or $Redeem -or $Yes -or $null -ne $SetCount -or $Kind -or $ExpiresAt -or $AsJson){
                throw 'Use hotpl8 resets -Provider claude -OpenUsage to open Claude settings.'
            }
            $url='https://claude.ai/settings/usage'
            'Check the signed-in Claude account before confirming a reset. '+$url
            if($env:OS -eq 'Windows_NT'){Start-Process $url}else{& /usr/bin/open $url}
            exit 0
        }
        if($Yes -and -not $Redeem){throw '-Yes requires -Redeem REFERENCE.'}
        if(($Kind -or $ExpiresAt) -and $null -eq $SetCount){throw 'Use -SetCount with -Kind and optional -ExpiresAt.'}
        if(-not $PSBoundParameters.ContainsKey('Provider') -and -not $Slot){$Provider=''}
        $result=Invoke-Hotpl8Rule 'resets' @{
            directory=$StateDirectory;provider=$Provider.ToLowerInvariant();slot=$Slot;executable=$CodexExecutable
            redeem=$Redeem;yes=[bool]$Yes;setCount=$SetCount;kind=([string]$Kind).ToLowerInvariant();expiresAt=$ExpiresAt
        }
        if($AsJson){$result|ConvertTo-Json -Depth 10}
        elseif($result.outcome){
            switch($result.outcome){
                'reset'{'Redeemed one banked reset on Codex ['+$Slot+']. Run hotpl8 refresh to update the dashboard.'}
                'alreadyRedeemed'{'Already redeemed. No additional reset used. Run hotpl8 refresh.'}
                'noCredit'{'No banked reset available. Run hotpl8 refresh.'}
                'nothingToReset'{'No eligible window to reset. No reset used.'}
            }
        }else{
            foreach($account in $result.accounts){
                $bank=$account.bankedResets
                $line=$account.provider+' ['+$account.slot+']  '
                if($null -eq $bank){$line+='resets unknown'}
                else{$line+=[string]$bank.availableCount+' banked ('+$bank.source+')'}
                if(-not $account.fresh){$line+='  [no fresh reading]'}
                ConvertTo-Hotpl8SafeText $line
                foreach($credit in $bank.credits){
                    $detail=if($credit.reference){'reference '+$credit.reference}else{[string]$credit.availableCount+' '+$credit.kind}
                    if($credit.expiresAt){$detail+='  expires '+([datetimeoffset]$credit.expiresAt).ToLocalTime().ToString('yyyy-MM-dd HH:mm zzz')}
                    ConvertTo-Hotpl8SafeText ('  '+$detail)
                }
                if($account.provider -eq 'codex' -and $bank.availableCount -gt 0 -and -not $bank.credits){'  Check /usage in Codex to redeem a count-only offer.'}
            }
            if($result.accounts.provider -contains 'codex'){'Experimental Codex detection and redemption. To spend one banked reset, run hotpl8 resets -Slot ID -Redeem REFERENCE -Yes'}
            if($result.accounts.provider -contains 'claude'){'Check or use Claude resets with hotpl8 resets -Provider claude -OpenUsage. Update the manual count after use.'}
        }
        exit 0
    }

    if($Command -in @('agent','mcp')){
        . (Join-Path $PSScriptRoot 'src/agent-api.ps1')
        [Console]::OutputEncoding=New-Object Text.UTF8Encoding($false)
        [Console]::InputEncoding=New-Object Text.UTF8Encoding($false)
        if($Command -eq 'mcp'){
            . (Join-Path $PSScriptRoot 'src/mcp.ps1')
            Start-Hotpl8Mcp $StateDirectory -AllowAgentPause:$AllowAgentPause -AllowAgentOnboarding:$AllowAgentOnboarding
            exit 0
        }
        if(-not $PSBoundParameters.ContainsKey('RequestJson')){
            # Bound memory before parsing. UTF-8 byte size is checked by the shared handler.
            $buffer=New-Object Text.StringBuilder
            if($PSBoundParameters.ContainsKey('AgentInput') -and $MyInvocation.ExpectingInput){
                # In-session pipe: the JSON is pipeline input, and the console would wait on the keyboard.
                # Under `powershell -File` with redirected stdin nothing is bound here and the bytes stay
                # on the console for the bounded read below. $input is fetched by name on purpose: a
                # literal $input in this script made `-File` feed each stdin line through parameter
                # binding instead, and that failed before this script ran.
                foreach($line in @($ExecutionContext.SessionState.PSVariable.GetValue('input'))){
                    if($buffer.Length){[void]$buffer.Append("`n")}
                    [void]$buffer.Append([string]$line)
                    if($buffer.Length -gt 65536){break}
                }
            }else{
                while($buffer.Length -le 65536){$character=[Console]::In.Read();if($character -lt 0){break};[void]$buffer.Append([char]$character)}
            }
            $RequestJson=$buffer.ToString()
        }
        $response=Invoke-Hotpl8AgentJson $RequestJson $StateDirectory
        [Console]::WriteLine(($response|ConvertTo-Json -Depth 24 -Compress))
        if($response.ok){exit 0}else{exit 1}
    }

    # These commands do not need an existing policy or a provider observation.
    if ($Command -eq 'version') { Exit-Hotpl8Native $PSScriptRoot 'version' '' '' $AsJson }
    if ($Command -eq 'help') {
        'nyan: dashboard with Laffy and a rainbow trail; -ReducedMotion / -NoColor supported.'
        'accounts -Operation capacity -Provider claude -Slot 1 -CapacityProfile claude-pro -WeeklyCapacity 1 -FiveHourCapacity 0.1 (supply calibrated values). '
        'hotpl8 [watch|setup|add|renew|status|refresh|tick|doctor|version|init|enroll|codex]'
        'setup: connect your first account; add: connect another account. Native sign-in only when needed.'
        'setup/add -AsJson: durable agent onboarding. See docs/onboarding.md.'
        'renew [-All | -Slot N] [-Interactive]: renew Claude sign-ins due within 7 days. Check the active account in Claude Code before using /login.'
        'watch: cached dashboard; Space freezes the view only.'
        'refresh: collect quotas without switching, warming, or recovery prompts.'
        'tick: collect and apply actions enabled by policy; monitor mode prevents actions.'
        'status -AsJson: local cached snapshot (may contain private labels).'
        'resets [-AsJson] shows banked resets. Codex detection and redemption are experimental.'
        'resets -Slot ID -Redeem REFERENCE -Yes spends one banked Codex reset.'
        'resets -Provider claude -OpenUsage: open settings. Record a count with resets -Provider claude -Slot 1 -Kind fable -SetCount 2 [-ExpiresAt ISO_TIMESTAMP].'
        'doctor -AsJson: redacted offline diagnostics; no login or quota calls.'
        'init: create the default policy if none exists: automatic switching and continue on, warming off.'
        'enroll -Slot main -AccountHome PATH: enroll an already signed-in native Codex home.'
        'auto ["prompt"] starts a new Claude or Codex session. auto -DryRun [-AsJson] only reads the cache.'
        'codex [-Slot ID] [-Model ID] [native arguments]; resume requires -Slot.'
        'All commands accept -StateDirectory PATH. See docs/usage.md.'
        'setup [-Interactive]: guided enrollment for either provider.'
        'accounts -Provider REGISTERED_ID [-Slot ID -Operation rename|enable|disable|reserve|work -Label NAME]'
        'park [-Yes]: set aside accounts that lost their plan or have been unreadable for a week; asks once.'
        'park -Provider ID -Slot SLOT: set one account aside. unpark [-Provider ID -Slot SLOT]: bring one back with its settings.'
        'explain [-AsJson]: recorded selection reasons. capabilities [-AsJson]: offline readiness.'
        'pause [-Minutes 60] / resume: persistent automation pause; collection continues.'
        'continue [-Operation enable|disable]: automatic continue after a usage limit; shows whether it is on.'
        'history [-Operation clear]: inspect retention or delete local usage history.'
        'tray [-Once]: optional Windows tray; -Once prints its view model without opening a window.'
        'update-check [-Channel preview] [-Operation dismiss] / update -InstallDirectory PATH'
        'agent [-RequestJson JSON]: versioned local agent request; stdin JSON is also accepted.'
        'delivery: installed, desired and previous commit; update: follow tested main when enrolled.'
        'preview pr NUMBER: download CI images. Add -Live -TrustRevision FULL_SHA to execute that reviewed PR dashboard with demo accounts.'
        'observe pr NUMBER -TrustRevision FULL_SHA -Scenario FILE [-Baseline MAIN_SHA]: run that reviewed PR''s dashboard beside main with demo accounts, check the scenario''s claim and write a report. Exit 0 PASS, 10 FAIL, 11 not ready yet. See docs/observe-scenarios.md.'
        'mcp [-AllowAgentPause] [-AllowAgentOnboarding]: local stdio MCP; read tools only unless pause or onboarding writes are enabled.'
        exit 0
    }
    if($Command -in @('setup','add')){
        $chosenProvider=if($PSBoundParameters.ContainsKey('Provider')){$Provider}else{''}
        if($AsJson){
            Invoke-Hotpl8Onboarding $StateDirectory $OnboardingAction $OperationId $chosenProvider $CandidateId -NewAccount:($NewAccount -or $Command -eq 'add') -AllowInstall:$InstallDependencies -DeviceCode:$DeviceCode -Code $SignInCode|ConvertTo-Json -Depth 16
        }elseif($Interactive -or -not [Console]::IsInputRedirected){
            . (Join-Path $PSScriptRoot 'src/onboarding-ui.ps1')
            $next=''
            if($Command -eq 'setup' -and -not $NewAccount -and $chosenProvider -and -not [Console]::IsInputRedirected){
                try{Show-Hotpl8AllowanceChoice $StateDirectory $chosenProvider ([ref]$next)}catch{$_.Exception.Message}
            }
            if($next -ne 'done'){Show-Hotpl8Onboarding $StateDirectory $chosenProvider -NewAccount:($NewAccount -or $Command -eq 'add') -AllowInstall:$InstallDependencies -AllowanceAsked:($next -eq 'connect')}
        }else{
            'Use hotpl8 setup -Interactive for guided enrollment, or setup -AsJson for an agent.'
            'No account paths or slot numbers are needed. See docs/onboarding.md.'
        }
        exit 0
    }
    if($Command -eq 'renew'){
        if($PSBoundParameters.ContainsKey('Slot') -and $Slot -cnotmatch '^[1-9][0-9]{0,3}$'){throw 'Use a Claude slot number, for example hotpl8 renew -Slot 2.'}
        if($All -and $Slot){throw 'Use -All or -Slot, not both.'}
        if([Console]::IsInputRedirected -and -not $Interactive){'Run hotpl8 renew in a terminal. With redirected input, use -Interactive only if you can complete a browser sign-in. Agents use onboarding with renew and candidateId (docs/agent-api.md).';exit 0}
        . (Join-Path $PSScriptRoot 'src/onboarding-native.ps1')
        . (Join-Path $PSScriptRoot 'src/onboarding-ui.ps1')
        Show-Hotpl8Renewal $StateDirectory -All:$All -Slot $Slot
        exit 0
    }
    if($Command -eq 'capabilities'){
        $report=Get-Hotpl8Capabilities $StateDirectory
        if($AsJson){$report|ConvertTo-Json -Depth 8}else{$report|ConvertTo-Json -Depth 8}
        exit 0
    }
    if($Command -in @('delivery','preview','observe') -or ($Command -eq 'update' -and $env:HOTPL8_INSTALL_DIRECTORY)){
        $managed=if($InstallDirectory){$InstallDirectory}else{$env:HOTPL8_INSTALL_DIRECTORY}
        if(-not $managed){throw 'This command requires a Local Delivery installation. See docs/delivery.md.'}
        $registration=Read-Hotpl8Json (Join-Path $managed 'delivery.json')
        $runner=Join-Path $managed 'delivery.py'
        $verb=if($Command -eq 'delivery'){'status'}elseif($Command -eq 'observe'){'preview'}else{$Command}
        $forward=@($runner,$verb)
        if($Command -eq 'preview'){
            if($CodexArguments.Count -ne 2 -or $CodexArguments[0] -ne 'pr' -or $CodexArguments[1] -notmatch '^[1-9][0-9]*$'){throw 'Use hotpl8 preview pr NUMBER.'}
            $forward+=@($CodexArguments[1])
            if($Live -or $TrustRevision){
                if(-not $Live -or $TrustRevision -cnotmatch '^[0-9a-f]{40}$'){throw 'Live preview requires -Live -TrustRevision FULL_SHA. This executes trusted PR code locally.'}
                $forward+=@('--trust-revision',$TrustRevision)
            }
        }
        if($Command -eq 'observe'){
            if($CodexArguments.Count -ne 2 -or $CodexArguments[0] -ne 'pr' -or $CodexArguments[1] -notmatch '^[1-9][0-9]*$'){throw 'Use hotpl8 observe pr NUMBER -TrustRevision FULL_SHA -Scenario FILE.'}
            if($TrustRevision -cnotmatch '^[0-9a-f]{40}$'){throw 'Observe requires -TrustRevision FULL_SHA. This executes trusted PR code locally.'}
            if(-not $Scenario -or -not (Test-Path -LiteralPath $Scenario -PathType Leaf)){throw 'Observe requires -Scenario FILE. See docs/observe-scenarios.md.'}
            if($Baseline -and $Baseline -cnotmatch '^[0-9a-f]{40}$'){throw 'Baseline must be a full main revision.'}
            # The runner starts in the install directory: hand it an absolute scenario path.
            $forward+=@($CodexArguments[1],'--trust-revision',$TrustRevision,'--observe',(Resolve-Path -LiteralPath $Scenario).ProviderPath)
            if($Baseline){$forward+=@('--baseline',$Baseline)}
        }
        & $registration.python @forward
        exit $LASTEXITCODE
    }
    if($Command -in @('update-check','update')){
        . (Join-Path $PSScriptRoot 'src/updates.ps1')
        $release=Get-Hotpl8Release $Channel $ReleaseVersion
        if(-not $release){'No release available in this channel.';exit 0}
        if($Command -eq 'update-check'){
            $current=(Get-Content (Join-Path $PSScriptRoot 'VERSION') -Raw).Trim()
            $release|Add-Member NoteProperty currentVersion $current
            $release|Add-Member NoteProperty newer (Test-Hotpl8NewerVersion $release.version $current)
            $path=Join-Path $StateDirectory 'update-state.json'
            if($Operation -eq 'dismiss'){
                [void][IO.Directory]::CreateDirectory($StateDirectory)
                Write-Hotpl8Text $path (@{dismissedTag=$release.tag}|ConvertTo-Json)
            }
            $release|Add-Member NoteProperty dismissed ((Read-Hotpl8Json $path).dismissedTag -eq $release.tag)
            $release|ConvertTo-Json -Depth 5;exit 0
        }
        Install-Hotpl8Update $release $InstallDirectory $SourceDigest
        exit 0
    }
    if ($Command -eq 'init') {
        [void][IO.Directory]::CreateDirectory($StateDirectory)
        $path = Join-Path $StateDirectory 'policy.json'
        if (Test-Path -LiteralPath $path) {
            throw 'policy.json already exists; it was not overwritten.'
        }
        [IO.File]::Copy((Join-Path $PSScriptRoot 'policy.example.json'), $path, $false)
        'Created the default policy: automatic switching and continue on, warming off. Next: hotpl8 setup'
        'HotPl8 connects your native account and reads usage automatically.'
        exit 0
    }
    if ($Command -eq 'doctor') {
        $report = Get-Hotpl8Doctor $StateDirectory
        if ($AsJson) { $report | ConvertTo-Json -Depth 5 }
        else {
            $doctorPolicy=Read-Hotpl8Json (Join-Path $StateDirectory 'policy.json')
            $parkAdvice=@();if($report.policyValid){try{$parkAdvice=@(Get-Hotpl8ParkCandidates (Read-Hotpl8Json (Join-Path $StateDirectory 'status.json')) $doctorPolicy)}catch{}}
            $allowance=@();if($report.policyValid){try{$allowance=@(Get-Hotpl8Allowance $doctorPolicy)}catch{}}
            Format-Hotpl8Doctor $report $parkAdvice $allowance | ForEach-Object {ConvertTo-Hotpl8SafeText $_}
        }
        # Preserve the JSON/exit contract; human output describes readiness separately.
        if (-not $report.policyValid) { exit 1 }
        exit 0
    }

    $policy = Read-Hotpl8Json $(if($PreviewPolicy){$PreviewPolicy}else{Join-Path $StateDirectory 'policy.json'})
    if (-not $policy -and $Command -eq 'watch' -and -not [Console]::IsInputRedirected) {
        . (Join-Path $PSScriptRoot 'src/onboarding-ui.ps1')
        Show-Hotpl8Onboarding $StateDirectory '';exit 0
    }
    if (-not $policy) { throw 'No valid policy.json. Run hotpl8 setup or see docs/install.md.' }
    Assert-Hotpl8Policy $policy
    if($Command -in @('pause','resume')){
        $duration=if($Command -eq 'resume'){0}else{$Minutes}
        Set-Hotpl8Pause $StateDirectory $duration $Command
        if($duration){'Automation paused for '+$duration+' minutes. Collection continues.'}
        elseif(Get-Hotpl8Pause $StateDirectory){'Manual pause cleared. Agent pauses or invalid pause state still block automation.'}
        else{'Automation resumed under the existing policy.'}
        exit 0
    }
    if($Command -eq 'continue'){
        if($Operation -notin @('list','enable','disable')){throw 'Continue supports list, enable or disable.'}
        . (Join-Path $PSScriptRoot 'src/lifecycle.ps1')
        if($Operation -ne 'list'){
            $path=Join-Path $StateDirectory 'policy.json';$hash=(Get-FileHash $path -Algorithm SHA256).Hash
            # Read after hashing so concurrent edits are rejected when committing.
            $policy=Read-Hotpl8Json $path
            if(($Operation -eq 'disable') -ne ($policy.automation.continue -eq $false)){
                $policy=ConvertTo-Hotpl8PolicyV2 $policy
                if($Operation -eq 'enable'){$policy.automation.PSObject.Properties.Remove('continue')}
                else{
                    if(-not $policy.automation){$policy|Add-Member NoteProperty automation ([pscustomobject]@{}) -Force}
                    $policy.automation|Add-Member NoteProperty continue $false -Force
                }
                Save-Hotpl8Policy $StateDirectory $policy $hash
            }
        }
        $on=(Get-Hotpl8Actions $policy $false).continuing
        if($Operation -ne 'list'){
            # Asked for explicitly, so a copy that is not an installation gets its hook too.
            $hookLock=[IO.File]::Open((Join-Path $StateDirectory 'tick.lock'),'OpenOrCreate','ReadWrite','None')
            try{Set-Hotpl8ContinueHook $PSScriptRoot $StateDirectory -Explicit -Remove:(-not $on)}finally{$hookLock.Dispose()}
        }
        'Automatic continue: '+$(if($on){'on'}elseif($policy.mode -eq 'monitor'){'off (monitor mode turns every action off)'}else{'off (automation.continue is false)'})
        'Claude hook: '+$(if(Test-Hotpl8ContinueHook $StateDirectory){'present'}else{'absent'})
        exit 0
    }
    if($Command -eq 'accounts'){
        if($Operation -eq 'list'){
            $rows=@(Get-Hotpl8ProviderAccounts $policy)
            # Parked accounts are absent everywhere else; this list keeps them findable.
            $rows+=@(Read-Hotpl8Parked $StateDirectory|ForEach-Object {[pscustomobject]@{provider=$_.provider;slot=$_.slot;label=$_.label;capacity=$_.capacity;disabled=[bool]$_.disabled;reserve=[bool]$_.reserve;parked=$true;reason=$_.reason;parkedAt=$_.parkedAt}})
            if($AsJson){ConvertTo-Json -InputObject $rows -Depth 6}else{$rows}
        }else{
            if(-not $Slot -or $Operation -notin @('rename','enable','disable','reserve','work','capacity','remove') -or ($Operation -eq 'rename' -and -not $Label)){throw 'Account changes require -Slot and a supported operation; rename also requires -Label.'}
            $path=Join-Path $StateDirectory 'policy.json';$hash=(Get-FileHash $path -Algorithm SHA256).Hash
            # Read after hashing so concurrent edits are rejected when committing.
            $policy=Read-Hotpl8Json $path
            $next=if($Operation -eq 'capacity'){Set-Hotpl8CapacityProfile $policy $Provider $Slot $CapacityProfile $WeeklyCapacity $FiveHourCapacity}else{Set-Hotpl8Account $policy $Provider $Slot $Operation $Label}
            Save-Hotpl8Policy $StateDirectory $next $hash
            'Account policy updated. The next refresh updates cached decisions.'
        }
        exit 0
    }
    if($Command -in @('park','unpark') -and ($CodexArguments -or $Model)){throw 'park and unpark accept -Provider, -Slot, -Yes and -AsJson.'}
    if($Command -eq 'park'){
        $status=Read-Hotpl8Snapshot $StateDirectory
        if($Slot){
            $owner=if($PSBoundParameters.ContainsKey('Provider')){$Provider}else{Resolve-Hotpl8ParkProvider @(Get-Hotpl8ProviderAccounts $policy) $Slot}
            Format-Hotpl8Parked @(Invoke-Hotpl8Park $StateDirectory $owner $Slot 'manual' $null $status)|ForEach-Object {ConvertTo-Hotpl8SafeText $_}
            exit 0
        }
        if(-not $status -or -not (Test-Hotpl8FreshTimestamp $status.generatedAt)){
            if($AsJson){[pscustomobject]@{stale=$true;candidates=@()}|ConvertTo-Json -Depth 6;exit 0}
            'Readings are stale, so HotPl8 cannot tell which accounts are gone. Run hotpl8 refresh, then hotpl8 park.'
            'To set one account aside anyway: hotpl8 park -Provider ID -Slot SLOT'
            exit 0
        }
        $candidates=@($status.parkCandidates|Where-Object {$_})
        if($AsJson){[pscustomobject]@{stale=$false;candidates=@($candidates|Select-Object provider,slot,label,reason,days,lastReadingAt,planType)}|ConvertTo-Json -Depth 6;exit 0}
        if(-not $candidates.Count){'Nothing to park. Every enrolled account is readable, or has been unreadable for less than a week.';exit 0}
        Format-Hotpl8ParkCandidates $candidates|ForEach-Object {ConvertTo-Hotpl8SafeText $_}
        $one=($candidates.Count -eq 1)
        if(-not $Yes){
            if([Console]::IsInputRedirected){'No changes made. To park '+$(if($one){'it'}else{'them'})+': hotpl8 park -Yes';exit 0}
            $question='Park '+$candidates.Count+' account'+$(if(-not $one){'s'})+'? '+$(if($one){'It disappears from HotPl8 until you unpark it.'}else{'They disappear from HotPl8 until you unpark them.'})+' [Y/n]'
            if(-not (Read-Hotpl8ParkAnswer $question $true)){'No changes made.';exit 0}
        }
        $parkedNow=@(foreach($candidate in $candidates){Invoke-Hotpl8Park $StateDirectory $candidate.provider $candidate.slot $candidate.reason $candidate.lastReadingAt $status})
        Format-Hotpl8Parked $parkedNow|ForEach-Object {ConvertTo-Hotpl8SafeText $_}
        exit 0
    }
    if($Command -eq 'unpark'){
        $parked=@(Read-Hotpl8Parked $StateDirectory -Strict)
        if($AsJson -and -not $Slot){ConvertTo-Json -InputObject @($parked|Select-Object provider,slot,label,reason,parkedAt,lastReadingAt) -Depth 6;exit 0}
        if(-not $parked.Count){'No parked accounts.';exit 0}
        $choice=$null
        if($Slot){
            $matching=@($parked|Where-Object {$_.slot -ceq $Slot -and (-not $PSBoundParameters.ContainsKey('Provider') -or $_.provider -ceq $Provider)})
            if($matching.Count -ne 1){throw 'No single parked account matches. Run hotpl8 unpark to list them, then add -Provider.'}
            $choice=$matching[0]
        }else{
            for($i=0;$i -lt $parked.Count;$i++){
                $since='';try{$since=' since '+[datetimeoffset]::Parse([string]$parked[$i].parkedAt).ToLocalTime().ToString('MMM d',[Globalization.CultureInfo]::InvariantCulture)}catch{}
                $why=switch([string]$parked[$i].reason){'dormant'{'it stopped reading'}'canceled'{'its plan ended'}default{'set aside by hand'}}
                ConvertTo-Hotpl8SafeText ('  '+($i+1)+'. '+(Get-Hotpl8ParkName $parked[$i])+'    parked'+$since+', '+$why)
            }
            if($parked.Count -gt 1 -and ($Yes -or [Console]::IsInputRedirected)){'No changes made. Choose one: hotpl8 unpark -Provider ID -Slot SLOT';exit 0}
            if(-not $Yes -and [Console]::IsInputRedirected){'No changes made. To restore it: hotpl8 unpark -Yes';exit 0}
            if($parked.Count -eq 1){
                if($Yes -or (Read-Hotpl8ParkAnswer ('Unpark '+(ConvertTo-Hotpl8SafeText (Get-Hotpl8ParkName $parked[0]))+'? [Y/n]') $true)){$choice=$parked[0]}
            }else{
                [Console]::Out.Write('Which one? [1-'+$parked.Count+', blank cancels] ')
                $picked=0;if([int]::TryParse(([string][Console]::In.ReadLine()).Trim(),[ref]$picked) -and $picked -ge 1 -and $picked -le $parked.Count){$choice=$parked[$picked-1]}
            }
            if(-not $choice){'No changes made.';exit 0}
        }
        $name=ConvertTo-Hotpl8SafeText (Get-Hotpl8ParkName $choice)
        $result=Invoke-Hotpl8Unpark $StateDirectory $choice.provider $choice.slot $CodexExecutable
        if($result.needsSignIn){
            $name+' still needs sign-in, so it would come back unreadable.'
            'Sign in first: hotpl8 add -Provider '+$choice.provider
            if($Yes -or [Console]::IsInputRedirected -or -not (Read-Hotpl8ParkAnswer 'Unpark anyway? [y/N]' $false)){'It stays parked.';exit 0}
            $result=Invoke-Hotpl8Unpark $StateDirectory $choice.provider $choice.slot $CodexExecutable -Force
        }
        $result.messages|ForEach-Object {ConvertTo-Hotpl8SafeText ([string]$_)}
        if($result.enrolled){'Unparked '+$name+'. The next refresh reads it again.'}else{$name+' is still parked.'}
        exit 0
    }
    if($Command -eq 'history'){
        if($Operation -notin @('list','clear')){throw 'History supports list or clear.'}
        if($Operation -eq 'clear'){
            $historyLock=$null
            try{
                $historyLock=[IO.File]::Open((Join-Path $StateDirectory 'tick.lock'),'OpenOrCreate','ReadWrite','None')
                $currentPolicy=Read-Hotpl8Json (Join-Path $StateDirectory 'policy.json');Assert-Hotpl8Policy $currentPolicy
                foreach($store in @(Get-Hotpl8HistoryStores $currentPolicy $StateDirectory)){
                    $historyPath=Join-Path $store.directory 'usage-history.json'
                    if(Test-Path -LiteralPath $historyPath){Write-Hotpl8Text $historyPath '{"schemaVersion":1,"samples":[]}'}
                }
            }finally{if($historyLock){$historyLock.Dispose()}}
            'Usage history cleared for configured provider stores. Set historyEnabled to false to stop recording. Unregistered provider history is retained.'
        }else{
            $stores=@(Get-Hotpl8HistoryStores $policy $StateDirectory);$total=0;foreach($store in $stores){$total+=$store.samples}
            [pscustomobject]@{enabled=($policy.historyEnabled -eq $true);samples=$total;retentionDays=14;maximumSamples=(4096*$stores.Count);maximumSamplesPerStore=4096;stores=@($stores|Select-Object providers,samples)}|ConvertTo-Json -Depth 5
        }
        exit 0
    }
    if($Command -eq 'tray'){
        if($Once){Exit-Hotpl8Native $PSScriptRoot 'tray' $StateDirectory '' $true}
        . (Join-Path $PSScriptRoot 'src/tray.ps1')
        Show-Hotpl8Tray $StateDirectory $PSScriptRoot
        exit 0
    }

    if ($Command -eq 'enroll') {
        if(-not $Slot -or $CodexArguments -or $Model -or $AsJson){throw 'Enrollment requires -Slot, driver-specific -AccountHome, and optional -Label.'}
        $enrollmentDriver=Get-Hotpl8ProviderDriver -Provider $Provider
        if($enrollmentDriver.slotKind -eq 'native-home' -and -not $AccountHome){throw 'Enrollment requires -Slot ID -AccountHome PATH for an existing native account home.'}
        Add-Hotpl8RegisteredAccount $StateDirectory $Provider $Slot $AccountHome $Label $CodexExecutable -MigratePolicy:$MigratePolicy -KeepLabel:([bool]$Label)
        'Next: hotpl8 refresh, then hotpl8 to open the dashboard.'
        exit 0
    }
    if ($AccountHome -or $Label) { throw '-AccountHome and -Label are enrollment options. Use hotpl8 enroll.' }

    if ($Command -in @('watch','nyan')) {
        if(-not @(Get-Hotpl8ProviderAccounts $policy).Count -and @(Read-Hotpl8Parked $StateDirectory).Count){
            # Guided setup is for a first account; these already exist.
            'Every account is parked. Bring one back with hotpl8 unpark, or connect another with hotpl8 add.'
            exit 0
        }
        if(-not @(Get-Hotpl8ProviderAccounts $policy).Count -and -not [Console]::IsInputRedirected){
            . (Join-Path $PSScriptRoot 'src/onboarding-ui.ps1')
            Show-Hotpl8Onboarding $StateDirectory '';exit 0
        }
        # Both views are the compiled reader's, which a launcher asks before it starts this
        # script. What reaches here was started some other way, or had no account then.
        Exit-Hotpl8NativeDashboard $PSScriptRoot $Command $StateDirectory $PreviewPolicy $ReducedMotion $NoColor
    }
    if ($Command -in @('refresh', 'tick')) {
        if (-not @(Get-Hotpl8ProviderAccounts $policy).Count) {
            if(@(Read-Hotpl8Parked $StateDirectory).Count){throw 'Every account is parked. Run hotpl8 unpark to bring one back, or hotpl8 add to connect another.'}
            throw 'No accounts enrolled. Run hotpl8 setup to connect your first account.'
        }
        & (Join-Path $PSScriptRoot 'tick.ps1') -StateDirectory $StateDirectory -CodexExecutable $CodexExecutable -ObserveOnly:($Command -eq 'refresh') -Strict
        if ($LASTEXITCODE -ne 0) {
            throw 'Collection incomplete. Run hotpl8 doctor; inspect local events.jsonl. Old data is not a fresh result.'
        }
        $Command = 'status'
    }

    # refresh and tick end here too, with the status they collected.
    if ($Command -in @('status', 'explain')) { Exit-Hotpl8Native $PSScriptRoot $Command $StateDirectory $PreviewPolicy $AsJson }
} catch {
    [Console]::Error.WriteLine('HotPl8: ' + (ConvertTo-Hotpl8SafeText $_.Exception.Message))
    exit 1
}
