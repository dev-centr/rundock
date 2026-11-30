import { For, JSX } from "solid-js";
import type { OutputLine } from "~/api";

/**
 * One output line from the engine's `colorized` spans (shell-colorizer).
 * Offsets are UTF-16 (`start16` / `end16`), so `text.slice` cuts on the same
 * characters the engine tokenized. The colors stay neutral until the output
 * panel is hovered or focused (see `.sc-output` in app.css).
 */
function Line(props: { line: OutputLine }): JSX.Element {
  const parts = () => {
    const { text, spans } = props.line;
    const out: (string | JSX.Element)[] = [];
    let pos = 0;
    for (const sp of spans ?? []) {
      if (sp.start16 < pos || sp.end16 <= sp.start16) continue;
      if (sp.start16 > pos) out.push(text.slice(pos, sp.start16));
      const style: JSX.CSSProperties | undefined =
        sp.role === "ansi" ? { "--sc-ansi-light": sp.rgbLight, "--sc-ansi-dark": sp.rgbDark } : undefined;
      out.push(
        <span class="sc-tok" data-role={sp.role} style={style}>
          {text.slice(sp.start16, sp.end16)}
        </span>,
      );
      pos = sp.end16;
    }
    if (pos < text.length) out.push(text.slice(pos));
    return out;
  };
  return <>{parts()}</>;
}

/** Output lines joined by newlines, for a `<pre class="sc-output">`. */
export function ShellLines(props: { lines: OutputLine[] }): JSX.Element {
  return (
    <For each={props.lines}>
      {(line, i) => (
        <>
          <Line line={line} />
          {i() < props.lines.length - 1 ? "\n" : ""}
        </>
      )}
    </For>
  );
}