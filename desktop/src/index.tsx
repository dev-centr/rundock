import { render } from "solid-js/web";
import App from "./App";
import ToastView from "./components/ToastView";
import { registerThemeTools } from "./lib/agent-tools";
import { initTheme } from "./lib/theme";
import "./app.css";

const isToast = new URLSearchParams(window.location.search).get("view") === "toast";
if (isToast) {
  document.documentElement.classList.add("toast-window");
  if (/linux/i.test(navigator.userAgent)) {
    document.documentElement.classList.add("toast-linux");
  }
  document.documentElement.style.background = "transparent";
  document.body.style.background = "transparent";
}
initTheme();
if (isToast) {
  render(() => <ToastView />, document.getElementById("root")!);
} else {
  registerThemeTools();
  render(() => <App />, document.getElementById("root")!);
}
