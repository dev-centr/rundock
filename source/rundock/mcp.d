/// `rundock mcp`: a Model Context Protocol (MCP) server over stdio
/// (newline-delimited JSON-RPC 2.0).
///
/// Gives AI coding agents direct access to the Rundock engine (via
/// `rundock:client`), built-in usage and `.devcentr.sdl` manifest guides as MCP
/// resources, and a manifest validator so agents comply with Rundock's file
/// format and never spawn stray unmanaged dev servers.
module rundock.mcp;

import core.thread : Thread;
import core.time : msecs, MonoTime;
import std.algorithm.searching : canFind, startsWith;
import std.conv : to;
import std.file : exists, getcwd, isDir, readText, thisExePath;
import std.json;
import std.path : absolutePath, buildNormalizedPath, buildPath, isAbsolute;
import std.string : strip;

import rundock.client;
import rundock.engine.manifest : Manifest, ManifestCard, ManifestException, parseManifest;
import rundock.engine.model : getBool, getLong, getStr;

private immutable string embeddedAgentGuide = import("docs/agent-guide.adoc");
private immutable string embeddedManifestExample = import("examples/devcentr.sdl");

private immutable string serverInstructions =
	"Rundock is the machine-wide dock for local dev servers, static folder servers, GUI sessions, and CLI runs.\n" ~
	"Rules for coding agents:\n" ~
	"1. Never start dev servers, static folder servers, or long-running commands directly in an ad-hoc terminal. " ~
	"Dock them with rundock_ensure, rundock_folder, or rundock_run so the user can review them in one place and other sessions can reuse them.\n" ~
	"2. Pass a stable `as` identifier (`<harness>:<chatId>`, e.g. `cursor:chat-1` or `claude-code:session-1`) on calls so Rundock tracks your session as a subscriber. " ~
	"Call rundock_subscribe with action=\"unsubscribe\" when done; never destroy cards (destroy is a user-only action).\n" ~
	"3. rundock_ensure reuses a matching running server, wakes it if stopped/frozen, or creates a linked worktree for a branch without switching another checkout's branch.\n" ~
	"4. For declarative project cards in `.devcentr.sdl`, read the `rundock://guide/manifest` resource and validate your SDL with `rundock_validate_manifest`.";

private immutable string manifestGuideHeader =
	"# Rundock `.devcentr.sdl` manifest reference\n\n" ~
	"Place a `rundock { ... }` block inside a repository's `.devcentr.sdl` file (SDLang format). " ~
	"Every field is optional; explicit tool/CLI arguments override manifest values.\n\n" ~
	"## Top-level tags inside `rundock { ... }`\n" ~
	"- `project \"<name>\"` — Project display name (defaults to repo folder name)\n" ~
	"- `variant \"<name>\"` — Variant / meta-name (e.g. `solid`, `nextjs`)\n" ~
	"- `group-id \"<id>\"` — Optional DevCentr project grid group id\n" ~
	"- `icon \"<path-or-url>\"` — Default icon for cards in this project\n" ~
	"- `card \"<name>\" [attributes...] { ... }` — Declare one named card\n\n" ~
	"## Attributes on `card \"<name>\"`\n" ~
	"- `kind=\"server\"` (default) | `\"folder-server\"` | `\"gui\"` | `\"cli-run\"`\n" ~
	"- `port=\"auto\"` or an integer port (for `server` / `folder-server`). Use `{port}` in `command`; Rundock also sets `PORT`.\n" ~
	"- `icon=\"<path>\"` — Card-specific icon path relative to worktree root\n" ~
	"- `serve-dir=\"<dir>\"` — Directory to serve (required for `folder-server`)\n" ~
	"- `live-reload=true` — Enable live reload for `folder-server`\n" ~
	"- `transient=true` — Mark a `cli-run` as one-off\n" ~
	"- `archive-on-exit=true` — Auto-archive a transient `cli-run` when it finishes\n" ~
	"- `continue-on-error=true` — Continue remaining battery steps if one fails\n\n" ~
	"## Child tags inside `card { ... }`\n" ~
	"- `command \"exe\" \"arg1\" \"arg2\" ...` — Argv list (never a single shell string)\n" ~
	"- `readiness http=\"/\"` — Optional HTTP readiness probe path\n" ~
	"- `env KEY=\"value\" OTHER=\"value\"` — Environment variable overrides\n" ~
	"- `step \"<label>\" [cwd=\"sub\"] [continue-on-error=true] { command \"...\" ; env ... }` — Ordered steps for a `cli-run` battery\n\n" ~
	"## Complete example (`examples/devcentr.sdl`)\n\n```sdl\n";

private string manifestGuideText()
{
	return manifestGuideHeader ~ embeddedManifestExample.strip ~ "\n```\n";
}

