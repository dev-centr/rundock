import { createSignal } from "solid-js";
import {
  createThemeStore,
  formatThemeDiscussionBody,
  inputLabels,
  serializeTheme,
  type ThemeDocument,
  type ThemeEntry,
  type ThemeMode,
  type ThemeTokens,
} from "@devcentr/theme-engine";

export type { ThemeDocument, ThemeEntry, ThemeMode, ThemeTokens };
export { serializeTheme, inputLabels };

const store = createThemeStore({
  storageKey: "rundock-theme-settings",
  legacyKey: "rundock-theme",
  enableV1Migration: true,
});
const [version, setVersion] = createSignal(0);
store.subscribe(() => setVersion((n) => n + 1));

export function theme(): ThemeMode {
  version();
  return store.theme();
}
export function isOverridden(): boolean {
  version();
  return store.isOverridden();
}
export function themeEntries(): ThemeEntry[] {
  version();
  return store.themeEntries();
}
export function lightThemeId(): string {
  version();
  return store.lightThemeId();
}
export function darkThemeId(): string {
  version();
  return store.darkThemeId();
}
export function themeTokens(id: string): ThemeTokens | null {
  version();
  return store.themeTokens(id);
}
export function themeInputColors(id: string): string[] {
  version();
  return store.themeInputColors(id);
}
export function hasInputOverride(id: string): boolean {
  version();
  return store.hasInputOverride(id);
}
export function hasTokenEdits(id: string): boolean {
  version();
  return store.hasTokenEdits(id);
}

export const toggleTheme = () => store.toggleTheme();
export const selectTheme = (id: string) => store.selectTheme(id);
export const setThemeColors = (id: string, colors: string[]) => store.setThemeColors(id, colors);
export const setTokenValue = (id: string, key: keyof ThemeTokens, value: string) =>
  store.setTokenValue(id, key, value);
export const resetTheme = (id: string) => store.resetTheme(id);
export const clearThemeColors = (id: string) => store.clearThemeColors(id);
export const saveCustomTheme = (doc: ThemeDocument) => store.saveCustomTheme(doc);
export const deleteCustomTheme = (id: string) => store.deleteCustomTheme(id);
export const importThemeText = (text: string) => store.importThemeText(text);
export const documentFor = (id: string) => store.documentFor(id);
export const discussionBody = (doc: ThemeDocument) => formatThemeDiscussionBody("Rundock desktop app", doc);
export const initTheme = () => store.init();
