# Rundock Phase 0 end-to-end smoke test (Windows PowerShell 5.1 or PowerShell 7).
# Builds nothing: run `dub build` first. Uses a private state dir, pipe, and HTTP
# port so it never touches a real Rundock engine. ASCII only on purpose.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/smoke.ps1

$ErrorActionPreference = 'Continue'
$repo = Split-Path -Parent $PSScriptRoot
$isWin = ($env:OS -eq 'Windows_NT')
$exe = if ($isWin) { Join-Path $repo 'rundock.exe' } else { Join-Path $repo 'rundock' }
if (-not (Test-Path $exe)) { Write-Host "FAIL: $exe not found; run dub build first"; exit 1 }

$id = [guid]::NewGuid().ToString('N').Substring(0, 8)
$tmp = Join-Path ([IO.Path]::GetTempPath()) "rundock-smoke-$id"
$org = Join-Path $tmp 'org'
$main = Join-Path $org 'FTN-solid'
$env:RUNDOCK_STATE_DIR = Join-Path $tmp 'state'
$env:RUNDOCK_PIPE = if ($isWin) { "rundock-smoke-$id" } else { Join-Path $tmp 'rd.sock' }
$env:RUNDOCK_HTTP_PORT = '17399'
$env:RUNDOCK_OFFER_SEC = '4'
$env:RUNDOCK_DISCOVERY = '0'
$env:RUNDOCK_NO_UPDATE_CHECK = '1'
$env:RUNDOCK_NO_GUI = '1'
$env:RUNDOCK_AS = ''
$api = "http://127.0.0.1:$($env:RUNDOCK_HTTP_PORT)"
$script:failures = 0

function Check([bool]$ok, [string]$what) {
	if ($ok) { Write-Host "PASS  $what" } else { Write-Host "FAIL  $what"; $script:failures++ }
}

function RunRd {
	$out = & $exe @args | Out-String
	if ($LASTEXITCODE -ne 0) { Write-Host "rundock $($args -join ' ') -> exit $LASTEXITCODE`n$out" }
	return $out
}

# Run rundock with -json right after the subcommand words and parse the result.
function RdJson([string[]]$words, [string[]]$rest) {
	$all = @($words) + @('-json') + @($rest)
	$out = & $exe @all | Out-String
	if ($LASTEXITCODE -ne 0) { Write-Host "rundock $($all -join ' ') -> exit $LASTEXITCODE`n$out"; return $null }
	return $out | ConvertFrom-Json
}

function HttpStatus([string]$method, [string]$url, [hashtable]$headers, [string]$body) {
	try {
		$p = @{ Uri = $url; Method = $method; UseBasicParsing = $true; TimeoutSec = 10 }
		if ($headers) { $p.Headers = $headers }
		if ($body) { $p.Body = $body; $p.ContentType = 'application/json' }
		$r = Invoke-WebRequest @p
		return [int]$r.StatusCode
	} catch {
		if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode }
		return -1
	}
}

function WaitRunning([string]$card) {
	for ($i = 0; $i -lt 60; $i++) {
		$c = RdJson @('show') @($card)
		if ($c -and $c.status -eq 'running') { return $c }
		Start-Sleep -Milliseconds 250
	}
	return $c
}

$gitExe = if ($isWin) { 'git.exe' } else { 'git' }
function GitOut { & $gitExe @args | Out-String }