private immutable string toolsJson = q"JSON
[
  {
    "name": "rundock_status",
    "description": "List docked cards (active, unused, and optionally archived) from the Rundock engine. Call this first to see what is already running on the machine.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "project": { "type": "string", "description": "Optional project name filter." },
        "includeArchived": { "type": "boolean", "description": "Include archived one-off runs (default false)." },
        "refresh": { "type": "boolean", "description": "Refresh git worktree staleness before returning." }
      }
    }
  },
  {
    "name": "rundock_ensure",
    "description": "Reuse a matching running card, wake a stopped/frozen one, or start a new card, and subscribe the caller (`as`). Never switches another checkout's branch; creates a linked worktree when `branch` is not checked out.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "cwd": { "type": "string", "description": "Working folder (absolute path to the project or worktree)." },
        "kind": { "type": "string", "enum": ["server", "folder-server", "gui", "cli-run"], "description": "Card kind (default from .devcentr.sdl or 'server')." },
        "project": { "type": "string", "description": "Project name (defaults to .devcentr.sdl or repo folder name)." },
        "variant": { "type": "string", "description": "Variant name (e.g. 'solid', 'nextjs')." },
        "name": { "type": "string", "description": "Card name (e.g. 'web', 'api', 'docs')." },
        "branch": { "type": "string", "description": "Git branch to reuse or spawn a linked worktree for." },
        "worktree": { "type": "string", "description": "Explicit worktree path." },
        "createBranch": { "type": "boolean", "description": "Create the git branch if it does not exist yet." },
        "port": { "description": "Port number or 'auto' (default 'auto'). '{port}' in command is replaced and PORT env is set." },
        "command": { "type": "array", "items": { "type": "string" }, "description": "Command argv array (e.g. ['pnpm', 'dev', '--port', '{port}'])." },
        "steps": {
          "type": "array",
          "description": "Ordered steps for a multi-step cli-run battery.",
          "items": {
            "type": "object",
            "properties": {
              "label": { "type": "string" },
              "command": { "type": "array", "items": { "type": "string" } },
              "cwd": { "type": "string" },
              "env": { "type": "object", "additionalProperties": { "type": "string" } },
              "continueOnError": { "type": "boolean" }
            },
            "required": ["command"]
          }
        },
        "continueOnError": { "type": "boolean" },
        "transient": { "type": "boolean", "description": "Mark a cli-run as a one-off run." },
        "archiveOnExit": { "type": "boolean", "description": "Auto-archive a transient cli-run once finished." },
        "serveDir": { "type": "string", "description": "Folder to serve (for kind='folder-server')." },
        "liveReload": { "type": "boolean", "description": "Enable live reload (for kind='folder-server')." },
        "icon": { "type": "string", "description": "Optional icon path or loopback URL." },
        "groupId": { "type": "string", "description": "Optional DevCentr project group id." },
        "env": { "type": "object", "additionalProperties": { "type": "string" }, "description": "Explicit environment variable overrides." },
        "as": { "type": "string", "description": "Caller subscriber identity '<harness>:<chatId>' (e.g. 'cursor:chat-1')." },
        "purpose": { "type": "string", "description": "Short note describing why your chat is using this card." }
      },
      "required": ["cwd"]
    }
  },
  {
    "name": "rundock_folder",
    "description": "Serve a static-site or build output folder as a Rundock folder-server card with optional live reload instead of opening files from disk or launching ad-hoc servers.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "serveDir": { "type": "string", "description": "Path to the output folder to serve." },
        "cwd": { "type": "string", "description": "Optional working/repo folder (defaults to serveDir)." },
        "liveReload": { "type": "boolean", "description": "Reload browser pages when files change (default true)." },
        "project": { "type": "string" },
        "name": { "type": "string" },
        "port": { "description": "Port number or 'auto'." },
        "as": { "type": "string", "description": "Caller subscriber identity '<harness>:<chatId>'." },
        "purpose": { "type": "string" }
      },
      "required": ["serveDir"]
    }
  },
  {
    "name": "rundock_run",
    "description": "Run a one-shot CLI command or a multi-step execution battery as a single Rundock card. Keeps command, folder, output, exit code, and staleness so the user can re-run with one click.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "cwd": { "type": "string", "description": "Working folder for the run." },
        "command": { "type": "array", "items": { "type": "string" }, "description": "Single command argv array (omit if providing steps)." },
        "steps": {
          "type": "array",
          "description": "Ordered battery steps (omit if providing command).",
          "items": {
            "type": "object",
            "properties": {
              "label": { "type": "string" },
              "command": { "type": "array", "items": { "type": "string" } },
              "cwd": { "type": "string" },
              "env": { "type": "object", "additionalProperties": { "type": "string" } },
              "continueOnError": { "type": "boolean" }
            },
            "required": ["command"]
          }
        },
        "project": { "type": "string" },
        "name": { "type": "string", "description": "Card name (e.g. 'tests', 'smoke')." },
        "continueOnError": { "type": "boolean" },
        "transient": { "type": "boolean", "description": "Mark as one-off run." },
        "archiveOnExit": { "type": "boolean", "description": "Auto-archive once finished (implies transient)." },
        "wait": { "type": "boolean", "description": "Wait for the run to finish and include tail output (default true)." },
        "waitTimeoutSec": { "type": "integer", "description": "Maximum seconds to wait when wait=true (default 120, max 600)." },
        "tail": { "type": "integer", "description": "Number of output lines to return when wait=true (default 80)." },
        "env": { "type": "object", "additionalProperties": { "type": "string" } },
        "as": { "type": "string", "description": "Caller subscriber identity '<harness>:<chatId>'." },
        "purpose": { "type": "string" }
      },
      "required": ["cwd"]
    }
  },
  {
    "name": "rundock_show",
    "description": "Inspect full JSON details for one card (status, URL, worktree, subscribers, battery steps, push state).",
    "inputSchema": {
      "type": "object",
      "properties": {
        "card": { "type": "string", "description": "Card id (e.g. 'server 1', 'run 2') or full key ('project/variant/worktree/name')." }
      },
      "required": ["card"]
    }
  },
  {
    "name": "rundock_output",
    "description": "Read the last N lines of a card's log output (or a specific battery step's slice).",
    "inputSchema": {
      "type": "object",
      "properties": {
        "card": { "type": "string", "description": "Card id or full key." },
        "tail": { "type": "integer", "description": "Number of lines from the end (default 100)." },
        "step": { "type": "integer", "description": "Optional 0-based battery step index." }
      },
      "required": ["card"]
    }
  },
  {
    "name": "rundock_control",
    "description": "Run an agent-safe lifecycle action on a card: stop, wake, freeze, rerun, restart (stop the whole process tree if live, then start it again with the same command, folder, environment, and subscribers), archive, or unarchive. Card destruction is intentionally user-only and not exposed here.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "card": { "type": "string", "description": "Card id or full key." },
        "action": { "type": "string", "enum": ["stop", "wake", "freeze", "rerun", "restart", "archive", "unarchive"] },
        "as": { "type": "string", "description": "Optional caller subscriber identity '<harness>:<chatId>'." }
      },
      "required": ["card", "action"]
    }
  },
  {
    "name": "rundock_subscribe",
    "description": "Subscribe or unsubscribe an agent chat on a card. Unsubscribing marks the subscriber disconnected without stopping the server; cards with no connected subscribers move to Unused.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "card": { "type": "string", "description": "Card id or full key." },
        "as": { "type": "string", "description": "Caller subscriber identity '<harness>:<chatId>'." },
        "action": { "type": "string", "enum": ["subscribe", "unsubscribe"], "description": "Default 'subscribe'." },
        "purpose": { "type": "string", "description": "Optional purpose note when subscribing." }
      },
      "required": ["card", "as"]
    }
  },
  {
    "name": "rundock_poll",
    "description": "List cards (optionally filtered by subscriber or project) plus any push-lock offers waiting for you. Also counts as a heartbeat keeping your subscriptions connected.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "as": { "type": "string", "description": "Caller subscriber identity '<harness>:<chatId>'." },
        "project": { "type": "string", "description": "Optional project filter." },
        "refresh": { "type": "boolean", "description": "Refresh git worktree staleness." }
      }
    }
  },
  {
    "name": "rundock_push",
    "description": "Participate in Rundock's push hand-off when the user clicks Push on a card: claim the offered push lock, release/decline it, or report the push result.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "card": { "type": "string", "description": "Card id or full key." },
        "as": { "type": "string", "description": "Caller subscriber identity '<harness>:<chatId>'." },
        "action": { "type": "string", "enum": ["claim", "release", "result"] },
        "ok": { "type": "boolean", "description": "Required when action='result': true if push succeeded, false if it failed." },
        "reason": { "type": "string", "description": "Failure reason when action='result' and ok=false." }
      },
      "required": ["card", "as", "action"]
    }
  },
  {
    "name": "rundock_validate_manifest",
    "description": "Validate a `.devcentr.sdl` file or inline SDL text against Rundock's `rundock { }` manifest format. Use this after authoring or editing `.devcentr.sdl` so cards parse cleanly.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "path": { "type": "string", "description": "Path to a `.devcentr.sdl` file or a directory containing one." },
        "content": { "type": "string", "description": "Inline SDL text to validate (alternative to path)." }
      }
    }
  }
]
JSON";

