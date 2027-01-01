import { expect, open, test } from "nsh/test";

test("voice Workbench previews independently and requires explicit insertion", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 700 });
  await app.press("开始本地语音");
  expect(app.texts()).toContain("语音临时预览：本地临时文本");
  expect(app.texts()).toContain("已提交：—");
  expect(app.texts()).toContain("编码：nihao");
  await app.press("结束录音");
  expect(app.texts()).toContain("语音最终预览：本地最终文本");
  expect(app.texts()).toContain("语音临时预览：—");
  expect(app.texts()).toContain("已提交：—");
  await app.press("确认插入语音");
  expect(app.texts()).toContain("已提交：本地最终文本");
  expect(app.texts()).toContain("编码：nihao");
  expect(app.texts()).not.toContain("已提交：本地最终文本本地最终文本");
});

test("voice Workbench cancellation and output changes clear the separate preview", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 640 });
  await app.press("开始本地语音");
  await app.press("取消语音");
  expect(app.texts()).toContain("语音临时预览：—");
  expect(app.texts()).toContain("已提交：—");
  await app.press("开始本地语音");
  await app.press("结束录音");
  await app.press("清空输出");
  expect(app.texts()).toContain("语音最终预览：—");
  expect(app.texts()).toContain("已提交：—");
});

test("voice Workbench shows native permission/model errors without inserting", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 700, host: { params: { voiceError: "fixture：麦克风权限被拒绝 / 语言模型缺失" } } });
  await app.press("开始本地语音");
  expect(app.texts()).toContain("fixture：麦克风权限被拒绝 / 语言模型缺失");
  expect(app.texts()).toContain("已提交：—");
  expect(app.texts()).toContain("编码：nihao");
});

test("preview F8 releases into an unconfirmed preview", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", width: 700 });
  await app.press("拼音输入框");
  await app.keyboard.press("F8");
  expect(app.texts()).toContain("语音最终预览：本地最终文本");
  expect(app.texts()).toContain("已提交：—");
  app.dispose();
});

test("modified voice shortcut reports conflict without starting capture", async () => {
  const app = await open("./Workbench.fixture.tsx", { platform: "windows", host: { params: { observeVoice: true }, handlers: { persist: null } } });
  await app.press("拼音输入框");
  await app.keyboard.press("shift+F8");
  expect(app.texts().join(" ")).toContain("快捷键冲突");
  expect(JSON.stringify(app.host.posts())).not.toContain('"voiceOperation":"start"');
  app.dispose();
});
