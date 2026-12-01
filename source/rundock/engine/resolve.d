/// Turn request params into a resolved Spec: CLI/RPC fields first, then the
/// `.devcentr.sdl` manifest, then inference from git and folder names.
/// Every filled field records its provenance (`cli`, `devcentr.sdl`, `inferred`).
module rundock.engine.resolve;

import std.file : exists, isDir, getcwd;
import std.json;
import std.path : baseName, buildPath, dirName, isAbsolute, relativePath, stripExtension;

import rundock.client.protocol : Kind, sanitize, isKind;
import rundock.engine.identity;
import rundock.engine.manifest;
import rundock.engine.model : BatteryStep, getStr, getBool, Worktree;
import rundock.engine.registry : Spec, RpcError, ErrCode;

private BatteryStep[] parseStepsParam(const JSONValue p)
{
	BatteryStep[] out_;
	if (p.type != JSONType.object)
		return out_;
	auto v = "steps" in p.object;
	if (v is null || v.type != JSONType.array)
		return out_;
	foreach (idx, e; v.array)
	{
		if (e.type != JSONType.object)
			throw new RpcError(ErrCode.invalidParams, "each step must be an object");
		BatteryStep st;
		st.label = getStr(e, "label");
		st.cwd = getStr(e, "cwd");
		st.continueOnError = getBool(e, "continueOnError");
		st.command = strArray(e, "command");
		if (!st.command.length)
			throw new RpcError(ErrCode.invalidParams, "battery step is missing command");
		if (!st.label.length)
			st.label = baseName(st.command[0]).stripExtension;
		if (auto ev = "env" in e.object)
			if (ev.type == JSONType.object)
				foreach (k, val; ev.object)
					st.env[k] = val.str;
		out_ ~= st;
	}
	return out_;
}

private string[] strArray(const JSONValue p, string k)
{
	string[] o;
	if (p.type != JSONType.object)
		return o;
	auto v = k in p.object;
	if (v is null || v.type != JSONType.array)
		return o;
	foreach (e; v.array)
		o ~= e.str;
	return o;
}

/// Default card name for a kind.
string defaultName(string kind, const string[] command)
{
	switch (kind)
	{
	case Kind.folderServer:
		return "site";
	case Kind.gui:
		return command.length ? sanitize(baseName(command[0]).stripExtension) : "app";
	case Kind.cliRun:
		return command.length ? sanitize(baseName(command[0]).stripExtension) : "run";
	default:
		return "web";
	}
}

