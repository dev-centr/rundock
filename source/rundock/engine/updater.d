/// Engine-owned auto-updater backed by `dev-centr/app-essentials` (`d-core`).
///
/// Centralizes feed checking, SHA-256 download/verification, staging, and
/// quit-first installer launch inside the headless D engine so the desktop UI,
/// CLI, and API share a single update pipeline.
module rundock.engine.updater;

import core.sync.mutex : Mutex;
import std.conv : to;
import std.file : exists, mkdirRecurse, write;
import std.json;
import std.path : baseName, buildPath, dirName, extension;
import std.process : environment, thisProcessID;
import std.string : indexOf, replace, strip, toLower;

import app_essentials.updater : downloadAndVerifyArtifact, FeedProbeAttempt, fetchBestUpdateFeed,
	githubReleasesAtomUrl, homebrewCommitsAtomUrl, loadUpdateWatchState, managedUpgradeCommand,
	persistLastKnownGoodRepoUrl, probeAtomFeedConditional, requiresElevationForTarget,
	resolveLastKnownGoodRepoUrl, saveUpdateWatchState, selectBestArtifact, tryTorrentDownload,
	tryWingetUpgrade, UpdateArtifact, UpdateCascadeStep, UpdateFeed, UpdateSourceKind,
	UpdateStatus, UpdateWatchState, WatchProbeOutcome, wingetCommitsAtomUrl;
import app_essentials.versioning : currentTriplet, detectInstallChannel, InstallChannel,
	isNewerVersion, isStorefrontChannel, readStoreManagedOverride, readUpdatePolicy,
	storefrontDisplayName, UpdatePolicy;

import rundock.client.protocol : rundockVersion;
import rundock.engine.model : iso, nowMs;

enum string rundockRepoSlug = "dev-centr/rundock";
enum string rundockFeedUrl = "https://github.com/dev-centr/rundock/releases/latest/download/latest.json";
enum string rundockWingetId = "DevCentr.Rundock";
enum string rundockHomebrewCask = "rundock";

private bool isDevBuildPath(string path) @safe pure
{
	if (!path.length)
		return false;
	auto lower = path.replace("\\", "/").toLower();
	return lower.indexOf("/src-tauri/target/") >= 0
		|| lower.indexOf("/target/debug/") >= 0
		|| lower.indexOf("/target/release/") >= 0
		|| lower.indexOf("/.worktrees/") >= 0;
}

/// Resolve the desktop executable to relaunch after installing an update.
string resolveDesktopExe(string engineExe, string callerExe = "") @safe
{
	if (callerExe.length && !isDevBuildPath(callerExe))
		return callerExe;
	version (Windows)
	{
		if (engineExe.length)
		{
			auto engDir = dirName(engineExe);
			if (baseName(engDir).toLower() == "engine")
			{
				auto sibling = buildPath(dirName(engDir), "rundock-desktop.exe");
				if (exists(sibling))
					return sibling;
			}
		}
		auto local = environment.get("LOCALAPPDATA", "");
		if (local.length)
			return buildPath(local, "Rundock", "rundock-desktop.exe");
	}
	return callerExe.length ? callerExe : engineExe;
}

/// Detect the effective install channel for updates (never self-replace dev builds).
InstallChannel effectiveChannel(string engineExe, string callerExe = "") @safe
{
	auto probe = callerExe.length ? callerExe : engineExe;
	if (isDevBuildPath(probe))
		return InstallChannel.dev;
	auto ch = detectInstallChannel(probe);
	if (ch == InstallChannel.direct && engineExe.length && isDevBuildPath(engineExe))
		return InstallChannel.dev;
	return ch;
}

private string psQuote(string s) @safe pure
{
	return "'" ~ s.replace("'", "''") ~ "'";
}

