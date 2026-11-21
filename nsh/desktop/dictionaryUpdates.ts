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
};
export type DictionaryUpdateAction = "check" | "install" | "cancel" | "rollback" | "ignore" | "policy";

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
  };
}
function object(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("词库更新状态格式无效");
  return value as Record<string, unknown>;
}
