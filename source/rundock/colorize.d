/// Muted, contrast-safe colors for card output, built on `shell-colorizer`.
///
/// The palette is tuned to the desktop app's live output panel
/// (`--terminal` / `--terminal-foreground` in `desktop/src/app.css`), so every
/// role color meets WCAG AA (4.5:1) on that panel in light and dark modes.
/// The engine sends structured spans (`colorized`) to the desktop; the CLI
/// renders ANSI for a terminal.
module rundock.colorize;

import std.json;

import shellcolorizer;
/// Re-exported so callers can pick a terminal color depth.
public import shellcolorizer.render : ColorDepth, detectColorDepth, detectColorDepthFromEnv;

/// Light output panel: parchment inset (`--terminal: 38 24% 91%`).
enum string lightOutputBg = "#eeeae3";
/// Light output text: walnut ink (`--terminal-foreground: 28 18% 14%`).
enum string lightOutputFg = "#2a231d";
/// Dark output panel: walnut charcoal (`--terminal: 24 14% 6%`).
enum string darkOutputBg = "#110f0d";
/// Dark output text: bone (`--terminal-foreground: 38 25% 86%`).
enum string darkOutputFg = "#e4ded2";

private __gshared PalettePair palette_;

shared static this()
{
	palette_ = buildPalettePair(MuteParams.init,
		Theme("light", Rgb.parse(lightOutputBg), Rgb.parse(lightOutputFg)),
		Theme("dark", Rgb.parse(darkOutputBg), Rgb.parse(darkOutputFg)));
}

/// Rundock's light and dark output palettes (read-only after startup).
ref const(PalettePair) outputPalette() nothrow @nogc @trusted
{
	return palette_;
}

/// Splits log text into lines on `\n` only. A trailing newline does not add an
/// empty line. Carriage returns stay in the line so the colorizer can apply
/// progress-bar overwrites.
const(char)[][] splitOutputLines(const(char)[] text) pure nothrow @safe
{
	const(char)[][] lines;
	size_t start = 0;
	foreach (i, ch; text)
		if (ch == '\n')
		{
			lines ~= text[start .. i];
			start = i + 1;
		}
	if (start < text.length)
		lines ~= text[start .. $];
	return lines;
}

/// Colorizes lines in order with one stateful colorizer (upstream SGR colors
/// and diff state carry across lines).
ColorizedLine[] colorizeLines(const(char)[][] raw)
{
	auto c = Colorizer(ColorizerConfig.init);
	auto result = new ColorizedLine[raw.length];
	foreach (i, line; raw)
		result[i] = c.colorizeLine(line);
	return result;
}

/// One line in the `colorized` API shape: `{text, spans: [{start, end,
/// start16, end16, role, rgbLight, rgbDark}]}`.
JSONValue colorizedJson(const ColorizedLine line)
{
	return parseJSON(renderJson(line, outputPalette()));
}

/// The `colorized` array for log text (the last `tail` lines when `tail > 0`).
JSONValue colorizedOutput(const(char)[] text, long tail)
{
	auto raw = splitOutputLines(text);
	if (tail > 0 && raw.length > tail)
		raw = raw[$ - cast(size_t) tail .. $];
	JSONValue[] out_;
	out_.reserve(raw.length);
	foreach (l; colorizeLines(raw))
		out_ ~= colorizedJson(l);
	return JSONValue(out_);
}

/// CSS for hosts that show output: `--tok-<role>` tokens for both palettes and
/// the hover-only reveal rules. The dark palette applies under `.dark` (or
/// `[data-theme="dark"]`), and under `prefers-color-scheme: dark` unless `.light`.
string outputCss(bool followSystem = true, string darkSelector = ".dark", string lightSelector = ".light")
{
	CssOptions o;
	o.darkSelector = darkSelector;
	o.lightSelector = lightSelector;
	o.followSystem = followSystem;
	return renderCss(outputPalette(), o);
}

/// How the CLI should print card output.
enum OutputMode : ubyte
{
	/// Log text exactly as stored (escape sequences included).
	raw,
	/// Visible text only: escapes stripped, carriage-return overwrites applied.
	plain,
	/// Muted ANSI colors from Rundock's palette.
	color,
}

/++
 + Picks the CLI output mode. `--raw` wins; then `--no-color` or a non-empty
 + `NO_COLOR` give plain text; a terminal gets color; a pipe gets the raw log
 + (unchanged from earlier versions).
 +/
OutputMode pickOutputMode(bool rawFlag, bool noColorFlag, string noColorEnv, bool isTerminal) pure nothrow @nogc @safe
{
	if (rawFlag)
		return OutputMode.raw;
	if (noColorFlag || noColorEnv.length)
		return OutputMode.plain;
	return isTerminal ? OutputMode.color : OutputMode.raw;
}

