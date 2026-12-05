import { render } from "solid-js/web";
import App from "./App";
import { registerThemeTools } from "./lib/agent-tools";
import { initTheme } from "./lib/theme";
import "./app.css";

initTheme();
registerThemeTools();
render(() => <App />, document.getElementById("root")!);