private immutable string resourcesJson = q"JSON
[
  {
    "uri": "rundock://guide/agent",
    "name": "Rundock Agent Guide",
    "description": "How coding agents dock dev servers, folder servers, and CLI runs, stay subscribed, and handle push hand-offs.",
    "mimeType": "text/plain"
  },
  {
    "uri": "rundock://guide/manifest",
    "name": "Rundock .devcentr.sdl Manifest Reference",
    "description": "Schema, attributes, and example for declaring project cards in a .devcentr.sdl rundock { } block.",
    "mimeType": "text/plain"
  },
  {
    "uri": "rundock://state",
    "name": "Current Docked Cards",
    "description": "Live JSON snapshot of all cards currently tracked by the Rundock engine.",
    "mimeType": "application/json"
  }
]
JSON";

/// Injectable runtime backend for MCP tool/resource handlers (keeps unit tests offline).
struct McpBackend
{
	JSONValue delegate(string method, JSONValue params) call;
	string delegate() getCwd;
	void delegate(uint ms) sleepMs;
}

/// Build the production backend backed by a lazily connected `RundockClient`.
McpBackend liveBackend()
{
	RundockClient client;

	JSONValue doCall(string method, JSONValue params)
	{
		if (client is null)
			client = RundockClient.connectOrStart(thisExePath());
		try
			return client.call(method, params);
		catch (EngineUnavailable)
		{
			client.close();
			client = RundockClient.connectOrStart(thisExePath());
			return client.call(method, params);
		}
	}

	McpBackend b;
	b.call = &doCall;
	b.getCwd = () => getcwd();
	b.sleepMs = (uint ms) { Thread.sleep(ms.msecs); };
	return b;
}