try {
	# --- fixture: a repo on main with a fix-nav branch -------------------------
	New-Item -ItemType Directory -Force (Join-Path $main 'site') | Out-Null
	[IO.File]::WriteAllText((Join-Path $main 'site\index.html'), "<html><body>hello from FTN-solid</body></html>`n")
	[IO.File]::WriteAllText((Join-Path $main '.env'), "SMOKE_FLAG=1`n")
	[IO.File]::WriteAllText((Join-Path $main '.editorconfig'), "root = true`n")
	Push-Location $main
	GitOut init -q -b main | Out-Null
	GitOut add . | Out-Null
	GitOut -c user.email=smoke@rundock.test -c user.name=smoke commit -qm init | Out-Null
	GitOut branch fix-nav | Out-Null

	$serveCmd = @('--', $exe, 'static-serve', 'site', '--port', '{port}')
	# fix-nav server goes through cmd.exe so stopping it proves the whole tree dies with the job.
	$treeCmd = if ($isWin) { @('--', 'cmd.exe', '/c', $exe, 'static-serve', 'site', '--port', '{port}') } else { @('--', 'sh', '-c', "`"$exe`" static-serve site --port `"`$PORT`"") }

	Write-Host "== two agents, two branches"
	$a = RdJson @('ensure') (@('--project', 'FTN', '--variant', 'solid', '--branch', 'main', '--as', 'harness:agent-A') + $serveCmd)
	$b = RdJson @('ensure') (@('--project', 'FTN', '--variant', 'solid', '--branch', 'fix-nav', '--as', 'harness:agent-B') + $treeCmd)
	Check ($a.action -eq 'spawned' -and $a.card.id -eq 'server 1') "agent A on main spawned server 1 ($($a.card.key))"
	Check ($b.action -eq 'spawned' -and $b.card.id -eq 'server 2') "agent B on fix-nav spawned server 2 ($($b.card.key))"
	Check ($a.card.key -ne $b.card.key) "distinct card keys"
	Check ($b.card.worktree.path -like '*\.worktrees\FTN-solid-fix-nav' -or $b.card.worktree.path -like '*/.worktrees/FTN-solid-fix-nav') "fix-nav got a linked worktree: $($b.card.worktree.path)"
	$branchNow = (GitOut -C $main branch --show-current).Trim()
	Check ($branchNow -eq 'main') "main checkout was never re-branched (still '$branchNow')"

	Write-Host "== reuse"
	$a2 = RdJson @('ensure') (@('--project', 'FTN', '--variant', 'solid', '--branch', 'main', '--as', 'harness:agent-B') + $serveCmd)
	Check ($a2.action -eq 'reused' -and $a2.card.id -eq 'server 1') "agent B on main reused server 1 (action '$($a2.action)')"
	Check (@($a2.card.subscribers).Count -eq 2) "server 1 now has 2 subscribers"
	$st = RdJson @('status') @()
	Check (@($st.cards).Count -eq 2) "no duplicate cards (count $(@($st.cards).Count))"
	$branchNow = (GitOut -C $main branch --show-current).Trim()
	Check ($branchNow -eq 'main') "main still on main after reuse"

	$s1 = WaitRunning 'server 1'
	$s2 = WaitRunning 'server 2'
	$origUrl1 = $s1.url
	Check ($s1.status -eq 'running' -and $s2.status -eq 'running') "both servers report running (readiness probe)"
	Check ((HttpStatus 'GET' $s1.url $null $null) -eq 200) "server 1 serves $($s1.url)"

	Write-Host "== HTTP API guard"
	Check ((HttpStatus 'GET' "$api/v1/state" $null $null) -eq 200) "GET /v1/state -> 200"
	Check ((HttpStatus 'GET' "$api/v1/indicators" $null $null) -eq 200) "GET /v1/indicators -> 200"
	$eng = (Invoke-WebRequest -Uri "$api/v1/engine" -UseBasicParsing -TimeoutSec 10).Content | ConvertFrom-Json
	Check ($eng.exePath -and $eng.exePath.Length -gt 0) "GET /v1/engine returns exePath ($($eng.exePath))"
	$ctx = (Invoke-WebRequest -Uri "$api/v1/cards/server-1/context" -UseBasicParsing -TimeoutSec 10).Content | ConvertFrom-Json
	Check (@($ctx.environment | Where-Object { $_.label -eq '.env' }).Count -ge 1) "GET /v1/cards/server-1/context discovers .env"
	Check (@($ctx.settings | Where-Object { $_.label -eq '.editorconfig' }).Count -ge 1) "GET /v1/cards/server-1/context discovers schema-matched .editorconfig"
	Check ((HttpStatus 'POST' "$api/v1/cards/server-1/stop" $null '{}') -eq 403) "POST without X-Rundock-Client -> 403"
	Check ((HttpStatus 'POST' "$api/v1/cards/server-1/heartbeat" @{ 'X-Rundock-Client' = 'smoke' } '{}') -eq 404) "unknown action route -> 404"
	Check ((HttpStatus 'GET' "$api/v1/state" @{ 'Origin' = 'https://evil.example' } $null) -eq 403) "foreign Origin -> 403"

	Write-Host "== push hand-off: most recently active connected subscriber first"
	Start-Sleep -Milliseconds 50
	RunRd heartbeat --as harness:agent-A | Out-Null
	$p = RdJson @('push', 'request') @('server 1')
	Check ($p.state -eq 'push-waiting' -and $p.offeredTo -eq 'harness:agent-A') "push offered to harness:agent-A (most recent) first; got '$($p.offeredTo)'"
	$poll = RdJson @('poll') @('--mine', 'harness:agent-A')
	Check (@($poll.pushOffers).Count -eq 1) "agent A sees the offer in poll"
	$p = RdJson @('push', 'release') @('server 1', '--as', 'harness:agent-A')
	Check ($p.offeredTo -eq 'harness:agent-B') "declined -> offered to harness:agent-B"
	$p = RdJson @('push', 'claim') @('server 1', '--as', 'harness:agent-B')
	Check ($p.state -eq 'claimed' -and $p.holder -eq 'harness:agent-B') "agent B claimed the push lock"
	$p = RdJson @('push', 'result') @('server 1', '--as', 'harness:agent-B', '--ok')
	Check ($p.state -eq 'pushed') "agent B reported pushed"
	$p = RdJson @('push', 'request') @('server 1')
	$first = $p.offeredTo
	Start-Sleep -Seconds 6
	$c = RdJson @('show') @('server 1')
	Check ($c.push.offeredTo -ne $first -or $c.push.state -eq 'failed') "unclaimed offer timed out and moved on (from '$first' to '$($c.push.offeredTo)' / $($c.push.state))"

	Write-Host "== disconnecting all subscribers keeps server active and alive"
	RunRd unsubscribe 'server 1' --as harness:agent-A | Out-Null
	$c = RdJson @('unsubscribe') @('server 1', '--as', 'harness:agent-B')
	Check ($c.section -eq 'active' -and $c.connectedSubscribers -eq 0) "all subscribers disconnected -> still active (0 connected)"
	Check ($c.status -eq 'running') "server 1 still running (status $($c.status))"
	Check (@($c.subscribers).Count -eq 2 -and @($c.subscribers | Where-Object { $_.status -eq 'disconnected' }).Count -eq 2) "subscriber list kept with both disconnected"
	Check ($null -ne (Get-Process -Id $c.pid -ErrorAction SilentlyContinue)) "process $($c.pid) is alive"
	Check ((HttpStatus 'GET' $c.url $null $null) -eq 200) "still serving $($c.url)"

	Write-Host "== retention settings default to transient"
	$set0 = RdJson @('settings') @()
	Check ($set0.retainStopped -eq $false -and $set0.retainArchived -eq $false -and $set0.mode -eq 'transient') "settings defaults to transient (retainStopped=$($set0.retainStopped), retainArchived=$($set0.retainArchived))"
	$setHttp = (Invoke-WebRequest -Uri "$api/v1/settings" -UseBasicParsing -TimeoutSec 10).Content | ConvertFrom-Json
	Check ($setHttp.mode -eq 'transient') "GET /v1/settings returns transient mode"
	$updHttp = (Invoke-WebRequest -Uri "$api/v1/updates" -UseBasicParsing -TimeoutSec 10).Content | ConvertFrom-Json
	Check ($updHttp.currentVersion -and $updHttp.updateStatus) "GET /v1/updates returns D-engine update status ($($updHttp.currentVersion), $($updHttp.updateStatus))"
	$setOn = RdJson @('settings') @('--retain-stopped', 'true', '--retain-archived', 'true')
	Check ($setOn.retainStopped -eq $true -and $setOn.retainArchived -eq $true -and $setOn.mode -eq 'full') "settings enables stopped and archived history for retention checks"

	Write-Host "== one-shot run card"
	$runCmd = if ($isWin) { @('--', 'cmd.exe', '/c', 'echo', 'hello-from-run') } else { @('--', 'echo', 'hello-from-run') }
	$out = & $exe run --name hello --wait @runCmd | Out-String
	$code = $LASTEXITCODE
	Check ($code -eq 0 -and $out -match 'hello-from-run') "run --wait streamed output and exited 0"
	$r = RdJson @('show') @('run 1')
	Check ($r.status -eq 'succeeded' -and -not $r.stale) "run 1 succeeded, not stale"
	Add-Content -Path (Join-Path $main 'site\index.html') -Value '<!-- edit -->'
	$st = RdJson @('status') @('--refresh')
	$r = @($st.cards | Where-Object { $_.id -eq 'run 1' })[0]
	Check ($r.stale -eq $true) "editing the worktree marks run 1 stale"

	Write-Host "== transient multi-step battery and archive"
	$step1 = if ($isWin) { 'Step One::cmd.exe /c echo battery-one' } else { 'Step One::echo battery-one' }
	$step2 = if ($isWin) { 'Step Two::cmd.exe /c echo battery-two' } else { 'Step Two::echo battery-two' }
	$batOut = & $exe run --name verify --transient --archive-on-exit --wait --step $step1 --step $step2 | Out-String
	$batCode = $LASTEXITCODE
	Check ($batCode -eq 0 -and $batOut -match 'battery-one' -and $batOut -match 'battery-two') "transient battery ran both steps and exited 0"
	$batCard = RdJson @('show') @('run 2')
	Check ($batCard.isBattery -eq $true -and $batCard.transient -eq $true -and $batCard.archived -eq $true -and $batCard.stepSummary.passed -eq 2) "run 2 auto-archived with 2/2 steps passed"
	$stDefault = RdJson @('status') @()
	Check (@($stDefault.cards | Where-Object { $_.id -eq 'run 2' }).Count -eq 0 -and $stDefault.archivedCount -ge 1) "archived transient battery hidden from default status"
	$stArch = RdJson @('status') @('--archived')
	Check (@($stArch.cards | Where-Object { $_.id -eq 'run 2' }).Count -eq 1) "status --archived lists run 2"

	Write-Host "== stop tears down the whole process tree (job object)"
	$port2 = $s2.port
	$before = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like "*static-serve*--port*$port2*" }).Count
	$c = RdJson @('stop') @('server 2')
	Start-Sleep -Milliseconds 500
	$after = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like "*static-serve*--port*$port2*" }).Count
	Check ($c.status -eq 'stopped') "server 2 stopped; card kept"
	Check ($before -ge 2 -and $after -eq 0) "cmd.exe and its rundock child were both in the job and both ended ($before -> $after processes)"

	Write-Host "== no-argument usage: ensure and serve fail fast instead of hanging"
	foreach ($cmdName in @('ensure', 'serve')) {
		$sw = [Diagnostics.Stopwatch]::StartNew()
		$errText = (& $exe $cmdName 2>&1 | Out-String)
		$code = $LASTEXITCODE
		$sw.Stop()
		Check ($code -eq 2 -and $errText -match "usage: rundock $cmdName" -and $errText -match 'none was given') "rundock $cmdName with no arguments prints usage and exits 2 (exit $code)"
		Check ($sw.Elapsed.TotalSeconds -lt 5) "rundock $cmdName with no arguments returned in $([math]::Round($sw.Elapsed.TotalSeconds, 2))s"
	}
	$errText = (& $exe restart 2>&1 | Out-String)
	Check ($LASTEXITCODE -eq 2 -and $errText -match 'restart needs a card') "rundock restart with no card prints usage and exits 2"

	Write-Host "== cards lists id, name, status, pid, and url"
	$cardsOut = & $exe cards | Out-String
	$cardsLines = @($cardsOut -split "`r?`n" | Where-Object { $_.Trim() })
	Check ($cardsLines[0] -match '^ID\s+NAME\s+STATUS\s+PID\s+URL') "cards prints a header row"
	Check (($cardsLines | Where-Object { $_ -match '^server 1\s' -and $_ -match 'running' -and $_ -match [string]$s1.pid -and $_ -match [regex]::Escape($s1.url) }).Count -eq 1) "cards lists server 1 with its status, pid $($s1.pid), and url"
	Check (($cardsLines | Where-Object { $_ -match '^server 2\s' -and $_ -match 'stopped' }).Count -eq 1) "cards lists the stopped server 2"
	$cj = & $exe cards -json | Out-String | ConvertFrom-Json
	Check (@($cj.cards).Count -ge 3) "cards -json returns the cards ($(@($cj.cards).Count))"

	Write-Host "== help for every command"
	$h = & $exe help ensure | Out-String
	Check ($h -match 'commands > ensure' -and $h -notmatch 'not found') "rundock help ensure shows the ensure section"
	$h = & $exe help restart | Out-String
	Check ($h -match 'commands > restart' -and $h -match 'rundock restart <card>') "rundock help restart shows the restart section"
	$allOk = $true
	foreach ($cmdName in @('serve', 'folder', 'app', 'run', 'rerun', 'subscribe', 'poll', 'push', 'status', 'cards', 'stop', 'engine', 'mcp', 'version')) {
		$h = & $exe help $cmdName | Out-String
		if ($h -match 'not found' -or $h -notmatch 'commands >') { $allOk = $false; Write-Host "  no help for $cmdName" }
	}
	Check $allOk "rundock help <command> works for the other commands"

	Write-Host "== restart: whole process tree, same card, same URL, subscribers kept"
	$subsBefore = @((RdJson @('show') @('server 2')).subscribers).Count
	$r0 = RdJson @('restart') @('server 2')
	Check ($r0.action -eq 'restarted' -and $r0.wasRunning -eq $false -and $r0.card.pid -gt 0) "restart of the stopped server 2 starts it (pid $($r0.card.pid))"
	$s2 = WaitRunning 'server 2'
	Check ($s2.status -eq 'running' -and (HttpStatus 'GET' $s2.url $null $null) -eq 200) "server 2 serves $($s2.url) after restart"
	$oldPid2 = $s2.pid
	$oldUrl2 = $s2.url
	$port2 = $s2.port
	$treeBefore = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like "*static-serve*--port*$port2*" }).Count
	$restartOut = & $exe restart 'server 2' | Out-String
	$restartCode = $LASTEXITCODE
	Write-Host $restartOut
	Check ($restartCode -eq 0 -and $restartOut -match '^server 2 restarted \(pid \d+\)' -and $restartOut -match 'url:\s+http://localhost:' -and $restartOut -match "stopped pid $oldPid2") "restart prints the new pid and url, and the pid it stopped"
	$s2 = WaitRunning 'server 2'
	Check ($s2.pid -ne $oldPid2 -and $null -eq (Get-Process -Id $oldPid2 -ErrorAction SilentlyContinue)) "restart replaced pid $oldPid2 with $($s2.pid); the old process is gone"
	Start-Sleep -Milliseconds 500
	$treeAfter = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like "*static-serve*--port*$port2*" }).Count
	Check ($treeBefore -ge 2 -and $treeAfter -eq $treeBefore) "the whole tree was replaced, not added to ($treeBefore -> $treeAfter processes on port $port2)"
	Check ($s2.url -eq $oldUrl2 -and (HttpStatus 'GET' $s2.url $null $null) -eq 200) "server 2 serves the same url $($s2.url) after restart"
	Check ($s2.id -eq 'server 2' -and $s2.key -eq $b.card.key -and @($s2.subscribers).Count -eq $subsBefore) "same card id, key, and $subsBefore subscriber(s) kept"
	$s1 = WaitRunning 'server 1'
	$oldPid1 = $s1.pid
	$r1 = RdJson @('restart') @('server 1')
	Check ($r1.action -eq 'restarted' -and $r1.wasRunning -eq $true -and $r1.previousPid -eq $oldPid1 -and $r1.card.pid -ne $oldPid1) "restart -json reports wasRunning and previousPid for server 1"
	$s1 = WaitRunning 'server 1'
	Check ($s1.status -eq 'running' -and @($s1.subscribers).Count -eq 2 -and $s1.url -eq $origUrl1) "server 1 running again at the same url with its 2 subscribers"
	$errText = (& $exe restart 'no such card' 2>&1 | Out-String)
	Check ($LASTEXITCODE -eq 1 -and $errText -match 'no card') "restart of an unknown card exits 1 with a clear message"
	$st = RdJson @('status') @()
	Check (@($st.cards).Count -eq 3) "restart added no cards"
	Write-Host "== discovery endpoint"
	$disc = (Invoke-WebRequest -Uri "$api/v1/discovery" -UseBasicParsing -TimeoutSec 10).Content | ConvertFrom-Json
	Check ($null -ne $disc.rules -and $disc.rules.Count -ge 1) "GET /v1/discovery returns declarative profile rules ($($disc.rules.Count) rule(s))"

	Write-Host "== engine restart keeps detached servers running and re-attaches"
	$origPid = $s1.pid
	$origUrl = $s1.url
	RunRd engine stop | Out-Null
	Start-Sleep -Seconds 2
	Check ($null -ne (Get-Process -Id $origPid -ErrorAction SilentlyContinue)) "server 1 process $origPid survived engine stop"
	Check ((HttpStatus 'GET' $origUrl $null $null) -eq 200) "server 1 kept serving $origUrl while engine was stopped"
	$st = RdJson @('status') @()
	$s1 = @($st.cards | Where-Object { $_.id -eq 'server 1' })[0]
	Check (@($st.cards).Count -eq 3) "3 cards after restart"
	Check ($s1.status -eq 'running' -and $s1.pid -eq $origPid -and @($s1.subscribers).Count -eq 2) "server 1 re-attached as running with same PID $origPid and 2 subscribers"
	$w = RdJson @('ensure') (@('--project', 'FTN', '--variant', 'solid', '--branch', 'main', '--as', 'harness:agent-A') + $serveCmd)
	Check ($w.action -eq 'reused' -and $w.card.id -eq 'server 1' -and $w.card.section -eq 'active' -and $w.card.connectedSubscribers -eq 1) "ensure reused re-attached server 1 and agent A is connected again"
	$ev = RdJson @('events') @()
	$types = @($ev.events | ForEach-Object { $_.type })
	Check ($types -contains 'push.offered' -and $types -contains 'section.changed' -and $types -contains 'push.timeout') "event log has push.offered, push.timeout, section.changed"
}
catch {
	Write-Host "FAIL  smoke script error: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"
	$script:failures++
}
finally {
	& $exe engine stop --stop-cards | Out-Null
	Pop-Location
	Start-Sleep -Seconds 1
	& $gitExe -C $main worktree prune 2>$null | Out-Null
	Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($script:failures -eq 0) { Write-Host "`nSMOKE OK"; exit 0 }
Write-Host "`nSMOKE FAILED: $($script:failures) check(s)"
exit 1
