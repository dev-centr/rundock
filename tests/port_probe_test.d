/// Loopback page probe: a missing log is not "this port is not serving a page."
module port_probe_test;

import core.thread : Thread;
import core.time : msecs, seconds;
import std.conv : to;
import std.socket;

import rundock.engine.registry;

private ushort serve(void delegate(Socket) handle)
{
	auto listener = new TcpSocket(AddressFamily.INET);
	listener.setOption(SocketOptionLevel.SOCKET, SocketOption.REUSEADDR, 1);
	listener.bind(new InternetAddress("127.0.0.1", 0));
	listener.listen(1);
	auto port = (cast(InternetAddress) listener.localAddress).port;
	auto t = new Thread({
		try
		{
			auto client = listener.accept();
			scope (exit)
				client.close();
			handle(client);
		}
		catch (Exception)
		{
		}
		try
			listener.close();
		catch (Exception)
		{
		}
	});
	t.start();
	return port;
}

private void readRequest(Socket client)
{
	ubyte[512] buf;
	client.receive(buf[]);
}

unittest
{
	auto port = serve((Socket client) {
		readRequest(client);
		client.send(cast(ubyte[]) "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok");
	});
	auto p = diagnosePort(port, 400.msecs, 800.msecs);
	assert(p.kind == PortProbeKind.pageUp, p.message);
	assert(p.status == 200);
	assert(p.message == "Port " ~ port.to!string ~ " is up and serving a page. Rundock did not start it, so there is no log here.");
}

unittest
{
	auto port = serve((Socket client) {
		readRequest(client);
		client.send(cast(ubyte[]) "HTTP/1.0 302 Found\r\nLocation: /home\r\nConnection: close\r\n\r\n");
	});
	auto p = diagnosePort(port, 400.msecs, 800.msecs);
	assert(p.kind == PortProbeKind.pageUp, p.message);
	assert(p.status == 302);
}

unittest
{
	auto port = serve((Socket client) {
		readRequest(client);
		client.send(cast(ubyte[]) "HTTP/1.1 500 Internal Server Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
	});
	auto p = diagnosePort(port, 400.msecs, 800.msecs);
	assert(p.kind == PortProbeKind.httpError, p.message);
	assert(p.status == 500);
	assert(p.message == "Port " ~ port.to!string
			~ " is open, but the request returned HTTP 500. Rundock did not start this process, so there is no log here.");
}

unittest
{
	auto port = serve((Socket client) {
		readRequest(client);
		client.send(cast(ubyte[]) "SSH-2.0-OpenSSH\r\n");
	});
	auto p = diagnosePort(port, 400.msecs, 800.msecs);
	assert(p.kind == PortProbeKind.notHttp, p.message);
	assert(p.message == "Something is listening on port " ~ port.to!string ~ ", but it is not a web page.");
}

unittest
{
	auto port = serve((Socket client) { Thread.sleep(1.seconds); });
	auto p = diagnosePort(port, 400.msecs, 200.msecs);
	assert(p.kind == PortProbeKind.timedOut, p.message);
	assert(p.message == "Port " ~ port.to!string
			~ " is open, but the request timed out. Rundock did not start this process, so there is no log here.");
}

unittest
{
	auto held = new TcpSocket(AddressFamily.INET);
	held.bind(new InternetAddress("127.0.0.1", 0));
	auto port = (cast(InternetAddress) held.localAddress).port;
	held.close();
	auto p = diagnosePort(port, 300.msecs, 200.msecs);
	assert(p.kind == PortProbeKind.nothingListening, p.message);
	assert(p.message == "Nothing is listening on port " ~ port.to!string ~ ".");
}

unittest
{
	auto p = diagnosePort(0);
	assert(p.kind == PortProbeKind.nothingListening);
	assert(p.message == "Nothing is listening on this port.");
}