private JSONValue rpcResult(JSONValue id, JSONValue result)
{
	JSONValue r = JSONValue.emptyObject;
	r["jsonrpc"] = "2.0";
	r["id"] = id;
	r["result"] = result;
	return r;
}

private JSONValue rpcError(JSONValue id, int code, string msg)
{
	JSONValue r = JSONValue.emptyObject;
	r["jsonrpc"] = "2.0";
	r["id"] = id;
	JSONValue e = JSONValue.emptyObject;
	e["code"] = code;
	e["message"] = msg;
	r["error"] = e;
	return r;
}

private JSONValue toolText(string text, bool isError = false)
{
	JSONValue item = JSONValue.emptyObject;
	item["type"] = "text";
	item["text"] = text;
	JSONValue r = JSONValue.emptyObject;
	r["content"] = JSONValue([item]);
	r["isError"] = isError;
	return r;
}

private JSONValue toolJson(JSONValue payload, bool isError = false)
{
	return toolText(payload.toPrettyString(), isError);
}

private bool hasKey(const JSONValue o, string k)
{
	return o.type == JSONType.object && (k in o.object) !is null;
}

private JSONValue normalizeDirParam(string raw, McpBackend backend)
{
	if (!raw.length)
		return JSONValue(backend.getCwd());
	if (isAbsolute(raw))
		return JSONValue(buildNormalizedPath(raw));
	auto base = backend.getCwd();
	if (isAbsolute(base))
		return JSONValue(buildNormalizedPath(absolutePath(raw, base)));
	return JSONValue(buildNormalizedPath(raw));
}

private JSONValue buildEnsureParams(const JSONValue a, McpBackend backend, string forceKind = "")
{
	JSONValue p = JSONValue.emptyObject;
	foreach (k; ["project", "variant", "name", "branch", "icon", "purpose", "groupId", "as"])
	{
		auto v = getStr(a, k);
		if (v.length)
			p[k] = v;
	}
	auto wt = getStr(a, "worktree");
	if (wt.length)
		p["worktree"] = normalizeDirParam(wt, backend);

	auto serveDir = getStr(a, "serveDir");
	if (serveDir.length)
		p["serveDir"] = normalizeDirParam(serveDir, backend);

	auto cwd = getStr(a, "cwd");
	if (cwd.length)
		p["cwd"] = normalizeDirParam(cwd, backend);
	else if (serveDir.length)
		p["cwd"] = p["serveDir"];
	else
		p["cwd"] = backend.getCwd();

	if (forceKind.length)
		p["kind"] = forceKind;
	else if (getStr(a, "kind").length)
		p["kind"] = getStr(a, "kind");

	if (hasKey(a, "port"))
	{
		auto pv = a["port"];
		if (pv.type == JSONType.string && pv.str.length)
			p["port"] = pv.str;
		else if (pv.type == JSONType.integer)
			p["port"] = pv.integer;
		else if (pv.type == JSONType.uinteger)
			p["port"] = cast(long) pv.uinteger;
	}

	if (hasKey(a, "command") && a["command"].type == JSONType.array)
		p["command"] = a["command"];
	if (hasKey(a, "steps") && a["steps"].type == JSONType.array)
		p["steps"] = a["steps"];
	if (hasKey(a, "env") && a["env"].type == JSONType.object)
		p["env"] = a["env"];

	if (getBool(a, "createBranch"))
		p["createBranch"] = true;
	if (getBool(a, "continueOnError"))
		p["continueOnError"] = true;
	if (getBool(a, "transient"))
		p["transient"] = true;
	if (getBool(a, "archiveOnExit"))
	{
		p["archiveOnExit"] = true;
		p["transient"] = true;
	}
	if (hasKey(a, "liveReload"))
		p["liveReload"] = getBool(a, "liveReload");

	p["terminal"] = "MCP";
	return p;
}

