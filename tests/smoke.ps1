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

	Write-Host "== unused section, nothing killed"
	RunRd unsubscribe 'server 1' --as harness:agent-A | Out-Null
	$c = RdJson @('unsubscribe') @('server 1', '--as', 'harness:agent-B')
	Check ($c.section -eq 'unused') "all subscribers disconnected -> section unused"
	Check ($c.status -eq 'running') "server 1 still running (status $($c.status))"
	Check (@($c.subscribers).Count -eq 2 -and @($c.subscribers | Where-Object { $_.status -eq 'disconnected' }).Count -eq 2) "subscriber list kept with both disconnected"
	Check ($null -ne (Get-Process -Id $c.pid -ErrorAction SilentlyContinue)) "process $($c.pid) is alive"
	Check ((HttpStatus 'GET' $c.url $null $null) -eq 200) "still serving $($c.url)"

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
	Check ($w.action -eq 'reused' -and $w.card.id -eq 'server 1' -and $w.card.section -eq 'active') "ensure reused re-attached server 1 and agent A is connected again"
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
