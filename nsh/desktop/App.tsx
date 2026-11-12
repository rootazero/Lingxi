import { mount } from "nsh";
import { Workbench } from "./Workbench";
import { createUserHost } from "./native";
import baseDictionaryUrl from "./resources/dictionaries/base.lx?url";
import domainDictionaryUrl from "./resources/dictionaries/domain.lx?url";

// Native arguments keep URL imports live so NSH retains real packaged files.
const host = createUserHost(baseDictionaryUrl, domainDictionaryUrl);
const initialSettings = host.settings();

mount(() => (
  <Workbench
    host={host}
    settings={initialSettings.settings}
    initialPersistenceError={initialSettings.persistenceError}
  />
));
