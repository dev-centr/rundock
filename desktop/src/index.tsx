import { render } from "solid-js/web";
import App from "./App";
import ToastView from "./components/ToastView";
import { registerThemeTools } from "./lib/agent-tools";
import { initTheme } from "./lib/theme";
import "./app.css";

initTheme();
const isToast = new URLSearchParams(window.location.search).get("view") === "toast";
if (isToast) {
  document.documentElement.style.background = "transparent";
  document.body.style.background = "transparent";
  render(() => <ToastView />, document.getElementById("root")!);
} else {
  registerThemeTools();
  render(() => <App />, document.getElementById("root")!);
}