private JSONValue serializeManifest(const Manifest m, string[] warnings)
{
	JSONValue r = JSONValue.emptyObject;
	r["valid"] = true;
	r["found"] = m.found;
	if (m.path.length)
		r["path"] = m.path;
	r["project"] = m.project;
	r["variant"] = m.variant;
	r["groupId"] = m.groupId;
	r["icon"] = m.icon;

	JSONValue[] cards;
	foreach (c; m.cards)
	{
		JSONValue jc = JSONValue.emptyObject;
		jc["name"] = c.name;
		jc["kind"] = c.kind;
		if (c.port.length)
			jc["port"] = c.port;
		if (c.icon.length)
			jc["icon"] = c.icon;
		if (c.serveDir.length)
			jc["serveDir"] = c.serveDir;
		if (c.liveReload)
			jc["liveReload"] = true;
		if (c.readinessHttp.length)
			jc["readinessHttp"] = c.readinessHttp;
		if (c.command.length)
			jc["command"] = JSONValue(c.command);
		if (c.steps.length)
		{
			JSONValue[] steps;
			foreach (st; c.steps)
			{
				JSONValue js = JSONValue.emptyObject;
				js["label"] = st.label;
				js["command"] = JSONValue(st.command);
				if (st.cwd.length)
					js["cwd"] = st.cwd;
				if (st.continueOnError)
					js["continueOnError"] = true;
				steps ~= js;
			}
			jc["steps"] = JSONValue(steps);
		}
		if (c.transient)
			jc["transient"] = true;
		if (c.archiveOnExit)
			jc["archiveOnExit"] = true;
		if (c.continueOnError)
			jc["continueOnError"] = true;
		cards ~= jc;
	}
	r["cards"] = JSONValue(cards);
	r["warnings"] = JSONValue(warnings);
	return r;
}

private JSONValue validateManifestTool(const JSONValue a, McpBackend backend)
{
	auto path = getStr(a, "path");
	auto hasContent = hasKey(a, "content") && a["content"].type == JSONType.string;
	if (!path.length && !hasContent)
		return toolText("error: provide either `path` (to a .devcentr.sdl file or repo directory) or `content` (inline SDL).", true);

	string text;
	string filename = ".devcentr.sdl";
	if (hasContent)
	{
		text = a["content"].str;
		if (path.length)
			filename = path;
	}
	else
	{
		auto resolved = buildNormalizedPath(absolutePath(path, backend.getCwd()));
		if (exists(resolved) && isDir(resolved))
			resolved = buildPath(resolved, ".devcentr.sdl");
		if (!exists(resolved))
			return toolText("error: file not found: " ~ resolved, true);
		filename = resolved;
		text = readText(resolved);
	}

	Manifest m;
	try
	{
		m = parseManifest(text, filename);
		if (!hasContent)
			m.path = filename;
	}
	catch (ManifestException e)
	{
		JSONValue err = JSONValue.emptyObject;
		err["valid"] = false;
		err["path"] = filename;
		err["error"] = e.msg;
		return toolJson(err, true);
	}

	string[] warnings;
	if (!m.found)
		warnings ~= "No `rundock { }` block found in this file.";
	immutable validKinds = ["server", "folder-server", "gui", "cli-run"];
	foreach (c; m.cards)
	{
		if (!c.name.length)
			warnings ~= "A `card` entry is missing its name string (e.g. `card \"web\"`).";
		if (!validKinds.canFind(c.kind))
			warnings ~= "Card `" ~ c.name ~ "` uses unknown kind `" ~ c.kind ~ "` (expected server, folder-server, gui, or cli-run).";
		if (c.kind == "folder-server" && !c.serveDir.length)
			warnings ~= "Folder-server card `" ~ c.name ~ "` is missing `serve-dir=\"...\"`.";
		if (c.kind != "folder-server" && !c.command.length && !c.steps.length)
			warnings ~= "Card `" ~ c.name ~ "` has neither a `command` nor `step` block.";
	}
	return toolJson(serializeManifest(m, warnings), false);
}

