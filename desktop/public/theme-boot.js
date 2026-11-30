// Keep in sync with src/lib/theme.ts. Runs before first paint.
(function () {
  var dark = window.matchMedia("(prefers-color-scheme: dark)").matches;
  var system = dark ? "dark" : "light";
  var theme = system;
  try {
    var saved = JSON.parse(localStorage.getItem("rundock-theme") || "null");
    // A manual choice only lasts while the OS theme is the one it was made against.
    if (saved && saved.system === system && (saved.theme === "light" || saved.theme === "dark")) theme = saved.theme;
    else localStorage.removeItem("rundock-theme");
  } catch (e) {}
  document.documentElement.classList.toggle("dark", theme === "dark");
  document.documentElement.style.colorScheme = theme;
})();