/// Renders one colorized line for a terminal (`light` selects the light palette).
string ansiLine(const ColorizedLine line, ColorDepth depth, bool light = false)
{
	return light ? renderAnsi(line, outputPalette().light, depth) : renderAnsi(line, outputPalette().dark, depth);
}

/// Line-buffered colorizer for streamed log chunks (`rundock run --wait`, `serve -listen`).
struct OutputStream
{
	private Colorizer c;
	private OutputMode mode;
	private ColorDepth depth;
	private bool light;
	private string pending; // bytes after the last newline
	private size_t shown; // bytes of `pending` already printed plain (idle flush)

	this(OutputMode mode, ColorDepth depth, bool light)
	{
		this.c = Colorizer(ColorizerConfig.init);
		this.mode = mode;
		this.depth = depth;
		this.light = light;
	}

	/// Text to write for a new chunk. Complete lines are colorized; a partial
	/// line waits for its newline (see `idle`).
	string feed(const(char)[] chunk)
	{
		if (mode == OutputMode.raw)
			return chunk.idup;
		string outText;
		pending ~= chunk;
		size_t start = 0;
		foreach (i, ch; pending)
			if (ch == '\n')
			{
				outText ~= renderLine(pending[start .. i]);
				start = i + 1;
			}
		pending = pending[start .. $];
		return outText;
	}

	/// Called when no new bytes arrived: shows a waiting partial line (a prompt)
	/// as plain text so it is not hidden until its newline.
	string idle()
	{
		if (mode == OutputMode.raw || pending.length <= shown)
			return "";
		auto text = Colorizer(ColorizerConfig.init).colorizeLine(pending[shown .. $]).text;
		shown = pending.length;
		return text;
	}

	/// Flushes a final partial line.
	string finish()
	{
		if (mode == OutputMode.raw || !pending.length)
			return "";
		auto s = renderLine(pending);
		pending = null;
		return s.length && s[$ - 1] == '\n' ? s[0 .. $ - 1] : s;
	}

	private string renderLine(const(char)[] raw)
	{
		auto cl = c.colorizeLine(raw);
		string line;
		if (shown)
		{
			// The start of this line was already printed plain; print the rest plain.
			auto prefix = Colorizer(ColorizerConfig.init).colorizeLine(raw[0 .. shown]).text;
			line = cl.text.length >= prefix.length ? cl.text[prefix.length .. $] : "";
			shown = 0;
		}
		else
			line = mode == OutputMode.color ? ansiLine(cl, depth, light) : cl.text;
		return line ~ "\n";
	}
}

