import { mount } from "nsh";
import { createUserHost } from "./native";
import { SettingsWindow } from "./SettingsWindow";

const host = createUserHost();
const initialSettings = host.settings();

mount(() => (
  <SettingsWindow
    host={host}
    onOpenLocation={(target) => host.openPreferencesLocation(target)}
    settings={initialSettings.settings}
    initialPersistenceError={initialSettings.persistenceError}
  />
));