/// Generate the quit-first apply script contents (pure helper for unit tests).
string buildApplyScriptWindows(string stagedPath, string targetExe, string stagingDir,
	int callerPid, int enginePid, bool relaunchAfterInstall = true) @safe
{
	auto ext = extension(stagedPath).toLower();
	auto needsElev = requiresElevationForTarget(targetExe);
	auto logPath = buildPath(stagingDir, "apply.log");
	auto installerLog = buildPath(stagingDir, "installer.log");

	string body;
	body ~= "$ErrorActionPreference = 'Stop'\n";
	body ~= "$logPath = " ~ psQuote(logPath) ~ "\n";
	body ~= "function Write-ApplyLog([string]$m) { try { Add-Content -LiteralPath $logPath -Value ((Get-Date -Format 'o') + ' ' + $m) -Encoding UTF8 } catch {} }\n";
	body ~= "$pidsToWait = @(" ~ callerPid.to!string ~ ", " ~ enginePid.to!string ~ ") | Where-Object { $_ -gt 0 }\n";
	body ~= "Write-ApplyLog ('Starting apply-once waiting for PIDs: ' + ($pidsToWait -join ','))\n";
	body ~= "$deadline = (Get-Date).AddMinutes(3)\n";
	body ~= "while ((Get-Date) -lt $deadline) {\n";
	body ~= "  $alive = @($pidsToWait | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })\n";
	body ~= "  if ($alive.Count -eq 0) { break }\n";
	body ~= "  Start-Sleep -Milliseconds 250\n";
	body ~= "}\n";
	body ~= "if (@($pidsToWait | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }).Count -gt 0) {\n";
	body ~= "  Write-ApplyLog 'Timed out waiting for target processes to exit'\n";
	body ~= "  exit 3\n";
	body ~= "}\n";
	body ~= "$installerLog = " ~ psQuote(installerLog) ~ "\n";
	if (ext == ".msi")
	{
		if (needsElev)
			body ~= "$p = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', "
				~ psQuote(stagedPath) ~ ", '/passive', '/norestart', '/l*v', $installerLog) -Verb RunAs -Wait -PassThru\n";
		else
			body ~= "$p = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', "
				~ psQuote(stagedPath) ~ ", '/passive', '/norestart', '/l*v', $installerLog) -Wait -PassThru -WindowStyle Hidden\n";
	}
	else
	{
		if (needsElev)
			body ~= "$p = Start-Process -FilePath " ~ psQuote(stagedPath)
				~ " -ArgumentList @('/S', '/ALLUSERS') -Verb RunAs -Wait -PassThru\n";
		else
			body ~= "$p = Start-Process -FilePath " ~ psQuote(stagedPath)
				~ " -ArgumentList @('/S') -Wait -PassThru -WindowStyle Hidden\n";
	}
	body ~= "Write-ApplyLog ('Installer exit=' + $p.ExitCode)\n";
	body ~= "if ($p.ExitCode -ne 0) { exit $p.ExitCode }\n";
	if (relaunchAfterInstall)
	{
		body ~= "$candidates = @(" ~ psQuote(targetExe) ~ ")\n";
		body ~= "if ($env:LOCALAPPDATA) {\n";
		body ~= "  $candidates += (Join-Path $env:LOCALAPPDATA 'Rundock\\rundock-desktop.exe')\n";
		body ~= "  $candidates += (Join-Path $env:LOCALAPPDATA 'org.devcentr.rundock\\rundock-desktop.exe')\n";
		body ~= "  $candidates += (Join-Path $env:LOCALAPPDATA 'Rundock\\Rundock.exe')\n";
		body ~= "}\n";
		body ~= "foreach ($c in $candidates) {\n";
		body ~= "  if ($c -and (Test-Path -LiteralPath $c)) {\n";
		body ~= "    Write-ApplyLog ('Relaunching ' + $c)\n";
		body ~= "    Start-Process -FilePath $c | Out-Null\n";
		body ~= "    break\n";
		body ~= "  }\n";
		body ~= "}\n";
	}
	body ~= "Write-ApplyLog 'apply-once complete'\n";
	body ~= "Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue\n";
	return body;
}

