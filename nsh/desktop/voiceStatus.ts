import type { VoiceState } from "./native";

export function voiceStatus(state: VoiceState): string {
  if (state.recording) return "正在录音";
  switch (state.stage) {
    case "preparing": return "正在验证设备与语言模型";
    case "finalizing": return "正在停止录音并完成识别";
    case "completed": return state.ticket ? "识别完成，等待确认" : "未识别到文本";
    case "confirmed": return "已确认插入";
    case "failed": return "失败";
    default: return "未录音";
  }
}
