/// `card.output` (`GET /v1/cards/{card}/output`) keeps `lines` and `text` and
/// adds `colorized` lines with role spans and UTF-16 offsets.
module output_test;

import std.file : tempDir, mkdirRecurse, rmdirRecurse, exists, write;
import std.json;
import std.path : buildPath, dirName;

import rundock.engine.model;
import rundock.engine.registry;
import registry_test : FakeLauncher;

unittest
{
	import std.utf : toUTF16, toUTF8;

	auto dir = buildPath(tempDir, "rundock-test-output");
	if (exists(dir))
		rmdirRecurse(dir);
	mkdirRecurse(dir);
	scope (exit)
		rmdirRecurse(dir);
	auto reg = new Registry(dir, new FakeLauncher, "rundock");

	Spec s;
	s.project = "FTN";
	s.name = "build";
	s.kind = "cli-run";
	s.command = ["dub", "build"];
	s.cwd = tempDir;
	auto card = reg.upsert(s, Actor.init, "start")["card"];
	auto log = card["logPath"].str;
	mkdirRecurse(dirName(log));
	write(log, "starting\n\x1b[31mERROR\x1b[0m open /etc/app.conf \x1b[32mbuilt\x1b[0m\nprogress 10%\rprogress 100%\n\u00e9 GET /api 404 12ms\n");

	// Round-trip through JSON text, as the HTTP route serialises it.
	auto r = parseJSON(reg.output("run 1", 200).toString());

	// Backwards compatible fields.
	assert(r["id"].str == "run 1");
	assert(r["lines"].array.length >= 4);
	assert(r["text"].str.length);

	auto col = r["colorized"].array;
	assert(col.length == 4);
	assert(col[1]["text"].str == "ERROR open /etc/app.conf built", "escapes stripped");
	assert(col[2]["text"].str == "progress 100%", "carriage-return overwrite applied");
	bool sawAnsi, sawPath, saw404, sawDuration;
	foreach (line; col)
	{
		auto text = line["text"].str;
		auto w = toUTF16(text);
		foreach (sp; line["spans"].array)
		{
			auto s16 = cast(size_t) sp["start16"].integer;
			auto e16 = cast(size_t) sp["end16"].integer;
			assert(toUTF8(w[s16 .. e16]) == text[cast(size_t) sp["start"].integer .. cast(size_t) sp["end"].integer]);
			assert(sp["rgbLight"].str[0] == '#' && sp["rgbDark"].str[0] == '#');
			switch (sp["role"].str)
			{
			case "ansi":
				sawAnsi = true;
				break;
			case "path":
				sawPath = true;
				break;
			case "http-status-4xx":
				saw404 = true;
				assert(toUTF8(w[s16 .. e16]) == "404");
				assert(s16 + 1 == cast(size_t) sp["start"].integer, "é is 2 bytes but 1 UTF-16 unit");
				break;
			case "duration":
				sawDuration = true;
				break;
			default:
				break;
			}
		}
	}
	assert(sawAnsi && sawPath && saw404 && sawDuration);

	auto tail2 = reg.output("run 1", 2);
	assert(tail2["colorized"].array.length == 2 && tail2["lines"].array.length == 2);
}
