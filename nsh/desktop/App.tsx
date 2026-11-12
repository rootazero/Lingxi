import { mount } from "nsh";
import { Workbench } from "./Workbench";
import { createUserHost } from "./native";

const host = createUserHost();
const initialSettings = host.settings();
const settings = {
  ...initialSettings.settings,
  candidateOrientation: initialSettings.settings.candidateOrientation === "vertical" ? "vertical" as const : "horizontal" as const,
};

mount(() => <Workbench host={host} settings={settings} />);
