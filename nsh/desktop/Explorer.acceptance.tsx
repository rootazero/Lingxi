// Interactive Windows acceptance only. Do not include in *.test.tsx discovery.
// These cases intentionally open Explorer. See the Windows README.
import { open, test } from "nsh/test";

test("native preferences reveals only its isolated configuration in Explorer", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 820, height: 600 });
  try {
    await app.press("加载真实原生宿主");
    await app.waitFor("设置分类：高级", { timeout: 20000 });
    await app.press("设置分类：高级");
    await app.press("打开配置文件");
    await app.waitFor("无法打开位置：配置文件不存在");
    await app.press("设置分类：中文输入");
    await app.press("输入方式：双拼");
    await app.press("小鹤双拼 · xiaohe");
    await app.press("应用输入设置");
    await app.waitFor("输入设置已应用并保存。");
    await app.press("设置分类：高级");
    await app.press("打开配置文件");
    await app.waitFor("已在资源管理器中定位配置文件。");
  } finally {
    app.dispose();
  }
});

test("native preferences opens its isolated data directory in Explorer", async () => {
  const app = await open("./AiWorkbench.fixture.tsx", { platform: "windows", width: 820, height: 600 });
  try {
    await app.press("加载真实原生宿主");
    await app.waitFor("设置分类：高级", { timeout: 20000 });
    await app.press("设置分类：高级");
    await app.press("打开数据目录");
    await app.waitFor("已打开数据目录。");
  } finally {
    app.dispose();
  }
});
