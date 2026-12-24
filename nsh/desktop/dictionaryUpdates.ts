export type OptionalResourcePhase = "notDownloaded" | "queued" | "downloading" | "installed" | "failed";
export type OptionalResource = {
  id: string;
  kind: string;
  byteLength: number;
  phase: OptionalResourcePhase;
  message: string | null;
  name: string;
  recordCount: number | null;
  source: string | null;
  downloadedBytes: number;
  unavailableReason: string | null;
  /** It has files, usable or not, or is still wanted although they are gone. */
  removable: boolean;
};
export type DictionaryResourceAction = "download" | "cancel" | "remove";
export type DictionaryUpdateState = {
  phase: string;
  activeReleaseId: string | null;
  availableReleaseId: string | null;
  downloadedBytes: number;
  totalBytes: number;
  message: string | null;
  activeWithdrawn: boolean;
  canRollback: boolean;
  policy: { automaticChecks: boolean; automaticInstall: boolean };
  /** The host is still verifying installed files; optionalResources is not filled yet. */
  resourcesPending: boolean;
  optionalResources: OptionalResource[];
  droppedResourceIds: string[];
  /** Changes when the host has loaded a different set of downloaded resources. */
  loadedRevision: number;
};
export type DictionaryUpdateAction = "check" | "cancel" | "rollback" | "ignore" | "policy";

export function decodeDictionaryUpdate(text: string): DictionaryUpdateState {
  const value = object(JSON.parse(text));
  const policy = object(value.policy);
  if (typeof value.phase !== "string" || typeof policy.automaticChecks !== "boolean" || typeof policy.automaticInstall !== "boolean") {
    throw new Error("词库更新状态格式无效");
  }
  const string = (value: unknown) => typeof value === "string" ? value : null;
  const number = (value: unknown) => typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : 0;
  return {
    phase: value.phase, activeReleaseId: string(value.activeReleaseId), availableReleaseId: string(value.availableReleaseId),
    downloadedBytes: number(value.downloadedBytes), totalBytes: number(value.totalBytes), message: string(value.message),
    activeWithdrawn: value.activeWithdrawn === true, canRollback: value.canRollback === true,
    policy: { automaticChecks: policy.automaticChecks, automaticInstall: policy.automaticInstall },
    resourcesPending: value.resourcesPending === true,
    optionalResources: array(value.optionalResources).map((item) => {
      const resource = object(item);
      const phase = phases.find((known) => known === resource.phase);
      if (typeof resource.id !== "string" || typeof resource.kind !== "string" || !phase) throw new Error("词库更新状态格式无效");
      return {
        id: resource.id, kind: resource.kind, byteLength: number(resource.byteLength), phase, message: string(resource.message),
        removable: resource.removable === true,
        name: string(resource.name) ?? resource.id,
        recordCount: typeof resource.recordCount === "number" ? number(resource.recordCount) : null,
        source: string(resource.source), downloadedBytes: number(resource.downloadedBytes),
        unavailableReason: string(resource.unavailableReason),
      };
    }),
    droppedResourceIds: array(value.droppedResourceIds).filter((id): id is string => typeof id === "string"),
    loadedRevision: number(value.loadedRevision),
  };
}
const phases: readonly OptionalResourcePhase[] = ["notDownloaded", "queued", "downloading", "installed", "failed"];
function array(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}
function object(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("词库更新状态格式无效");
  return value as Record<string, unknown>;
}