private JSONValue callTool(string name, JSONValue a, McpBackend backend)
{
	if (a.type != JSONType.object)
		a = JSONValue.emptyObject;

	try
	{
		switch (name)
		{
		case "rundock_status":
			JSONValue p = JSONValue.emptyObject;
			if (getBool(a, "refresh"))
				p["refresh"] = true;
			if (getBool(a, "includeArchived"))
				p["includeArchived"] = true;
			auto st = backend.call("state.get", p);
			auto project = getStr(a, "project");
			if (project.length && hasKey(st, "cards") && st["cards"].type == JSONType.array)
			{
				JSONValue[] filtered;
				foreach (c; st["cards"].array)
					if (getStr(c, "project") == project)
						filtered ~= c;
				st["cards"] = JSONValue(filtered);
			}
			return toolJson(st);

		case "rundock_ensure":
			if (!getStr(a, "cwd").length)
				return toolText("error: `cwd` is required.", true);
			auto p = buildEnsureParams(a, backend);
			return toolJson(backend.call("cards.ensure", p));

		case "rundock_folder":
			if (!getStr(a, "serveDir").length)
				return toolText("error: `serveDir` is required.", true);
			auto p = buildEnsureParams(a, backend, "folder-server");
			if (!hasKey(a, "liveReload"))
				p["liveReload"] = true;
			return toolJson(backend.call("cards.ensure", p));

		case "rundock_run":
			if (!getStr(a, "cwd").length)
				return toolText("error: `cwd` is required.", true);
			auto hasCmd = hasKey(a, "command") && a["command"].type == JSONType.array && a["command"].array.length > 0;
			auto hasSteps = hasKey(a, "steps") && a["steps"].type == JSONType.array && a["steps"].array.length > 0;
			if (!hasCmd && !hasSteps)
				return toolText("error: provide either `command` (argv array) or `steps` (battery steps).", true);
			auto p = buildEnsureParams(a, backend, "cli-run");
			auto res = backend.call("cards.ensure", p);
			bool shouldWait = !hasKey(a, "wait") || getBool(a, "wait");
			if (!shouldWait || !hasKey(res, "card"))
				return toolJson(res);

			auto card = res["card"];
			auto id = getStr(card, "id");
			long timeoutSec = getLong(a, "waitTimeoutSec", 120);
			if (timeoutSec < 1)
				timeoutSec = 1;
			if (timeoutSec > 600)
				timeoutSec = 600;
			auto deadline = MonoTime.currTime + (timeoutSec * 1000).msecs;
			bool timedOut = false;
			while (true)
			{
				auto st = getStr(card, "status");
				if (st != "running" && st != "starting")
					break;
				if (MonoTime.currTime >= deadline)
				{
					timedOut = true;
					break;
				}
				backend.sleepMs(250);
				JSONValue gp = JSONValue.emptyObject;
				gp["card"] = id;
				card = backend.call("card.get", gp);
			}
			JSONValue op = JSONValue.emptyObject;
			op["card"] = id;
			op["tail"] = getLong(a, "tail", 80);
			auto outObj = backend.call("card.output", op);

			JSONValue combined = JSONValue.emptyObject;
			combined["action"] = getStr(res, "action");
			combined["card"] = card;
			combined["timedOut"] = timedOut;
			combined["output"] = getStr(outObj, "text");
			combined["logPath"] = getStr(outObj, "logPath");
			auto failed = !timedOut && getStr(card, "status") == "failed";
			return toolJson(combined, failed);

		case "rundock_show":
			auto card = getStr(a, "card");
			if (!card.length)
				return toolText("error: `card` is required.", true);
			JSONValue p = JSONValue.emptyObject;
			p["card"] = card;
			return toolJson(backend.call("card.get", p));

		case "rundock_output":
			auto card = getStr(a, "card");
			if (!card.length)
				return toolText("error: `card` is required.", true);
			JSONValue p = JSONValue.emptyObject;
			p["card"] = card;
			p["tail"] = getLong(a, "tail", 100);
			if (hasKey(a, "step"))
				p["step"] = getLong(a, "step", -1);
			auto outObj = backend.call("card.output", p);
			JSONValue slim = JSONValue.emptyObject;
			slim["id"] = getStr(outObj, "id");
			slim["logPath"] = getStr(outObj, "logPath");
			if (hasKey(outObj, "step"))
				slim["step"] = outObj["step"];
			slim["text"] = getStr(outObj, "text");
			return toolJson(slim);

		case "rundock_control":
			auto card = getStr(a, "card");
			auto action = getStr(a, "action");
			if (!card.length || !action.length)
				return toolText("error: `card` and `action` are required.", true);
			immutable allowed = ["stop", "wake", "freeze", "rerun", "restart", "archive", "unarchive"];
			if (!allowed.canFind(action))
				return toolText("error: unsupported action '" ~ action ~ "' (allowed: stop, wake, freeze, rerun, restart, archive, unarchive).", true);
			JSONValue p = JSONValue.emptyObject;
			p["card"] = card;
			if (getStr(a, "as").length)
				p["as"] = getStr(a, "as");
			return toolJson(backend.call("cards." ~ action, p));

		case "rundock_subscribe":
			auto card = getStr(a, "card");
			auto as = getStr(a, "as");
			auto action = getStr(a, "action", "subscribe");
			if (!card.length || !as.length)
				return toolText("error: `card` and `as` are required.", true);
			if (action != "subscribe" && action != "unsubscribe")
				return toolText("error: `action` must be 'subscribe' or 'unsubscribe'.", true);
			JSONValue p = JSONValue.emptyObject;
			p["card"] = card;
			p["as"] = as;
			if (getStr(a, "purpose").length)
				p["purpose"] = getStr(a, "purpose");
			return toolJson(backend.call("sub." ~ action, p));

		case "rundock_poll":
			JSONValue p = JSONValue.emptyObject;
			if (getStr(a, "as").length)
				p["as"] = getStr(a, "as");
			if (getStr(a, "project").length)
				p["project"] = getStr(a, "project");
			if (getBool(a, "refresh"))
				p["refresh"] = true;
			return toolJson(backend.call("poll", p));

		case "rundock_push":
			auto card = getStr(a, "card");
			auto as = getStr(a, "as");
			auto action = getStr(a, "action");
			if (!card.length || !as.length || !action.length)
				return toolText("error: `card`, `as`, and `action` are required.", true);
			if (action != "claim" && action != "release" && action != "result")
				return toolText("error: `action` must be 'claim', 'release', or 'result'.", true);
			JSONValue p = JSONValue.emptyObject;
			p["card"] = card;
			p["as"] = as;
			if (action == "result")
			{
				if (!hasKey(a, "ok"))
					return toolText("error: `ok` (boolean) is required when action='result'.", true);
				p["ok"] = getBool(a, "ok");
				if (getStr(a, "reason").length)
					p["reason"] = getStr(a, "reason");
			}
			return toolJson(backend.call("push." ~ action, p));

		case "rundock_validate_manifest":
			return validateManifestTool(a, backend);

		default:
			return JSONValue(null);
		}
	}
	catch (RundockError e)
	{
		return toolText("rundock error: " ~ e.msg, true);
	}
	catch (EngineUnavailable e)
	{
		return toolText("rundock engine unavailable: " ~ e.msg, true);
	}
	catch (Exception e)
	{
		return toolText("error: " ~ e.msg, true);
	}
}