/// Write and detach the quit-first installer script waiting for both caller and engine PIDs.
void writeAndSpawnApplyScript(string stagedPath, string targetExe, string stagingDir,
	int callerPid, int enginePid, bool relaunchAfterInstall = true) @trusted
{
	mkdirRecurse(stagingDir);
	version (Windows)
	{
		import core.sys.windows.windows;
		import std.utf : toUTF16z;

		auto scriptPath = buildPath(stagingDir, "apply-once.ps1");
		write(scriptPath, buildApplyScriptWindows(stagedPath, targetExe, stagingDir,
			callerPid, enginePid, relaunchAfterInstall));

		auto cmdLine = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \""
			~ scriptPath ~ "\"";
		auto mutCmd = (cmdLine ~ "\0").toUTF16z;
		STARTUPINFOW si;
		si.cb = STARTUPINFOW.sizeof;
		PROCESS_INFORMATION pi;
		enum DWORD CREATE_NO_WINDOW = 0x08000000;
		enum DWORD CREATE_NEW_PROCESS_GROUP = 0x00000200;
		enum DWORD CREATE_BREAKAWAY_FROM_JOB = 0x01000000;

		auto created = CreateProcessW(null, cast(wchar*) mutCmd, null, null, FALSE,
			CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP | CREATE_BREAKAWAY_FROM_JOB,
			null, null, &si, &pi);
		if (!created)
		{
			created = CreateProcessW(null, cast(wchar*) mutCmd, null, null, FALSE,
				CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP,
				null, null, &si, &pi);
		}
		if (!created)
			throw new Exception("Could not launch the quit-first updater helper.");
		CloseHandle(pi.hThread);
		CloseHandle(pi.hProcess);
	}
	else
	{
		import std.process : Config, spawnProcess;

		auto scriptPath = buildPath(stagingDir, "apply-once.sh");
		string body = "#!/bin/sh\n";
		body ~= "for pid in " ~ callerPid.to!string ~ " " ~ enginePid.to!string ~ "; do\n";
		body ~= "  [ \"$pid\" -gt 0 ] || continue\n";
		body ~= "  i=0\n";
		body ~= "  while kill -0 \"$pid\" 2>/dev/null && [ $i -lt 120 ]; do sleep 0.25; i=$((i + 1)); done\n";
		body ~= "done\n";
		version (OSX)
			body ~= "open \"" ~ stagedPath ~ "\"\n";
		else
			body ~= "xdg-open \"" ~ stagedPath ~ "\" >/dev/null 2>&1 &\n";
		body ~= "rm -f \"$0\"\n";
		write(scriptPath, body);
		spawnProcess(["/bin/sh", scriptPath], null, Config.detached | Config.suppressConsole);
	}
}

private string formatProbeAttempt(in FeedProbeAttempt a) @safe pure
{
	string s = a.url ~ " -> HTTP " ~ a.statusCode.to!string;
	if (a.parsedVersion.length)
		s ~= " (v" ~ a.parsedVersion ~ ", " ~ a.artifactCount.to!string ~ " artifact(s))";
	if (a.error.length)
		s ~= " err=" ~ a.error;
	if (a.selected)
		s ~= " [selected]";
	return s;
}

/// Thread-safe engine-owned updater. Never hold `Registry.mtx` while calling `checkNow` or `applyNow`.
final class EngineUpdater
{
	struct CheckResult
	{
		JSONValue status;
		bool newlyAvailable;
	}

	private Mutex mtx;
	private string stateDir;
	private string engineExe;
	private string currentVersion;
	private string osName;
	private string archName;
	private string triplet;
	private string feedOverrideUrl;

	private UpdateStatus state = UpdateStatus.idle;
	private string message = "Click Check for updates to query the release feed.";
	private string latestVersion;
	private string lastCheckedAt;
	private string releaseNotesUrl;
	private bool hasPendingArtifact;
	private UpdateArtifact pendingArtifact;
	private string[] probeLogSummary;
	private string[] cascadeTrace;
	private string watchStatus = "idle";
	private string wingetPublishedVersion;
	private string lastNotifiedVersion;
	private bool hasCheckedOnce;

	private static string formatCascadeStep(in UpdateCascadeStep step) @safe pure
	{
		string stateStr = !step.attempted ? "skipped" : (step.succeeded ? "ok" : "failed");
		string s = cast(string) step.source ~ ": " ~ stateStr;
		if (step.detail.length)
			s ~= " (" ~ step.detail ~ ")";
		return s;
	}

	private static string activePackageManagerAtomUrl() @safe pure
	{
		version (Windows)
			return wingetCommitsAtomUrl(rundockWingetId);
		else version (OSX)
			return homebrewCommitsAtomUrl(rundockHomebrewCask);
		else
			return "";
	}

	private bool isStoreManaged(string callerExe = "") @safe
	{
		auto ch = effectiveChannel(engineExe, callerExe);
		return isStorefrontChannel(ch) || readStoreManagedOverride("rundock");
	}

	private string resolveStorefrontName(InstallChannel ch, bool storeManaged) @safe pure
	{
		if (!storeManaged)
			return "";
		return storefrontDisplayName(ch, isStorefrontChannel(ch) ? "" : "Store");
	}

