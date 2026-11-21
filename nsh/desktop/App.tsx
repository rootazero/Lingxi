import { mount } from "nsh";
import { Workbench } from "./Workbench";
import { createUserHost } from "./native";
import baseDictionaryUrl from "./resources/dictionaries/base.lx?url";
import domainDictionaryUrl from "./resources/dictionaries/domain.lx?url";
import englishDictionaryUrl from "./resources/dictionaries/english-words.tsv?url";
import emojiAnnotationsUrl from "./resources/dictionaries/emoji-annotations.tsv?url";
import englishNoticeUrl from "./resources/NOTICE-english.txt?url";
import emojiNoticeUrl from "./resources/NOTICE-emoji.txt?url";
import resourceManifestUrl from "./resources/manifest.json?url";

// Keep supplemental resources, their license notices, and manifest in the canonical package asset graph.
void [englishDictionaryUrl, emojiAnnotationsUrl, englishNoticeUrl, emojiNoticeUrl, resourceManifestUrl];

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