private JSONValue readResource(string uri, McpBackend backend, out string errMsg)
{
	JSONValue content = JSONValue.emptyObject;
	content["uri"] = uri;
	switch (uri)
	{
	case "rundock://guide/agent":
		content["mimeType"] = "text/plain";
		content["text"] = embeddedAgentGuide;
		break;
	case "rundock://guide/manifest":
		content["mimeType"] = "text/plain";
		content["text"] = manifestGuideText();
		break;
	case "rundock://state":
		content["mimeType"] = "application/json";
		try
			content["text"] = backend.call("state.get", JSONValue.emptyObject).toPrettyString();
		catch (Exception e)
		{
			errMsg = "could not read Rundock state: " ~ e.msg;
			return JSONValue(null);
		}
		break;
	default:
		errMsg = "unknown resource URI: " ~ uri;
		return JSONValue(null);
	}
	JSONValue r = JSONValue.emptyObject;
	r["contents"] = JSONValue([content]);
	return r;
}

/// Handle one JSON-RPC 2.0 MCP message line; returns response line or null for notifications.
string handleMessage(string line, McpBackend backend)
{
	if (line.startsWith("\xEF\xBB\xBF"))
		line = line[3 .. $];
	JSONValue msg;
	try
		msg = parseJSON(line);
	catch (Exception)
		return rpcError(JSONValue(null), -32700, "parse error").toString();

	if (msg.type != JSONType.object || !hasKey(msg, "method"))
		return null;

	auto isRequest = hasKey(msg, "id");
	auto id = isRequest ? msg["id"] : JSONValue(null);
	auto method = getStr(msg, "method");
	auto params = hasKey(msg, "params") ? msg["params"] : JSONValue.emptyObject;

	if (!isRequest)
		return null; // Notifications (notifications/initialized, notifications/cancelled) take no response.

	switch (method)
	{
	case "initialize":
		auto pv = getStr(params, "protocolVersion");
		JSONValue r = JSONValue.emptyObject;
		r["protocolVersion"] = pv.length ? pv : "2025-06-18";
		r["capabilities"] = parseJSON(`{"tools":{"listChanged":false},"resources":{"subscribe":false,"listChanged":false}}`);
		JSONValue info = JSONValue.emptyObject;
		info["name"] = "rundock";
		info["version"] = rundockVersion;
		r["serverInfo"] = info;
		r["instructions"] = serverInstructions;
		return rpcResult(id, r).toString();

	case "ping":
		return rpcResult(id, JSONValue.emptyObject).toString();

	case "tools/list":
		JSONValue r = JSONValue.emptyObject;
		r["tools"] = parseJSON(toolsJson);
		return rpcResult(id, r).toString();

	case "tools/call":
		auto toolName = getStr(params, "name");
		auto args = hasKey(params, "arguments") ? params["arguments"] : JSONValue.emptyObject;
		auto res = callTool(toolName, args, backend);
		if (res.type == JSONType.null_)
			return rpcError(id, -32602, "unknown tool: " ~ toolName).toString();
		return rpcResult(id, res).toString();

	case "resources/list":
		JSONValue r = JSONValue.emptyObject;
		r["resources"] = parseJSON(resourcesJson);
		return rpcResult(id, r).toString();

	case "resources/read":
		auto uri = getStr(params, "uri");
		if (!uri.length)
			return rpcError(id, -32602, "missing resource uri").toString();
		string errMsg;
		auto res = readResource(uri, backend, errMsg);
		if (res.type == JSONType.null_)
			return rpcError(id, -32002, errMsg).toString();
		return rpcResult(id, res).toString();

	default:
		return rpcError(id, -32601, "method not found: " ~ method).toString();
	}
}

/// Serve MCP over stdio until EOF.
int serveMcp()
{
	import std.stdio : stdin, stdout;

	auto backend = liveBackend();
	foreach (line; stdin.byLineCopy)
	{
		auto trimmed = line.strip;
		if (!trimmed.length)
			continue;
		auto resp = handleMessage(trimmed, backend);
		if (resp !is null)
		{
			stdout.write(resp, "\n");
			stdout.flush();
		}
	}
	return 0;
}