	this(string stateDir, string engineExe, string currentVersion = rundockVersion, string feedOverrideUrl = "")
	{
		mtx = new Mutex;
		this.stateDir = stateDir;
		this.engineExe = engineExe;
		this.currentVersion = currentVersion.length && currentVersion[0] == 'v'
			? currentVersion[1 .. $] : currentVersion;
		string os, arch, trip;
		currentTriplet(os, arch, trip);
		this.osName = os;
		this.archName = arch;
		this.triplet = trip;
		this.feedOverrideUrl = feedOverrideUrl.length
			? feedOverrideUrl : environment.get("RUNDOCK_UPDATE_FEED", "");
		auto ch = effectiveChannel(engineExe);
		auto sm = isStorefrontChannel(ch) || readStoreManagedOverride("rundock");
		auto policy = readUpdatePolicy("rundock");
		if (sm)
		{
			auto sf = resolveStorefrontName(ch, true);
			state = UpdateStatus.managedExternally;
			message = "Updates are managed automatically by " ~ sf ~ ".";
		}
		else if (policy == UpdatePolicy.disabled)
		{
			state = UpdateStatus.disabledByPolicy;
			message = "Updates disabled by policy.";
		}
		else if (ch != InstallChannel.direct)
		{
			state = UpdateStatus.managedExternally;
			message = "Managed by " ~ cast(string) ch ~ ". Check still reports newer releases.";
		}
	}

	/// Override the feed URL (primarily for tests).
	void setFeedOverride(string url)
	{
		synchronized (mtx)
			feedOverrideUrl = url;
	}

	/// Build the JSON snapshot shared by `/v1/updates`, SSE events, CLI, and desktop UI.
	JSONValue statusJson(bool autoCheckEnabled, string callerExe = "")
	{
		auto policy = readUpdatePolicy("rundock");
		auto ch = effectiveChannel(engineExe, callerExe);
		auto sm = isStorefrontChannel(ch) || readStoreManagedOverride("rundock");
		auto sf = resolveStorefrontName(ch, sm);
		auto managedCmd = managedUpgradeCommand(ch, rundockRepoSlug, rundockWingetId, "", rundockHomebrewCask);

		synchronized (mtx)
		{
			auto newer = !sm && latestVersion.length > 0 && isNewerVersion(latestVersion, currentVersion);
			auto canApply = !sm
				&& policy == UpdatePolicy.auto_
				&& ch == InstallChannel.direct
				&& newer
				&& hasPendingArtifact
				&& pendingArtifact.sha256.length == 64;
			auto lkgRepoUrl = resolveLastKnownGoodRepoUrl(stateDir, rundockRepoSlug, "", releaseNotesUrl);
			auto relAtomUrl = githubReleasesAtomUrl(rundockRepoSlug);
			auto pmAtomUrl = activePackageManagerAtomUrl();

			JSONValue o = JSONValue.emptyObject;
			o["policy"] = cast(string) policy;
			o["updatePolicy"] = cast(string) policy;
			o["installChannel"] = cast(string) ch;
			o["storeManaged"] = sm;
			o["storefrontName"] = sf.length ? JSONValue(sf) : JSONValue(null);
			o["currentVersion"] = currentVersion;
			o["latestVersion"] = latestVersion.length ? JSONValue(latestVersion) : JSONValue(null);
			o["notesUrl"] = releaseNotesUrl.length ? JSONValue(releaseNotesUrl) : JSONValue(null);
			o["releaseNotesUrl"] = releaseNotesUrl.length ? JSONValue(releaseNotesUrl) : JSONValue(null);
			o["mandatory"] = false;
			o["updateAvailable"] = newer;
			o["canApply"] = canApply;
			o["updateStatus"] = cast(string) state;
			o["message"] = message;
			o["statusMessage"] = message;
			o["feedUrl"] = feedOverrideUrl.length ? feedOverrideUrl : rundockFeedUrl;
			o["lastCheckedAt"] = lastCheckedAt.length ? JSONValue(lastCheckedAt) : JSONValue(null);
			o["autoCheckEnabled"] = sm ? false : autoCheckEnabled;
			o["managedCommand"] = managedCmd.length ? JSONValue(managedCmd) : JSONValue(null);
			o["lastKnownGoodRepoUrl"] = lkgRepoUrl.length ? JSONValue(lkgRepoUrl) : JSONValue(null);
			o["watchFeedUrl"] = relAtomUrl.length ? JSONValue(relAtomUrl) : JSONValue(null);
			o["packageManagerFeedUrl"] = pmAtomUrl.length ? JSONValue(pmAtomUrl) : JSONValue(null);
			o["wingetPublishedVersion"] = wingetPublishedVersion.length ? JSONValue(wingetPublishedVersion) : JSONValue(null);
			o["watchStatus"] = watchStatus;
			JSONValue[] probes;
			foreach (p; probeLogSummary)
				probes ~= JSONValue(p);
			o["probeLogSummary"] = JSONValue(probes);
			JSONValue[] trace;
			foreach (t; cascadeTrace)
				trace ~= JSONValue(t);
			o["cascadeTrace"] = JSONValue(trace);
			return o;
		}
	}

