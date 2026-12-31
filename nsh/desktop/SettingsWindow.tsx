import { Window } from "nsh/desktop";
import { Workbench } from "./Workbench";

/**
 * The app's root. NSH opens no window by itself for a root that declares one, and Workbench declares the input
 * preview, so the settings window has to be declared too. Its title and sizes come from nsh.json.
 */
export function SettingsWindow(props: Parameters<typeof Workbench>[0]) {
  return <Window id="main" titleBar={{ style: "hidden", controls: "system" }}><Workbench {...props} /></Window>;
}