/// Resolve `p` (the JSON params of cards.ensure / cards.start) into a Spec.
Spec resolveSpec(const JSONValue p)
{
	Spec s;
	string cwd0 = getStr(p, "cwd");
	if (!cwd0.length)
		cwd0 = getcwd();
	cwd0 = normPath(cwd0);
	string wtParam = getStr(p, "worktree");
	string base = wtParam.length ? normPath(wtParam) : cwd0;
	if (!exists(base) || !isDir(base))
		throw new RpcError(ErrCode.invalidParams, "folder does not exist: " ~ base);

	string runCwd = wtParam.length ? base : cwd0;
	auto w = probe(base);
	auto branch = getStr(p, "branch");
	if (branch.length)
	{
		if (!w.path.length)
			throw new RpcError(ErrCode.invalidParams, "--branch needs a git repository; " ~ base ~ " is not in one");
		if (w.branch != branch)
		{
			string rel = relativePath(base, w.path);
			string path;
			try
				path = locateOrCreateWorktree(base, branch, getBool(p, "createBranch"));
			catch (IdentityException e)
				throw new RpcError(ErrCode.domain, e.msg);
			w = probe(path);
			runCwd = (rel.length && rel != ".") ? buildPath(path, rel) : path;
			if (!exists(runCwd))
				runCwd = path;
		}
	}
	s.worktree = w;

	auto m = loadManifest(w.path.length ? w.path : base);
	if (!m.found && runCwd != (w.path.length ? w.path : base))
		m = loadManifest(runCwd);

	string kindP = getStr(p, "kind");
	string nameP = getStr(p, "name");
	const(ManifestCard)* mc;
	if (m.found)
	{
		if (nameP.length)
			mc = m.card(nameP);
		else
			foreach (ref c; m.cards)
				if (!kindP.length || c.kind == kindP)
				{
					mc = &c;
					break;
				}
	}

	void pick(ref string field, string key, string fromCli, string fromManifest, string inferred)
	{
		if (fromCli.length)
		{
			field = fromCli;
			s.provenance[key] = "cli";
		}
		else if (fromManifest.length)
		{
			field = fromManifest;
			s.provenance[key] = "devcentr.sdl";
		}
		else if (inferred.length)
		{
			field = inferred;
			s.provenance[key] = "inferred";
		}
	}

	auto stepsP = parseStepsParam(p);
	auto defaultKind = stepsP.length ? Kind.cliRun : Kind.server;
	pick(s.kind, "kind", kindP, mc ? mc.kind : "", defaultKind);
	if (!isKind(s.kind))
		throw new RpcError(ErrCode.invalidParams, "unknown kind '" ~ s.kind ~ "'");

	if (stepsP.length)
	{
		s.steps = stepsP;
		s.provenance["steps"] = "cli";
	}
	else if (mc && mc.steps.length)
	{
		foreach (ms; mc.steps)
		{
			BatteryStep st;
			st.label = ms.label.length ? ms.label : baseName(ms.command[0]).stripExtension;
			st.command = ms.command.dup;
			st.cwd = ms.cwd;
			foreach (k, v; ms.env)
				st.env[k] = v;
			st.continueOnError = ms.continueOnError;
			s.steps ~= st;
		}
		s.provenance["steps"] = "devcentr.sdl";
	}
	s.continueOnError = getBool(p, "continueOnError") || (mc && mc.continueOnError);
	s.archiveOnExit = getBool(p, "archiveOnExit") || (mc && mc.archiveOnExit);
	s.transient = getBool(p, "transient") || s.archiveOnExit || (mc && mc.transient);

	auto cmdP = strArray(p, "command");
	if (cmdP.length)
	{
		s.command = cmdP;
		s.provenance["command"] = "cli";
	}
	else if (mc && mc.command.length)
	{
		s.command = mc.command.dup;
		s.provenance["command"] = "devcentr.sdl";
	}
	else if (s.steps.length)
	{
		s.command = s.steps[0].command.dup;
		s.provenance["command"] = s.provenance.get("steps", "cli");
	}

	string serveDirP = getStr(p, "serveDir");
	if (s.kind == Kind.folderServer)
	{
		string sd;
		pick(sd, "serveDir", serveDirP, mc ? mc.serveDir : "", "");
		if (!sd.length)
			throw new RpcError(ErrCode.invalidParams, "a folder server needs a folder to serve");
		if (!isAbsolute(sd))
			sd = buildPath(s.provenance.get("serveDir", "") == "devcentr.sdl" && w.path.length ? w.path : cwd0, sd);
		s.serveDir = normPath(sd);
		if (!exists(s.serveDir) || !isDir(s.serveDir))
			throw new RpcError(ErrCode.invalidParams, "folder to serve does not exist: " ~ s.serveDir);
		s.liveReload = getBool(p, "liveReload") || (mc && mc.liveReload);
		if (!w.path.length)
		{
			auto w2 = probe(s.serveDir);
			if (w2.path.length)
				s.worktree = w = w2;
		}
	}

	string inferredProject;
	if (w.repoCommonDir.length)
	{
		auto main = baseName(w.repoCommonDir) == ".git" ? dirName(w.repoCommonDir) : w.repoCommonDir;
		inferredProject = baseName(main);
	}
	else if (w.path.length)
		inferredProject = baseName(w.path);
	else
		inferredProject = baseName(s.kind == Kind.folderServer ? s.serveDir : base);
	pick(s.project, "project", getStr(p, "project"), m.project, inferredProject);
	pick(s.variant, "variant", getStr(p, "variant"), m.variant, "");
	auto inferredName = s.steps.length ? "battery" : defaultName(s.kind, s.command);
	pick(s.name, "name", nameP, mc ? mc.name : "", inferredName);
	pick(s.icon, "icon", getStr(p, "icon"), mc && mc.icon.length ? mc.icon : m.icon, "");
	pick(s.portSpec, "port", getStr(p, "port"), mc ? mc.port : "", "");
	pick(s.groupId, "groupId", getStr(p, "groupId"), m.groupId, "");
	pick(s.readinessHttp, "readinessHttp", getStr(p, "readinessHttp"), mc ? mc.readinessHttp : "", "");

	if (s.portSpec.length && s.portSpec != "auto")
	{
		import std.conv : to;

		try
			s.portSpec.to!ushort;
		catch (Exception)
			throw new RpcError(ErrCode.invalidParams, "port must be 'auto' or a number, got '" ~ s.portSpec ~ "'");
	}
	if (s.kind != Kind.folderServer && !s.command.length && !s.steps.length)
		throw new RpcError(ErrCode.invalidParams, "no command: pass one after `--`, pass --steps-json, or declare it in .devcentr.sdl");
	if (s.steps.length && s.kind != Kind.cliRun)
		throw new RpcError(ErrCode.invalidParams, "multi-step batteries require kind 'cli-run'");

	if (mc)
		foreach (k, v; mc.env)
			s.env[k] = v;
	if (auto e = "env" in p.object)
		if (e.type == JSONType.object)
			foreach (k, v; e.object)
				s.env[k] = v.str;
	s.cwd = runCwd;
	return s;
}
