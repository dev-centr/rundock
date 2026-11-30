module app;

import std.stdio : stderr;

import prohelp.config : InterceptConfig;
import prohelp.intercept : intercept;

import rundock.cli : run, UsageException;
import rundock.client : RundockError, EngineUnavailable;

private immutable string embeddedHelpSdl = import("help.sdl");

int main(string[] args)
{
	auto helpCfg = InterceptConfig.fromContent(embeddedHelpSdl, "help.sdl");
	if (args.length < 2)
	{
		intercept([args[0], "?"], helpCfg);
		return 0;
	}
	// Only Rundock's own arguments are checked for help; never the command after `--`.
	string[] own;
	foreach (a; args)
	{
		if (a == "--")
			break;
		own ~= a;
	}
	if (intercept(own, helpCfg))
		return 0;

	try
		return run(args);
	catch (UsageException e)
	{
		stderr.writeln("rundock: ", e.msg);
		return 2;
	}
	catch (RundockError e)
	{
		stderr.writeln("rundock: ", e.msg);
		return 1;
	}
	catch (EngineUnavailable e)
	{
		stderr.writeln("rundock: ", e.msg);
		return 3;
	}
	catch (Exception e)
	{
		stderr.writeln("rundock: ", e.msg);
		return 1;
	}
}
