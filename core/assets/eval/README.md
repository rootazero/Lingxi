# 原创评测数据

所有本目录句子均为项目原创，没有从外部词库或语料复制。2026-09-30 新增长句和开发句由本次实施编写，逐句人工标注无声调规范读音，再由 lingxi-pinyin 音节表与 XIAOHE 编码验证。

- hand-200.tsv 保留历史内容；完整读音由原全拼＋小鹤列联合恢复，每行只有一个合法解。第 181/190 数据行显式保留历史人工“长”读音。第 181–200 行标签 polyphone，共20条。
- hand-long-60.tsv 含11–15字和16–20字各30句，覆盖日常请求、工作安排和说明；全部规范完整键。默认48键的排除与96键诊断须分开报告。
- spelling-dev.tsv 含24条原创短句，每种拼写类型各6条。全拼列是指定 typed keys，小鹤列是规范键，仅适用于全拼开发扫描。小鹤开发扰动须由规范键另外生成并记录适用方案；小鹤尾声母单键属于 Abbrev，不属于 Partial。

manifest.json 定义角色、文件哈希和子集。hand-200/hand-long-60 是 acceptance，spelling-dev 是 development；派生子集和扰动继承角色。applicable_schemes 明确可评的键列，避免把未扰动列当作收益证据。

标注的 schema_version 为1。每行包含 data_row（1起、跳过注释/空行）、sentence、完整 syllables、canonical_quanpin、canonical_xiaohe、tags 和 source。manual 记录人工标注，legacy-keys 记录由旧双方案键唯一恢复的读音。typed 输入的 canonical 键供教学，不能直接拿 typed 键重推读音。

历史 hand-200-typo.tsv 和 hand-200-fuzzy.tsv 原样保存，仅作旧配方对照；旧 typo 的小鹤列没有被扰动。
