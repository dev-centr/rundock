/// Built-in static folder server for `folder-server` cards (static-site output such as
/// an Antora `build/site`). Optional live reload: HTML pages get a tiny script that
/// listens on `/__rundock/livereload` and reloads when anything in the folder changes.
module rundock.engine.statics;

import core.thread : Thread;
import core.time : msecs;
import std.algorithm.searching : startsWith, endsWith;
import std.conv : to;
import std.file : exists, isDir, isFile, read, dirEntries, SpanMode, timeLastModified;
import std.path : buildNormalizedPath, buildPath, extension;
import std.socket;
import std.string : toLower, lastIndexOf;
import std.uri : decodeComponent;

import rundock.engine.httpd;
import rundock.engine.threads : WorkerPool, spawnReapedDaemon;

private enum reloadPath = "/__rundock/livereload";
private enum reloadScript = `<script>(function(){var s=new EventSource("` ~ reloadPath
		~ `");s.onmessage=function(e){if(e.data==="reload")location.reload();};})();</script>`;

/// Content type for a file extension.
string contentType(string path)
{
	switch (extension(path).toLower)
	{
	case ".html":
	case ".htm":
		return "text/html; charset=utf-8";
	case ".css":
		return "text/css; charset=utf-8";
	case ".js":
	case ".mjs":
		return "text/javascript; charset=utf-8";
	case ".json":
	case ".map":
		return "application/json";
	case ".svg":
		return "image/svg+xml";
	case ".png":
		return "image/png";
	case ".jpg":
	case ".jpeg":
		return "image/jpeg";
	case ".gif":
		return "image/gif";
	case ".webp":
		return "image/webp";
	case ".ico":
		return "image/x-icon";
	case ".woff":
		return "font/woff";
	case ".woff2":
		return "font/woff2";
	case ".txt":
	case ".adoc":
	case ".md":
		return "text/plain; charset=utf-8";
	case ".xml":
		return "application/xml";
	case ".wasm":
		return "application/wasm";
	default:
		return "application/octet-stream";
	}
}

/// Map a URL path to a file inside `root`, or "" (never escapes `root`).
string mapPath(string root, string urlPath)
{
	string rel;
	try
		rel = decodeComponent(urlPath);
	catch (Exception)
		return "";
	while (rel.startsWith("/"))
		rel = rel[1 .. $];
	auto full = buildNormalizedPath(root, rel.length ? rel : ".");
	auto r = buildNormalizedPath(root);
	version (Windows)
		bool inside = full.toLower.startsWith(r.toLower);
	else
		bool inside = full.startsWith(r);
	if (!inside)
		return "";
	if (exists(full) && isDir(full))
		full = buildPath(full, "index.html");
	if (exists(full) && isFile(full))
		return full;
	if (!extension(full).length && exists(full ~ ".html"))
		return full ~ ".html";
	return "";
}

/// Change signature of everything under `root` (newest mtime + file count).
long signature(string root)
{
	long newest;
	long count;
	try
		foreach (e; dirEntries(root, SpanMode.depth, false))
		{
			count++;
			auto t = e.timeLastModified.stdTime;
			if (t > newest)
				newest = t;
		}
	catch (Exception)
	{
	}
	return newest ^ (count << 48);
}

/// Serve `root` on 127.0.0.1:port until the process is stopped.
int runStaticServe(string root, ushort port, bool liveReload)
{
	auto l = new TcpSocket;
	l.setOption(SocketOptionLevel.SOCKET, SocketOption.REUSEADDR, true);
	l.bind(new InternetAddress("127.0.0.1", port));
	l.listen(64);
	import std.stdio : writeln, stdout;

	writeln("rundock static-serve: http://localhost:", port, "/ -> ", root, liveReload ? " (live reload)" : "");
	stdout.flush();
	auto pool = new WorkerPool(8);
	while (true)
	{
		Socket s;
		try
			s = l.accept();
		catch (Exception)
			continue;
		spawnStatic(pool, s, root, liveReload);
	}
}

private void spawnStatic(WorkerPool pool, Socket s, string root, bool liveReload)
{
	pool.submit(() { serveOne(s, root, liveReload); });
}

private void serveLiveReload(Socket s, string root)
{
	try
	{
		sendAll(s, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n");
		auto sig = signature(root);
		int ticks;
		while (true)
		{
			Thread.sleep(500.msecs);
			auto now = signature(root);
			if (now != sig)
			{
				sig = now;
				sendAll(s, "data: reload\n\n");
			}
			else if (++ticks % 30 == 0)
				sendAll(s, ": ping\n\n");
		}
	}
	catch (Exception)
	{
	}
}

// Work around an LDC 1.42 Windows LLVM -O2/-O3 backend ICE (0xC0000005 / 0xC0000374)
// triggered when optimizing serveOne together with mapPath's exception-handling paths.
version (LDC)
{
	import ldc.attributes : optStrategy;
}

version (LDC) @optStrategy("none")
private void serveOne(Socket s, string root, bool liveReload)
{
	bool transferred;
	scope (exit)
		if (!transferred)
			closeQuietly(s);
	try
	{
		Request r;
		if (!readRequest(s, r, 0))
			return;
		if (r.method != "GET" && r.method != "HEAD")
		{
			respond(s, 405, "text/plain", "method not allowed");
			return;
		}
		if (liveReload && r.path == reloadPath)
		{
			transferred = true;
			auto sseSocket = s;
			spawnReapedDaemon(() {
				scope (exit)
					closeQuietly(sseSocket);
				serveLiveReload(sseSocket, root);
			});
			return;
		}
		auto file = mapPath(root, r.path);
		if (!file.length)
		{
			respond(s, 404, "text/plain; charset=utf-8", "not found: " ~ r.path);
			return;
		}
		auto data = cast(ubyte[]) read(file);
		auto ct = contentType(file);
		if (liveReload && ct.startsWith("text/html"))
		{
			auto html = cast(string) data;
			auto i = html.toLower.lastIndexOf("</body>");
			html = i >= 0 ? html[0 .. i] ~ reloadScript ~ html[i .. $] : html ~ reloadScript;
			data = cast(ubyte[]) html.dup;
		}
		respond(s, 200, ct, r.method == "HEAD" ? [] : data);
	}
	catch (Exception)
	{
	}
}

unittest
{
	import std.file : tempDir, mkdirRecurse, write, rmdirRecurse;

	auto root = buildPath(tempDir, "rundock-static-test");
	mkdirRecurse(buildPath(root, "docs"));
	scope (exit)
		rmdirRecurse(root);
	write(buildPath(root, "index.html"), "<html><body>hi</body></html>");
	write(buildPath(root, "docs", "page.html"), "p");
	assert(mapPath(root, "/").endsWith("index.html"));
	assert(mapPath(root, "/docs/page").endsWith("page.html"));
	assert(mapPath(root, "/../../etc/passwd") == "");
	assert(mapPath(root, "/%2e%2e/secret") == "");
	assert(contentType("a.svg") == "image/svg+xml");
}
