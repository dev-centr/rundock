/// Minimal HTTP/1.1 primitives shared by the v1 API server and the static folder server.
module rundock.engine.httpd;

import std.socket : Socket;
static import std.socket;
import std.string : indexOf, toLower, strip, split;
import std.conv : to;

/// A parsed request.
struct Request
{
	string method;
	string target;
	string path;
	string query;
	string[string] headers; /// lower-case names
	string body_;

	/// Decoded query parameter or default.
	string param(string name, string def = "") const
	{
		import std.uri : decodeComponent;

		foreach (kv; query.split("&"))
		{
			auto i = kv.indexOf('=');
			auto k = i < 0 ? kv : kv[0 .. i];
			if (k == name)
			{
				auto v = i < 0 ? "" : kv[i + 1 .. $];
				try
				{
					import std.array : replace;

					return decodeComponent(v.replace("+", " "));
				}
				catch (Exception)
					return v;
			}
		}
		return def;
	}

	/// Header value or "".
	string header(string name) const
	{
		if (auto p = name.toLower in headers)
			return *p;
		return "";
	}
}

/// Read one request from `s`. Returns false on a closed or malformed connection.
bool readRequest(Socket s, out Request r, size_t maxBody = 1024 * 1024)
{
	ubyte[] buf;
	ubyte[4096] chunk;
	ptrdiff_t headEnd = -1;
	while (headEnd < 0)
	{
		auto n = s.receive(chunk[]);
		if (n <= 0)
			return false;
		buf ~= chunk[0 .. n];
		headEnd = (cast(string) buf).indexOf("\r\n\r\n");
		if (buf.length > 64 * 1024 && headEnd < 0)
			return false;
	}
	auto head = cast(string) buf[0 .. headEnd].idup;
	auto rest = buf[headEnd + 4 .. $];
	auto lines = head.split("\r\n");
	if (!lines.length)
		return false;
	auto parts = lines[0].split(" ");
	if (parts.length < 2)
		return false;
	r.method = parts[0];
	r.target = parts[1];
	auto q = r.target.indexOf('?');
	r.path = q < 0 ? r.target : r.target[0 .. q];
	r.query = q < 0 ? "" : r.target[q + 1 .. $];
	foreach (l; lines[1 .. $])
	{
		auto c = l.indexOf(':');
		if (c > 0)
			r.headers[l[0 .. c].strip.toLower] = l[c + 1 .. $].strip;
	}
	size_t len;
	if (auto cl = "content-length" in r.headers)
	{
		try
			len = (*cl).to!size_t;
		catch (Exception)
			return false;
	}
	if (len > maxBody)
		return false;
	auto body_ = rest.dup;
	while (body_.length < len)
	{
		auto n = s.receive(chunk[]);
		if (n <= 0)
			return false;
		body_ ~= chunk[0 .. n];
	}
	r.body_ = cast(string) body_[0 .. len].idup;
	return true;
}

/// Send everything or throw.
void sendAll(Socket s, const(void)[] data)
{
	auto b = cast(const(ubyte)[]) data;
	while (b.length)
	{
		auto n = s.send(b);
		if (n <= 0)
			throw new Exception("send failed");
		b = b[n .. $];
	}
}

/// Reason phrase for common status codes.
string reason(int status)
{
	switch (status)
	{
	case 200:
		return "OK";
	case 204:
		return "No Content";
	case 400:
		return "Bad Request";
	case 403:
		return "Forbidden";
	case 404:
		return "Not Found";
	case 405:
		return "Method Not Allowed";
	case 409:
		return "Conflict";
	case 415:
		return "Unsupported Media Type";
	case 421:
		return "Misdirected Request";
	default:
		return status >= 500 ? "Internal Server Error" : "Error";
	}
}

/// Send a complete response with Connection: close.
void respond(Socket s, int status, string contentType, const(void)[] body_, string[string] extra = null)
{
	string h = "HTTP/1.1 " ~ status.to!string ~ " " ~ reason(status) ~ "\r\n";
	h ~= "Content-Type: " ~ contentType ~ "\r\n";
	h ~= "Content-Length: " ~ body_.length.to!string ~ "\r\n";
	h ~= "Cache-Control: no-store\r\nConnection: close\r\n";
	foreach (k, v; extra)
		h ~= k ~ ": " ~ v ~ "\r\n";
	h ~= "\r\n";
	sendAll(s, h);
	if (body_.length)
		sendAll(s, body_);
}

/// Shut down and close a socket, ignoring errors.
void closeQuietly(Socket s) nothrow
{
	try
	{
		s.shutdown(std.socket.SocketShutdown.BOTH);
		s.close();
	}
	catch (Exception)
	{
	}
}
