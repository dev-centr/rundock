/// `rundock help <command>`: help.sdl nests every command under the `commands` section, and
/// prohelp only matches a path from the top. This maps a bare command name (and the
/// subcommands that share a section) onto the section that documents it.
module rundock.helppath;

import std.algorithm.searching : startsWith;
import std.string : toLower;

import prohelp.parser : Command;

/// Every command the CLI accepts, with the `commands` section of help.sdl that documents it.
immutable string[2][] commandSections = [
	["ensure", "ensure"],
	["serve", "serve"],
	["folder", "folder"],
	["static-serve", "folder"],
	["app", "app"],
	["run", "run"],
	["rerun", "run"],
	["restart", "restart"],
	["subscribe", "subscribers"],
	["unsubscribe", "subscribers"],
	["heartbeat", "subscribers"],
	["poll", "subscribers"],
	["push", "push"],
	["cards", "cards"],
	["status", "cards"],
	["state", "cards"],
	["show", "cards"],
	["output", "cards"],
	["stop", "cards"],
	["wake", "cards"],
	["freeze", "cards"],
	["archive", "cards"],
	["unarchive", "cards"],
	["destroy", "cards"],
	["events", "cards"],
	["indicators", "cards"],
	["engine", "engine"],
	["mcp", "mcp"],
	["version", "version"],
];

private immutable string[] helpTriggers = ["help", "-help", "--help", "-h"];

bool isHelpTrigger(string arg)
{
	auto t = arg.toLower;
	foreach (h; helpTriggers)
		if (t == h || ((h == "help" || h == "-help") && t.startsWith(h ~ "/")))
			return true;
	return false;
}

/// Section path for `path`: unchanged when help.sdl already resolves it (`start`,
/// `commands ensure`), otherwise `commands <section>` for a command name.
string[] resolveHelpPath(Command cmd, string[] path)
{
	if (path.length == 0 || cmd.findSection(path) !is null)
		return path;
	auto head = path[0].toLower;
	foreach (pair; commandSections)
		if (pair[0] == head && cmd.findSection(["commands", pair[1]]) !is null)
			return ["commands", pair[1]] ~ path[1 .. $];
	return path;
}

/// Rewrite `rundock help ensure` into `rundock help commands ensure` (and so on) before prohelp sees it.
string[] rewriteHelpArgs(Command cmd, string[] own)
{
	if (own.length < 3 || !isHelpTrigger(own[1]))
		return own;
	string[] rest;
	foreach (a; own[2 .. $])
		if (a != "*" && a != "all")
			rest ~= a;
	string[] marks;
	foreach (a; own[2 .. $])
		if (a == "*" || a == "all")
			marks ~= a;
	return own[0 .. 2] ~ resolveHelpPath(cmd, rest) ~ marks;
}

unittest
{
	import prohelp.config : InterceptConfig, loadCommand;

	// Every command the CLI accepts resolves through the embedded help.sdl, so `rundock help <command>` works.
	auto cmd = loadCommand(InterceptConfig.fromContent(import("help.sdl"), "help.sdl"));
	foreach (pair; commandSections)
	{
		auto path = resolveHelpPath(cmd, [pair[0]]);
		assert(cmd.findSection(path) !is null, "no help for command " ~ pair[0]);
		assert(path == ["commands", pair[1]], pair[0]);
	}
	assert(cmd.findSection(["commands", "restart"]) !is null, "restart has its own help section");
	// Paths help.sdl already knows are left alone; unknown names stay unknown.
	assert(resolveHelpPath(cmd, ["commands", "ensure"]) == ["commands", "ensure"]);
	assert(resolveHelpPath(cmd, ["start"]) == ["start"]);
	assert(cmd.findSection(resolveHelpPath(cmd, ["nonesuch"])) is null);
	// Only help invocations are rewritten, and `*` stays at the end.
	assert(rewriteHelpArgs(cmd, ["rundock", "help", "ensure"]) == ["rundock", "help", "commands", "ensure"]);
	assert(rewriteHelpArgs(cmd, ["rundock", "-help/text", "stop", "*"]) == ["rundock", "-help/text", "commands", "cards", "*"]);
	assert(rewriteHelpArgs(cmd, ["rundock", "help/i", "ensure"]) == ["rundock", "help/i", "commands", "ensure"]);
	assert(rewriteHelpArgs(cmd, ["rundock", "ensure", "stop"]) == ["rundock", "ensure", "stop"]);
	assert(!isHelpTrigger("?"));
	assert(!isHelpTrigger("?:i"));
}
