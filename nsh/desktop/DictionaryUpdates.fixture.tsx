import { host, mount, signal } from "nsh";
import { DictionaryUpdatesView } from "./DictionaryUpdatesView";
import type { DictionaryUpdateState } from "./dictionaryUpdates";

const state = signal<DictionaryUpdateState>({
  phase: "available", activeReleaseId: "2026.11.12.1", availableReleaseId: "2026.11.13.1",
  downloadedBytes: 0, totalBytes: 1048576, message: null, activeWithdrawn: host.params.withdrawn === true, canRollback: true,
  policy: { automaticChecks: true, automaticInstall: false },
  resourcesPending: false, optionalResources: [], droppedResourceIds: [], loadedRevision: 0,
});
mount(() => <DictionaryUpdatesView state={state()} onCommand={(action, checks, install) => {
  host.post("dictionaryUpdateCommand", { action, checks: checks ?? state().policy.automaticChecks, install: install ?? state().policy.automaticInstall });
  if (action === "policy") state.set({ ...state(), policy: { automaticChecks: checks ?? state().policy.automaticChecks, automaticInstall: install ?? state().policy.automaticInstall } });
}} onInstall={(confirmedDropped) => {
  host.post("dictionaryInstall", { confirmedDropped });
  state.set({ ...state(), phase: "downloading", downloadedBytes: 524288 });
}} />);