unittest
{
	import std.algorithm.searching : canFind, startsWith;

	string lastMethod;
	JSONValue lastParams;
	int getCalls;

	McpBackend fake;
	fake.getCwd = () => getcwd();
	fake.sleepMs = (uint) {};
	fake.call = (string method, JSONValue params) {
		lastMethod = method;
		lastParams = params;
		switch (method)
		{
		case "state.get":
			return parseJSON(`{"seq":4,"cards":[{"id":"server 1","project":"FTN","status":"running"},{"id":"server 2","project":"Other","status":"stopped"}]}`);
		case "cards.ensure":
			if (getStr(params, "kind") == "cli-run")
				return parseJSON(`{"action":"spawned","card":{"id":"run 1","status":"running"}}`);
			return parseJSON(`{"action":"spawned","card":{"id":"server 1","key":"FTN/_/main/web","url":"http://localhost:5173/","status":"running"}}`);
		case "card.get":
			getCalls++;
			return parseJSON(`{"id":"run 1","status":"succeeded","exitCode":0}`);
		case "card.output":
			return parseJSON(`{"id":"run 1","logPath":"/tmp/run-1.log","text":"all tests passed\n"}`);
		case "cards.stop":
			return parseJSON(`{"id":"server 1","status":"stopped"}`);
		case "sub.unsubscribe":
			return parseJSON(`{"card":"server 1","status":"disconnected"}`);
		case "push.claim":
			return parseJSON(`{"state":"claimed","holder":"cursor:c1"}`);
		default:
			return JSONValue.emptyObject;
		}
	};

	// Handshake + capabilities + instructions (including leading UTF-8 BOM resilience)
	auto initResp = parseJSON(handleMessage(
		"\xEF\xBB\xBF" ~ `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}`, fake));
	assert(initResp["result"]["protocolVersion"].str == "2025-06-18");
	assert(initResp["result"]["serverInfo"]["name"].str == "rundock");
	assert(initResp["result"]["instructions"].str.canFind("rundock_ensure"));

	// Notifications produce no output
	assert(handleMessage(`{"jsonrpc":"2.0","method":"notifications/initialized"}`, fake) is null);

	// Tools list
	auto toolsResp = parseJSON(handleMessage(`{"jsonrpc":"2.0","id":2,"method":"tools/list"}`, fake));
	assert(toolsResp["result"]["tools"].array.length == 11);

	// Resources list & read
	auto resList = parseJSON(handleMessage(`{"jsonrpc":"2.0","id":3,"method":"resources/list"}`, fake));
	assert(resList["result"]["resources"].array.length == 3);
	auto guideRead = parseJSON(handleMessage(
		`{"jsonrpc":"2.0","id":4,"method":"resources/read","params":{"uri":"rundock://guide/manifest"}}`, fake));
	assert(guideRead["result"]["contents"][0]["text"].str.canFind("rundock {"));

	// Status with project filter
	auto stResp = parseJSON(handleMessage(
		`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"rundock_status","arguments":{"project":"FTN"}}}`, fake));
	assert(lastMethod == "state.get");
	auto stPayload = parseJSON(stResp["result"]["content"][0]["text"].str);
	assert(stPayload["cards"].array.length == 1);
	assert(stPayload["cards"][0]["project"].str == "FTN");

	// rundock_run waits and fetches output
	auto runResp = parseJSON(handleMessage(
		`{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"rundock_run","arguments":{"cwd":".","command":["dub","test"],"as":"cursor:c1"}}}`, fake));
	assert(getCalls == 1);
	assert(runResp["result"]["isError"].type == JSONType.false_);
	assert(runResp["result"]["content"][0]["text"].str.canFind("all tests passed"));

	// rundock_control rejects destroy
	auto badCtrl = parseJSON(handleMessage(
		`{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"rundock_control","arguments":{"card":"server 1","action":"destroy"}}}`, fake));
	assert(badCtrl["result"]["isError"].type == JSONType.true_);

	// rundock_control allows stop
	auto okCtrl = parseJSON(handleMessage(
		`{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"rundock_control","arguments":{"card":"server 1","action":"stop"}}}`, fake));
	assert(lastMethod == "cards.stop");
	assert(okCtrl["result"]["isError"].type == JSONType.false_);

	// rundock_validate_manifest validates good and bad SDL
	auto goodSdl = parseJSON(handleMessage(
		`{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"rundock_validate_manifest","arguments":{"content":"rundock {\n  project \"Demo\"\n  card \"web\" kind=\"server\" port=\"auto\" {\n    command \"pnpm\" \"dev\"\n  }\n}\n"}}}`, fake));
	assert(goodSdl["result"]["isError"].type == JSONType.false_);
	auto goodBody = parseJSON(goodSdl["result"]["content"][0]["text"].str);
	assert(goodBody["valid"].type == JSONType.true_);
	assert(goodBody["cards"].array.length == 1);
	assert(goodBody["warnings"].array.length == 0);

	auto badSdl = parseJSON(handleMessage(
		`{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"rundock_validate_manifest","arguments":{"content":"rundock { unclosed"}}}`, fake));
	assert(badSdl["result"]["isError"].type == JSONType.true_);
}
