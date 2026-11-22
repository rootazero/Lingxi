import { mount } from "nsh";
import { Workbench } from "./Workbench";
import { createUserHost } from "./native";

const host = createUserHost();
const initialSettings = host.settings();

mount(() => (
  <Workbench
    host={host}
    settings={initialSettings.settings}
    initialPersistenceError={initialSettings.persistenceError}
  />
));
