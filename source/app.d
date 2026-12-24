module app;

import std.stdio : stderr;

import prohelp.config : InterceptConfig, loadCommand;
import prohelp.intercept : interceptHelp;

import rundock.cli : run, UsageException;
import rundock.client : RundockError, EngineUnavailable;
import rundock.helppath : isHelpTrigger, rewriteHelpArgs;

private immutable string embeddedHelpSdl = import("help.sdl");

int main(string[] args)
{
	// Internal hidden helper for Tier 1 Windows console buffer peeking (bypasses prohelp).
	if (args.length >= 2 && args[1] == "_peek-console")
	{
		import rundock.engine.extlog : runPeekConsoleCli;

		return runPeekConsoleCli(args[2 .. $]);
	}

	auto helpCfg = InterceptConfig.fromContent(embeddedHelpSdl, "help.sdl");
	if (args.length < 2)
	{
		return interceptHelp([args[0], "help"], helpCfg).exitCode;
	}
	// Only Rundock's own arguments are checked for help; never the command after `--`.
	string[] own;
	foreach (a; args)
	{
		if (a == "--")
			break;
		own ~= a;
	}
	// `rundock help ensure` means `rundock help commands ensure`. Load help.sdl for this only when asking for help.
	if (own.length >= 3 && isHelpTrigger(own[1]))
	{
		try
			own = rewriteHelpArgs(loadCommand(helpCfg), own);
		catch (Exception)
		{
		}
	}
	auto helpRes = interceptHelp(own, helpCfg);
	if (helpRes.consumed)
		return helpRes.exitCode;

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