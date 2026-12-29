import { glassStyle } from "~/store";

/**
 * Renders the live CSS glass backdrop behind the top header or bottom footer bar.
 * Kept as a separate sibling layer under the bar's `z-10` content so the vertical
 * fade-out mask dissolves only the glass surface without fading controls or creating
 * a backdrop root on the bar container itself.
 */
export default function FrameGlassBar(props: { edge: "top" | "bottom" }) {
  return (
    <div
      class="rundock-frame-glass pointer-events-none absolute inset-0 z-0"
      data-glass-edge={props.edge}
      data-glass-style={glassStyle()}
      data-testid={`frame-glass-${props.edge}`}
      aria-hidden="true"
    />
  );
}