	/// Check the release feed (performs network I/O outside any Registry lock).
	/// Periodic checks (`forceFull == false`) probe GitHub `releases.atom` + package-manager `.atom`
	/// with conditional ETag/If-Modified-Since headers first and short-circuit on 304 Not Modified.
	CheckResult checkNow(bool autoCheckEnabled, bool forceFull = true)
	{
		CheckResult res;
		auto ch = effectiveChannel(engineExe);
		if (isStorefrontChannel(ch) || readStoreManagedOverride("rundock"))
		{
			auto sf = resolveStorefrontName(ch, true);
			synchronized (mtx)
			{
				state = UpdateStatus.managedExternally;
				message = "Updates are managed automatically by " ~ sf ~ ".";
				watchStatus = "store-managed";
			}
			res.status = statusJson(false);
			return res;
		}

		auto policy = readUpdatePolicy("rundock");
		if (policy == UpdatePolicy.disabled)
		{
			synchronized (mtx)
			{
				state = UpdateStatus.disabledByPolicy;
				message = "Updates disabled by policy.";
			}
			res.status = statusJson(autoCheckEnabled);
			return res;
		}

		string overrideUrl;
		string curVer;
		string os;
		string arch;
		UpdateStatus prevState;
		bool hadPrior;
		synchronized (mtx)
		{
			prevState = state;
			hadPrior = hasCheckedOnce;
			hasCheckedOnce = true;
			state = UpdateStatus.checking;
			message = "Checking for updates…";
			overrideUrl = feedOverrideUrl;
			curVer = currentVersion;
			os = osName;
			arch = archName;
		}

		auto relAtomUrl = githubReleasesAtomUrl(rundockRepoSlug);
		auto pmAtomUrl = activePackageManagerAtomUrl();
		auto watchState = loadUpdateWatchState(stateDir);
		bool hasSavedRelBaseline = false;
		if (relAtomUrl.length)
		{
			if (auto saved = relAtomUrl in watchState.feeds)
			{
				if (saved.lastVersion.length && !isNewerVersion(saved.lastVersion, curVer))
					hasSavedRelBaseline = true;
			}
		}

		if (!forceFull && !overrideUrl.length && relAtomUrl.length && (hadPrior || hasSavedRelBaseline))
		{
			auto relProbe = probeAtomFeedConditional("releases", relAtomUrl, watchState);
			bool pmChangedNewer = false;
			string wgPubVer;
			if (pmAtomUrl.length)
			{
				auto pmProbe = probeAtomFeedConditional("package_manager", pmAtomUrl, watchState);
				if (pmProbe.latestVersion.length)
					wgPubVer = pmProbe.latestVersion;
				if (pmProbe.outcome == WatchProbeOutcome.changed
					&& pmProbe.latestVersion.length
					&& isNewerVersion(pmProbe.latestVersion, curVer))
				{
					pmChangedNewer = true;
				}
			}
			saveUpdateWatchState(stateDir, watchState);

			bool relHasUnseenNewer = relProbe.outcome == WatchProbeOutcome.changed
				&& relProbe.latestVersion.length
				&& isNewerVersion(relProbe.latestVersion, curVer);
			if (relProbe.outcome == WatchProbeOutcome.unchanged304
				&& !relHasUnseenNewer && !pmChangedNewer
				&& (prevState == UpdateStatus.upToDate || (prevState == UpdateStatus.idle && hasSavedRelBaseline)))
			{
				synchronized (mtx)
				{
					lastCheckedAt = iso(nowMs());
					state = UpdateStatus.upToDate;
					message = "Up to date (" ~ curVer ~ ", verified via Atom 304).";
					watchStatus = "304 not modified";
					if (wgPubVer.length)
						wingetPublishedVersion = wgPubVer;
				}
				res.status = statusJson(autoCheckEnabled);
				return res;
			}
			synchronized (mtx)
			{
				watchStatus = relProbe.outcome == WatchProbeOutcome.unchanged304 ? "304 not modified" : "changed";
				if (wgPubVer.length)
					wingetPublishedVersion = wgPubVer;
			}
		}
		else
		{
			if (!overrideUrl.length && relAtomUrl.length)
			{
				probeAtomFeedConditional("releases", relAtomUrl, watchState);
				if (pmAtomUrl.length)
				{
					auto pmProbe = probeAtomFeedConditional("package_manager", pmAtomUrl, watchState);
					if (pmProbe.latestVersion.length)
						synchronized (mtx)
							wingetPublishedVersion = pmProbe.latestVersion;
				}
				saveUpdateWatchState(stateDir, watchState);
			}
			synchronized (mtx)
				watchStatus = forceFull ? "manual" : "initial";
		}

		UpdateFeed feed;
		string errMsg;
		FeedProbeAttempt[] attempts;
		const ok = fetchBestUpdateFeed(curVer, os, arch, rundockRepoSlug,
			[rundockFeedUrl], null, overrideUrl, feed, errMsg, attempts);

		string[] summary;
		foreach (ref a; attempts)
			summary ~= formatProbeAttempt(a);

		if (!ok)
		{
			auto repoUrl = resolveLastKnownGoodRepoUrl(stateDir, rundockRepoSlug, "", releaseNotesUrl);
			auto fb = formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.fallbackRepo, false, false, repoUrl));
			synchronized (mtx)
			{
				lastCheckedAt = iso(nowMs());
				probeLogSummary = summary;
				cascadeTrace = [fb];
				state = UpdateStatus.error;
				message = (errMsg.length ? errMsg : "Could not reach the update feed.")
					~ (repoUrl.length ? (" Visit " ~ repoUrl ~ " for the latest release.") : "");
			}
			res.status = statusJson(autoCheckEnabled);
			return res;
		}

		UpdateArtifact picked;
		const hasArt = selectBestArtifact(feed.artifacts, os, arch, picked);
		auto notes = feed.releaseNotesUrl.length
			? feed.releaseNotesUrl
			: (feed.notes.length ? feed.notes : "https://github.com/" ~ rundockRepoSlug ~ "/releases/tag/v" ~ feed.version_);
		persistLastKnownGoodRepoUrl(stateDir, "https://github.com/" ~ rundockRepoSlug ~ "/releases");
		auto newer = isNewerVersion(feed.version_, curVer);
		auto managedCmd = managedUpgradeCommand(ch, rundockRepoSlug, rundockWingetId, "", rundockHomebrewCask);

		synchronized (mtx)
		{
			lastCheckedAt = iso(nowMs());
			latestVersion = feed.version_;
			releaseNotesUrl = notes;
			hasPendingArtifact = hasArt;
			pendingArtifact = picked;
			probeLogSummary = summary;

			if (!newer)
			{
				state = UpdateStatus.upToDate;
				message = "Up to date (" ~ curVer ~ ", " ~ (feed.channel.length ? feed.channel : "stable") ~ ").";
			}
			else if (ch == InstallChannel.winget)
			{
				state = UpdateStatus.managedExternally;
				message = "Update " ~ feed.version_ ~ " is available. Updates arrive via winget upgrade " ~ rundockWingetId ~ ".";
			}
			else if (ch == InstallChannel.dev)
			{
				state = UpdateStatus.managedExternally;
				message = "Update " ~ feed.version_ ~ " is available. This build is not an installed copy, so it will not replace itself.";
			}
			else if (ch != InstallChannel.direct)
			{
				state = UpdateStatus.managedExternally;
				message = "Update " ~ feed.version_ ~ " is available. Upgrade via "
					~ (managedCmd.length ? managedCmd : cast(string) ch) ~ ".";
			}
			else if (hasArt && picked.sha256.length == 64)
			{
				state = UpdateStatus.updateAvailable;
				message = "Update " ~ feed.version_ ~ " is available.";
			}
			else
			{
				state = UpdateStatus.updateAvailable;
				message = "Update " ~ feed.version_ ~ " is available on GitHub Releases (no verified installer for " ~ triplet ~ ").";
			}

			if (newer && feed.version_ != lastNotifiedVersion)
			{
				lastNotifiedVersion = feed.version_;
				res.newlyAvailable = true;
			}
		}

		res.status = statusJson(autoCheckEnabled);
		return res;
	}

	/// Apply an available update using the cascade: winget -> torrent -> git -> last-known-good repo.
	JSONValue applyNow(int callerPid, string callerExe, bool autoCheckEnabled,
		void delegate() onReadyToStop, bool spawnHelper = true)
	{
		auto ch = effectiveChannel(engineExe, callerExe);
		if (isStorefrontChannel(ch) || readStoreManagedOverride("rundock"))
		{
			auto sf = resolveStorefrontName(ch, true);
			throw new Exception("Updates are managed automatically by " ~ sf ~ ".");
		}

		bool needsCheck;
		synchronized (mtx)
			needsCheck = latestVersion.length == 0;
		if (needsCheck)
			checkNow(autoCheckEnabled, true);

		auto policy = readUpdatePolicy("rundock");
		if (policy != UpdatePolicy.auto_)
			throw new Exception("Automatic updates are disabled by policy.");

		UpdateArtifact art;
		string ver;
		string msg;
		string notes;
		bool newer;
		bool hasArt;
		synchronized (mtx)
		{
			ver = latestVersion;
			art = pendingArtifact;
			hasArt = hasPendingArtifact;
			msg = message;
			notes = releaseNotesUrl;
			newer = ver.length > 0 && isNewerVersion(ver, currentVersion);
		}
		if (!newer)
			throw new Exception(msg.length ? msg : "Already up to date.");
		if (ch != InstallChannel.direct && ch != InstallChannel.winget)
			throw new Exception("This build (" ~ cast(string) ch ~ ") cannot replace itself in place.");

		auto repoUrl = resolveLastKnownGoodRepoUrl(stateDir, rundockRepoSlug, "", notes);
		string[] trace;
		synchronized (mtx)
		{
			cascadeTrace = null;
			state = UpdateStatus.downloading;
			message = "Installing update " ~ ver ~ "…";
		}

		// 1. Prioritized source: WinGet on Windows (gated by fast winget-pkgs HTTP HEAD probe).
		version (Windows)
		{
			if (rundockWingetId.length && (ch == InstallChannel.winget || ch == InstallChannel.direct))
			{
				string wgDetail;
				if (tryWingetUpgrade(rundockWingetId, wgDetail, ver))
				{
					trace ~= formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.winget, true, true, wgDetail));
					synchronized (mtx)
					{
						cascadeTrace = trace;
						state = UpdateStatus.upToDate;
						message = "Updated via WinGet (" ~ rundockWingetId ~ "). Restart to use v" ~ ver ~ ".";
					}
					auto wr = statusJson(autoCheckEnabled, callerExe);
					wr["applying"] = false;
					wr["source"] = "winget";
					return wr;
				}
				trace ~= formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.winget, true, false, wgDetail));
			}
		}

		auto stagingDir = buildPath(stateDir, "updates", ver);
		string stagedPath;
		string usedSource = "git";

		// 2. Second priority: torrent / magnet (when provided by the feed).
		if (hasArt && (art.torrentUrl.length || art.magnetUri.length))
		{
			string tStaged, tDetail;
			if (tryTorrentDownload(art, stagingDir, tStaged, tDetail))
			{
				stagedPath = tStaged;
				trace ~= formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.torrent, true, true, tDetail));
				usedSource = "torrent";
			}
			else
			{
				trace ~= formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.torrent, true, false, tDetail));
			}
		}
		else if (hasArt)
		{
			trace ~= formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.torrent, false, false, "no torrent/magnet URL in feed"));
		}

		// 3. Third priority: direct download from GitHub Releases artifact URL.
		if (!stagedPath.length)
		{
			if (ch != InstallChannel.direct)
			{
				trace ~= formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.git, false, false, "managed channel: " ~ cast(string) ch));
			}
			else if (!hasArt || art.sha256.length != 64 || !art.url.length)
			{
				trace ~= formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.git, false, false, "no verified direct-install artifact available"));
			}
			else
			{
				synchronized (mtx)
				{
					state = UpdateStatus.downloading;
					message = "Downloading " ~ (art.name.length ? art.name : art.url) ~ "…";
				}
				try
				{
					stagedPath = downloadAndVerifyArtifact(art, stagingDir);
					trace ~= formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.git, true, true, "verified " ~ art.name));
					usedSource = "git";
				}
				catch (Exception e)
				{
					trace ~= formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.git, true, false, e.msg));
				}
			}
		}

		// 4. Terminal fallback: surface last known good repository URL.
		if (!stagedPath.length)
		{
			trace ~= formatCascadeStep(UpdateCascadeStep(UpdateSourceKind.fallbackRepo, false, false, repoUrl));
			synchronized (mtx)
			{
				cascadeTrace = trace;
				state = UpdateStatus.error;
				message = "Autoupdate failed across all sources. Download the latest release from: " ~ repoUrl;
			}
			throw new Exception("Autoupdate failed across all sources. Download the latest release from: " ~ repoUrl);
		}

		auto relaunchExe = resolveDesktopExe(engineExe, callerExe);
		if (spawnHelper)
			writeAndSpawnApplyScript(stagedPath, relaunchExe, stagingDir, callerPid, thisProcessID(), true);

		synchronized (mtx)
		{
			cascadeTrace = trace;
			state = UpdateStatus.readyToApply;
			message = "Verified SHA-256 and staged update " ~ ver ~ " via " ~ usedSource ~ ". Restarting to apply…";
		}

		if (onReadyToStop !is null)
			onReadyToStop();

		auto r = statusJson(autoCheckEnabled, callerExe);
		r["applying"] = true;
		r["source"] = usedSource;
		r["installer"] = stagedPath;
		r["relaunch"] = relaunchExe;
		return r;
	}
}