/// True when stdout is a terminal. On Windows this also turns on VT escape
/// processing for the console so ANSI colors render.
bool stdoutIsTerminal() @trusted
{
	version (Windows)
	{
		import core.sys.windows.windows : GetStdHandle, GetConsoleMode, SetConsoleMode,
			STD_OUTPUT_HANDLE, DWORD, INVALID_HANDLE_VALUE;

		auto h = GetStdHandle(STD_OUTPUT_HANDLE);
		if (h is null || h == INVALID_HANDLE_VALUE)
			return false;
		DWORD m;
		if (!GetConsoleMode(h, &m))
			return false;
		enum DWORD ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004;
		if (!(m & ENABLE_VIRTUAL_TERMINAL_PROCESSING))
			SetConsoleMode(h, m | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
		return true;
	}
	else
	{
		import core.sys.posix.unistd : isatty;

		return isatty(1) == 1;
	}
}

unittest // palette: every role meets WCAG AA on both output panels
{
	foreach (i; 1 .. roleCount)
	{
		auto r = cast(Role) i;
		if (r == Role.ansi)
			continue;
		assert(outputPalette().light.roles[r].wcag >= 4.5);
		assert(outputPalette().dark.roles[r].wcag >= 4.5);
	}
}

unittest // splitting keeps CR for overwrites and drops the final empty line
{
	assert(splitOutputLines("a\nb\r\nc") == ["a", "b\r", "c"]);
	assert(splitOutputLines("a\n") == ["a"]);
	assert(splitOutputLines("") == []);
	auto lines = colorizeLines(splitOutputLines("progress 10%\rprogress 100%\n\x1b[31mERROR\x1b[0m done\n"));
	assert(lines[0].text == "progress 100%");
	assert(lines[1].text == "ERROR done");
}

unittest // colorized JSON: roles, both colors, UTF-16 offsets that slice correctly
{
	import std.utf : toUTF16, toUTF8;

	auto j = colorizedOutput("\U0001F680 é 2026-11-30T00:15:42Z ERROR open /etc/app.conf\n", 0);
	assert(j.array.length == 1);
	auto line = j.array[0];
	auto text = line["text"].str;
	auto w = toUTF16(text);
	bool sawError, sawTime, sawPath;
	foreach (sp; line["spans"].array)
	{
		auto s16 = cast(size_t) sp["start16"].integer;
		auto e16 = cast(size_t) sp["end16"].integer;
		auto s8 = cast(size_t) sp["start"].integer;
		auto e8 = cast(size_t) sp["end"].integer;
		// What JavaScript's text.slice(start16, end16) returns equals the UTF-8 byte slice.
		assert(toUTF8(w[s16 .. e16]) == text[s8 .. e8]);
		assert(sp["rgbLight"].str.length == 7 && sp["rgbDark"].str.length == 7);
		switch (sp["role"].str)
		{
		case "level-error":
			sawError = true;
			assert(toUTF8(w[s16 .. e16]) == "ERROR");
			assert(s16 != s8); // the emoji (2 UTF-16 units, 4 bytes) and é shift offsets
			break;
		case "timestamp":
			sawTime = true;
			break;
		case "path":
			sawPath = true;
			break;
		default:
			break;
		}
	}
	assert(sawError && sawTime && sawPath);
	assert(colorizedOutput("a\nb\nc\n", 2).array.length == 2);
}

unittest // NO_COLOR, --no-color, --raw, terminal vs pipe
{
	assert(pickOutputMode(false, false, null, true) == OutputMode.color);
	assert(pickOutputMode(false, false, "1", true) == OutputMode.plain);
	assert(pickOutputMode(false, true, null, true) == OutputMode.plain);
	assert(pickOutputMode(true, false, "1", true) == OutputMode.raw);
	assert(pickOutputMode(false, false, null, false) == OutputMode.raw);
	assert(pickOutputMode(false, false, "1", false) == OutputMode.plain);

	import std.algorithm.searching : canFind;

	auto cl = colorizeLines(["ERROR disk full"])[0];
	assert(ansiLine(cl, ColorDepth.truecolor).canFind("\x1b[38;2;"));
	assert(ansiLine(cl, ColorDepth.none) == "ERROR disk full");
	assert(detectColorDepth("1", "truecolor", "xterm-256color") == ColorDepth.none);
}

unittest // streaming: lines colorized once complete; prompts shown when idle; no ESC in plain
{
	import std.algorithm.searching : canFind;

	auto s = OutputStream(OutputMode.color, ColorDepth.truecolor, false);
	assert(s.feed("ERROR par") == "");
	auto a = s.feed("tial\nnext");
	assert(a.canFind("\x1b[38;2;") && a.canFind("partial") && a[$ - 1] == '\n');
	assert(s.idle() == "next");
	assert(s.idle() == "");
	assert(s.feed(" line\n") == " line\n");
	assert(s.finish() == "");

	auto p = OutputStream(OutputMode.plain, ColorDepth.none, false);
	auto t = p.feed("\x1b[32mok\x1b[0m 200\n");
	assert(t == "ok 200\n" && !t.canFind('\x1b'));

	auto r = OutputStream(OutputMode.raw, ColorDepth.none, false);
	assert(r.feed("\x1b[32mx") == "\x1b[32mx");
}

unittest // CSS: tokens for both palettes and the hover-only reveal
{
	import std.algorithm.searching : canFind;

	auto css = outputCss(false);
	assert(css.canFind("--tok-level-error: " ~ outputPalette().light.color(Role.levelError).toHex()));
	assert(css.canFind(":root.dark {"));
	assert(css.canFind(".sc-output .sc-tok {\n  color: inherit;"));
	assert(css.canFind(".sc-output:hover .sc-tok,\n.sc-output:focus-within .sc-tok"));
	assert(css.canFind("prefers-reduced-motion: reduce"));
}

unittest // the desktop stylesheet carries the same tokens (drift guard)
{
	import std.algorithm.searching : canFind;
	import std.file : exists, readText;

	enum css = "desktop/src/app.css";
	if (!exists(css))
		return; // e.g. a release build from a copy without the desktop folder
	auto text = readText(css);
	foreach (i; 1 .. roleCount)
	{
		auto r = cast(Role) i;
		if (r == Role.ansi)
			continue;
		assert(text.canFind("--tok-" ~ roleName(r) ~ ": " ~ outputPalette().light.color(r).toHex() ~ ";"),
			"desktop/src/app.css is missing the light --tok-" ~ roleName(r));
		assert(text.canFind("--tok-" ~ roleName(r) ~ ": " ~ outputPalette().dark.color(r).toHex() ~ ";"),
			"desktop/src/app.css is missing the dark --tok-" ~ roleName(r));
	}
}
