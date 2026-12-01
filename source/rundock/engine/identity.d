/// Identity facts from git: worktree path, branch, HEAD, dirty hash; and
/// locating or creating a linked worktree for a branch without switching any checkout.
module rundock.engine.identity;

import std.algorithm.searching : startsWith;
import std.array : split;
import std.file : exists, isDir, getSize, timeLastModified;
import std.path : baseName, buildPath, buildNormalizedPath, dirName, absolutePath, isAbsolute;
import std.process : Config, execute, environment;
import std.string : strip, splitLines;

import rundock.client.protocol : sanitize;
import rundock.engine.model : Worktree;

/// Thrown when an identity cannot be resolved (bad branch, not a repo, ...).
class IdentityException : Exception
{
	this(string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
	}
}

/// Normalize a path for storage and comparison (absolute, native separators).
string normPath(string p)
{
	if (!p.length)
		return p;
	auto a = isAbsolute(p) ? p : absolutePath(p);
	return buildNormalizedPath(a);
}

/// Case-insensitive on Windows, exact elsewhere.
bool samePath(string a, string b)
{
	import std.path : filenameCmp;

	return filenameCmp(normPath(a), normPath(b)) == 0;
}

private string[] git(string dir, string[] args...)
{
	auto r = execute(["git", "-C", dir] ~ args, null, Config.suppressConsole);
	if (r.status != 0)
		return null;
	return r.output.splitLines;
}

private string git1(string dir, string[] args...)
{
	auto l = git(dir, args);
	return l.length ? l[0].strip : "";
}

/// Probe `dir` with git. Returns a Worktree with an empty path when `dir` is not in a repo.
Worktree probe(string dir)
{
	Worktree w;
	if (!dir.length || !exists(dir))
		return w;
	auto top = git1(dir, "rev-parse", "--show-toplevel");
	if (!top.length)
		return w;
	w.path = normPath(top);
	auto common = git1(dir, "rev-parse", "--path-format=absolute", "--git-common-dir");
	auto gdir = git1(dir, "rev-parse", "--path-format=absolute", "--git-dir");
	w.repoCommonDir = common.length ? normPath(common) : "";
	w.linked = common.length && gdir.length && !samePath(common, gdir);
	auto br = git1(dir, "rev-parse", "--abbrev-ref", "HEAD");
	w.branch = (br == "HEAD") ? "" : br;
	w.head = git1(dir, "rev-parse", "HEAD");
	w.dirtyHash = dirtyHash(w.path);
	w.label = labelFor(w.branch, w.head);
	return w;
}

/// Label used in card keys: the sanitized branch, or `detached-<sha7>`.
string labelFor(string branch, string head)
{
	if (branch.length)
		return sanitize(branch);
	if (head.length >= 7)
		return "detached-" ~ head[0 .. 7];
	return "_";
}

/// Hash of `git status --porcelain` plus each changed file's size and mtime.
/// Empty when the tree is clean. Changes whenever a dirty file is edited again.
string dirtyHash(string top)
{
	import std.digest.sha : sha1Of, toHexString;
	import std.conv : to;

	auto lines = git(top, "status", "--porcelain=v1", "-uall");
	if (lines is null || lines.length == 0)
		return "";
	string acc;
	foreach (l; lines)
	{
		if (l.length < 4)
			continue;
		acc ~= l ~ "\n";
		auto rel = l[3 .. $];
		auto arrow = rel.split(" -> ");
		if (arrow.length > 1)
			rel = arrow[$ - 1];
		if (rel.length >= 2 && rel[0] == '"')
			rel = rel[1 .. $ - 1];
		auto p = buildPath(top, rel);
		try
		{
			if (exists(p) && !isDir(p))
				acc ~= getSize(p).to!string ~ ":" ~ timeLastModified(p).stdTime.to!string ~ "\n";
		}
		catch (Exception)
		{
		}
	}
	auto h = sha1Of(acc);
	return toHexString(h)[0 .. 12].idup;
}

/// Path of an existing worktree (main or linked) of the repo containing `anyDir`
/// that has `branch` checked out, or "".
string findWorktreeForBranch(string anyDir, string branch)
{
	auto lines = git(anyDir, "worktree", "list", "--porcelain");
	string cur;
	foreach (l; lines)
	{
		if (l.startsWith("worktree "))
			cur = l["worktree ".length .. $].strip;
		else if (l.startsWith("branch "))
		{
			auto b = l["branch ".length .. $].strip;
			if (b == "refs/heads/" ~ branch && cur.length)
				return normPath(cur);
		}
	}
	return "";
}

/// Root folder for new linked worktrees. Follows the hive layout
/// (`<org folder>/.worktrees/<repo>-<branch>`); `RUNDOCK_WORKTREE_ROOT` overrides it.
string worktreeRootFor(string mainWorktree)
{
	auto o = environment.get("RUNDOCK_WORKTREE_ROOT", "");
	if (o.length)
		return normPath(o);
	return buildPath(dirName(normPath(mainWorktree)), ".worktrees");
}

/// Main worktree folder of the repo containing `anyDir`.
string mainWorktreeOf(string anyDir)
{
	auto common = git1(anyDir, "rev-parse", "--path-format=absolute", "--git-common-dir");
	if (!common.length)
		throw new IdentityException("not a git repository: " ~ anyDir);
	common = normPath(common);
	if (baseName(common) == ".git")
		return dirName(common);
	return common; // bare repo: use the repo folder itself
}

/// Locate a worktree that has `branch` checked out, or create a linked worktree for it.
/// Never switches the branch of an existing checkout.
string locateOrCreateWorktree(string anyDir, string branch, bool createBranch)
{
	auto found = findWorktreeForBranch(anyDir, branch);
	if (found.length)
		return found;
	auto main = mainWorktreeOf(anyDir);
	auto repoName = baseName(main);
	auto path = buildPath(worktreeRootFor(main), repoName ~ "-" ~ sanitize(branch));
	if (exists(path))
		throw new IdentityException("worktree folder already exists but does not have " ~ branch
			~ " checked out: " ~ path);
	auto hasBranch = execute(["git", "-C", main, "rev-parse", "--verify", "--quiet", "refs/heads/" ~ branch], null, Config.suppressConsole).status == 0;
	string[] args;
	if (hasBranch)
		args = ["git", "-C", main, "worktree", "add", path, branch];
	else if (createBranch)
		args = ["git", "-C", main, "worktree", "add", "-b", branch, path];
	else
		throw new IdentityException("branch '" ~ branch ~ "' does not exist in " ~ main
			~ "; pass --create-branch to create it in a new worktree");
	auto r = execute(args, null, Config.suppressConsole);
	if (r.status != 0)
		throw new IdentityException("git worktree add failed: " ~ r.output.strip);
	return normPath(path);
}

unittest
{
	assert(labelFor("fix/nav", "abc") == "fix-nav");
	assert(labelFor("", "0123456789") == "detached-0123456");
	assert(labelFor("", "") == "_");
}