unittest
{
	import std.digest.sha : sha256Of, toHexString;
	import std.ascii : LetterCase;
	import std.file : rmdirRecurse, tempDir;

	version (Windows)
	{
		// resolveDesktopExe rejects dev build paths and uses installed rundock-desktop.exe.
		auto devExe = `Z:\code\dev-centr\rundock\desktop\src-tauri\target\release\rundock-desktop.exe`;
		auto resolvedDev = resolveDesktopExe(`Z:\code\dev-centr\rundock\rundock.exe`, devExe);
		assert(resolvedDev.indexOf(`src-tauri\target`) < 0);

		auto installedExe = `C:\Users\me\AppData\Local\Rundock\rundock-desktop.exe`;
		assert(resolveDesktopExe(`C:\Users\me\AppData\Local\Rundock\engine\rundock.exe`, installedExe) == installedExe);
		assert(effectiveChannel(`C:\Users\me\AppData\Local\Rundock\engine\rundock.exe`, devExe) == InstallChannel.dev);

		// buildApplyScriptWindows waits for both caller and engine PIDs and relaunches rundock-desktop.exe.
		auto script = buildApplyScriptWindows(`C:\tmp\setup.exe`, installedExe, `C:\tmp\stage`, 4242, 9999, true);
		assert(script.indexOf("4242, 9999") >= 0);
		assert(script.indexOf("rundock-desktop.exe") >= 0);
		assert(script.indexOf("/S") >= 0);
	}

	// End-to-end check against a local file:// latest.json feed + newlyAvailable dedupe.
	auto dir = buildPath(tempDir(), "rundock-updater-test-" ~ thisProcessID.to!string);
	if (exists(dir))
		rmdirRecurse(dir);
	mkdirRecurse(dir);
	scope (exit)
		if (exists(dir))
			rmdirRecurse(dir);

	auto fakeSetup = buildPath(dir, "Rundock_99.0.0_x64-setup.exe");
	auto payload = cast(const(ubyte)[]) "fake-installer-bytes";
	write(fakeSetup, payload);
	auto sha = toHexString!(LetterCase.lower)(sha256Of(payload)).idup;

	string os, arch, trip;
	currentTriplet(os, arch, trip);

	string toFileUrl(string p)
	{
		auto norm = p.replace("\\", "/");
		return (norm.length && norm[0] != '/') ? "file:///" ~ norm : "file://" ~ norm;
	}

	auto feedPath = buildPath(dir, "latest.json");
	write(feedPath, `{
		"schema": "devcentr/update-feed/1",
		"app": "rundock",
		"version": "99.0.0",
		"channel": "stable",
		"releaseNotesUrl": "https://github.com/dev-centr/rundock/releases/tag/v99.0.0",
		"artifacts": [
			{
				"os": "` ~ os ~ `",
				"arch": "` ~ arch ~ `",
				"kind": "nsis",
				"name": "Rundock_99.0.0_x64-setup.exe",
				"url": "` ~ toFileUrl(fakeSetup) ~ `",
				"sha256": "` ~ sha ~ `",
				"size": ` ~ payload.length.to!string ~ `
			}
		]
	}`);

	auto u = new EngineUpdater(dir, `C:\Users\me\AppData\Local\Rundock\engine\rundock.exe`, "0.1.32", toFileUrl(feedPath));
	auto r1 = u.checkNow(true);
	assert(r1.status["updateAvailable"].boolean);
	assert(r1.status["latestVersion"].str == "99.0.0");
	assert(r1.status["updateStatus"].str == "update_available");
	assert(r1.newlyAvailable, "first check reports newlyAvailable");

	auto r2 = u.checkNow(true);
	assert(r2.status["updateAvailable"].boolean);
	assert(!r2.newlyAvailable, "repeated check for same version does not re-notify");
	assert(r2.status["storeManaged"].boolean == false);
	assert(r2.status["lastKnownGoodRepoUrl"].str == "https://github.com/dev-centr/rundock/releases");

	// Verify storefront-managed builds skip update checks and self-update.
	auto storeU = new EngineUpdater(dir, `C:\Program Files\WindowsApps\DevCentr.Rundock\engine\rundock.exe`, "0.1.32", toFileUrl(feedPath));
	auto sRes = storeU.checkNow(true);
	assert(sRes.status["storeManaged"].boolean);
	assert(sRes.status["storefrontName"].str == "Microsoft Store");
	assert(!sRes.status["updateAvailable"].boolean);
	assert(!sRes.status["canApply"].boolean);
	assert(!sRes.status["autoCheckEnabled"].boolean);
	assert(!sRes.newlyAvailable);
}
