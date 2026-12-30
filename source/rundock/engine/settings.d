/// Persisted engine settings stored in `<stateDir>/settings.sdl`.
///
/// Rundock ships transient by default: stopped, exited, finished, and archived
/// cards are not kept after they end unless the user opts in.
module rundock.engine.settings;

import std.file : exists, isFile, mkdirRecurse, readText, rename, write;
import std.json;
import std.path : buildPath;
import std.string : strip, toLower;

import sdlang;

/// Card retention and update preferences for the Rundock engine.
struct RetentionSettings
{
	bool retainStopped = false; /// keep stopped, exited, and finished cards in the Stopped section
	bool retainArchived = false; /// keep archived cards and allow archiving / --archive-on-exit
	bool autoCheckUpdates = true; /// periodically check GitHub Releases for newer Rundock versions
}

/// Path to the persisted engine settings file (`<stateDir>/settings.sdl`).
string settingsPath(string stateDir)
{
	return stateDir.length ? buildPath(stateDir, "settings.sdl") : "";
}

/// Derived retention mode label (`transient`, `stopped`, `archived`, or `full`).
string retentionMode(const RetentionSettings s)
{
	if (s.retainStopped && s.retainArchived)
		return "full";
	if (s.retainStopped)
		return "stopped";
	if (s.retainArchived)
		return "archived";
	return "transient";
}

/// Serialize retention settings as JSON for v1 API responses.
JSONValue toJson(const RetentionSettings s, string stateDir = "")
{
	JSONValue o = JSONValue.emptyObject;
	o["retainStopped"] = s.retainStopped;
	o["retainArchived"] = s.retainArchived;
	o["autoCheckUpdates"] = s.autoCheckUpdates;
	o["mode"] = retentionMode(s);
	o["settingsPath"] = settingsPath(stateDir);
	return o;
}

private bool parseBoolTag(Tag tag, bool fallback)
{
	if (tag.values.length == 0)
		return fallback;
	auto v = tag.values[0];
	if (v.convertsTo!bool)
		return v.get!bool;
	if (v.convertsTo!string)
	{
		auto str = v.get!string.strip.toLower;
		if (str == "true" || str == "1" || str == "yes")
			return true;
		if (str == "false" || str == "0" || str == "no")
			return false;
	}
	return fallback;
}

/// Load persisted retention settings from `<stateDir>/settings.sdl`.
/// Missing or unreadable files fall back to transient defaults (`false, false`).
RetentionSettings loadRetentionSettings(string stateDir)
{
	RetentionSettings s;
	auto p = settingsPath(stateDir);
	if (!p.length || !exists(p) || !isFile(p))
		return s;
	string sdlText;
	try
		sdlText = readText(p);
	catch (Exception)
		return s;
	Tag root;
	try
		root = parseSource(sdlText, "settings");
	catch (Exception)
		return s;
	foreach (tag; root.tags)
	{
		switch (tag.name)
		{
		case "retainStopped":
			s.retainStopped = parseBoolTag(tag, s.retainStopped);
			break;
		case "retainArchived":
			s.retainArchived = parseBoolTag(tag, s.retainArchived);
			break;
		case "autoCheckUpdates":
			s.autoCheckUpdates = parseBoolTag(tag, s.autoCheckUpdates);
			break;
		default:
			break;
		}
	}
	return s;
}

/// Persist retention settings atomically to `<stateDir>/settings.sdl`.
void saveRetentionSettings(string stateDir, const RetentionSettings s)
{
	if (!stateDir.length)
		return;
	mkdirRecurse(stateDir);
	string buf = "// Rundock engine settings (card retention behavior).\n";
	buf ~= "retainStopped " ~ (s.retainStopped ? "true" : "false") ~ "\n";
	buf ~= "retainArchived " ~ (s.retainArchived ? "true" : "false") ~ "\n";
	buf ~= "autoCheckUpdates " ~ (s.autoCheckUpdates ? "true" : "false") ~ "\n";
	auto p = settingsPath(stateDir);
	auto tmp = p ~ ".tmp";
	write(tmp, buf);
	rename(tmp, p);
}

unittest
{
	import std.conv : to;
	import std.file : rmdirRecurse, tempDir;
	import std.process : thisProcessID;

	auto dir = buildPath(tempDir(), "rundock-settings-test-" ~ thisProcessID.to!string);
	if (exists(dir))
		rmdirRecurse(dir);
	scope (exit)
		if (exists(dir))
			rmdirRecurse(dir);

	// Defaults are transient (no stopped or archived history) with auto-check enabled.
	auto def = loadRetentionSettings(dir);
	assert(!def.retainStopped && !def.retainArchived && def.autoCheckUpdates);
	assert(retentionMode(def) == "transient");

	auto j = toJson(def, dir);
	assert(!j["retainStopped"].boolean);
	assert(!j["retainArchived"].boolean);
	assert(j["autoCheckUpdates"].boolean);
	assert(j["mode"].str == "transient");
	assert(j["settingsPath"].str == settingsPath(dir));

	// Round-trip all 4 combinations plus autoCheckUpdates toggle.
	foreach (rs; [false, true])
		foreach (ra; [false, true])
		{
			RetentionSettings want = RetentionSettings(rs, ra, !rs);
			saveRetentionSettings(dir, want);
			auto got = loadRetentionSettings(dir);
			assert(got.retainStopped == rs && got.retainArchived == ra && got.autoCheckUpdates == !rs);
			auto expectedMode = (rs && ra) ? "full" : (rs ? "stopped" : (ra ? "archived" : "transient"));
			assert(retentionMode(got) == expectedMode);
		}

	// Corrupt SDL falls back cleanly to transient defaults.
	mkdirRecurse(dir);
	write(settingsPath(dir), "retainStopped {{{ broken\n");
	auto bad = loadRetentionSettings(dir);
	assert(!bad.retainStopped && !bad.retainArchived && bad.autoCheckUpdates);
	assert(retentionMode(bad) == "transient");
}
