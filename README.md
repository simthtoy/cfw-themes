# Clash for Windows 轻量双主题包（图谱 / 水墨）

为原版 **Clash for Windows（v0.20.39）** 打造的纯前端无框轻量主题包，内置 **两套深色主题** 与 **左下角一键秒切（图谱 / 水墨 / 原版）**。

> **安全与合规说明**：本发布包**不包含**任何 `Clash for Windows.exe`、`app.asar`、内核二进制文件或个人配置，仅包含纯文本 CSS / JS / PowerShell 脚本，代码完全透明可审计。

## 效果预览

### 1. 图谱 · 深空星空无框（`blueprint-dark.css`）
![图谱预览](previews/preview-blueprint.png)

### 2. 水墨 · 墨夜宣纸无框（`washi-ink.css`）
![水墨预览](previews/preview-washi.png)

## 特性亮点

- **去卡片化无框布局**：策略组与节点默认去边框、去厚阴影；选中节点以柔和渐变微光高亮，右侧 4 个操作按钮静默半透明、悬停提亮。
- **双主题 + 一键回原版**：
  - **图谱**：深空星点 + 顶部蓝青地平微光，多色语义强调（蓝 / 青 / 翠 / 琥珀 / 玫红）。
  - **水墨**：墨夜宣纸底色 + 远山剪影，赭金 / 朱砂 / 抹茶 / 靛蓝雅致配色。
  - **原版**：左下角胶囊按钮随时切回 CFW 官方默认样式。
- **极低资源占用**：零 `MutationObserver`、零 `backdrop-filter`、最小化到托盘时自动暂停定时器，切换策略组丝滑跟手。
- **自动加载策略组彩色图标**：自动读取 Mihomo `/proxies` 的 `icon:` 字段并缓存到本地 `icon-cache/`（支持 PNG / SVG / WebP / JPG），优先走本地代理下载、失败自动直连回退；纯黑单色品牌图标（如 OpenAI、X、Apple、GitHub 等）自动反色提亮，避免暗底吞没。
- **修复内核版本显示**：在 `General` 页面将 `Clash Core: Unknown (9090)` 自动替换为实时 `Mihomo vX.Y.Z (9090)`。
- **字体与表情修复**：保留 `Material Icons` 与 `codicon` 图标字体；将 `TwemojiMozilla` 置于西文/等宽字体栈末尾，确保数字清晰且策略组与日志国旗正常显示。
- **零依赖安装与可逆还原**：仅依赖 Windows 自带 PowerShell 5.1（无需 Node.js / Python），自动识别安装版与便携版；首次安装自动备份 `app.asar.orig` 并校验 SHA-256，支持随时一键字节级还原。

## 快速使用

### 安装主题
1. 下载并解压本发布包到任意目录。
2. 双击运行 **`安装主题.bat`**。
   - 脚本会自动定位你的 Clash for Windows 目录（未自动找到时支持拖入 `Clash for Windows.exe` 或粘贴目录路径）。
   - 自动备份 `resources\app.asar` → `app.asar.orig`（绝不覆盖已有原版备份）。
   - 仅以追加方式在 `dist/electron/index.html` 注入 1 行双路径主题加载器，并重新计算 ASAR 校验头，回读验证 `index.html`、`renderer.js`、`main.js` 的 SHA-256。
3. 启动 CFW 后，左下角即可一键切换 **「图谱 / 水墨 / 原版」**。

### 彻底还原原版
双击运行 **`还原原版.bat`**，脚本会自动用 `app.asar.orig` 按字节还原官方 `app.asar` 并校验 SHA-256。
如需同时删除主题文件夹，可在 PowerShell 中运行：
```powershell
.\scripts\restore.ps1 -RemoveThemes
```

## 目录结构

```text
cfw-themes-release/
├─ 安装主题.bat               # 一键安装入口
├─ 还原原版.bat               # 一键还原入口
├─ README.md                  # 使用说明
├─ 论坛发帖模板.md            # 可直接复制的中文发帖文案
├─ LICENSE                    # MIT 开源协议
├─ themes/
│  ├─ blueprint-dark.css      # 图谱 · 深空星空无框暗房
│  ├─ washi-ink.css           # 水墨 · 墨夜宣纸无框
│  └─ cfw-theme-loader.js     # 主题切换、图标缓存、内核版本显示加载器
├─ scripts/
│  ├─ install.ps1             # 零依赖 PowerShell 5.1 ASAR 补丁与部署脚本
│  └─ restore.ps1             # SHA-256 校验还原脚本
└─ previews/
   ├─ preview-blueprint.png   # 图谱预览图（全脱敏示例数据）
   └─ preview-washi.png       # 水墨预览图（全脱敏示例数据）
```

## 常见问题

- **没有看到策略组图标？**
  加载器会自动读取当前配置中 Mihomo 策略组的 `icon:` 字段。如果你的订阅没有内置 `icon:`，也可以在主题目录（`%USERPROFILE%\.config\clash\themes\` 或便携版 `<CFW目录>\themes\`）自行新建一个 `icon-map.json`（键为策略组名，值为 HTTPS 图片地址）来手动映射。
- **如何自定义配色或圆角？**
  直接编辑主题目录下的 `blueprint-dark.css` 或 `washi-ink.css` 保存即可，加载器内置 `fs.watch` 热重载，无需重启 CFW。
- **安全软件提示怎么办？**
  安装脚本仅对本地 `app.asar` 做 1 行加载器追加并写入纯文本 CSS/JS，可随时右键查看 `scripts/install.ps1` 与 `themes/cfw-theme-loader.js` 源码验证。

## 兼容性

- 主要适配：**Clash for Windows v0.20.39**（安装版与便携版均已验证）。
- 系统要求：**Windows 10 / 11**（自带 PowerShell 5.1 与 .NET Framework 4.x）。
- 其他较旧版本 CFW 理论上同样支持（仅需 `dist/electron/index.html` 含 `</body>`），但部分 CSS 选择器可能需要微调。

## 致谢

- 图标风格参考：[WHATSINStash](https://github.com/shindgewongxj/WHATSINStash)、[Koolson/Qure](https://github.com/Koolson/Qure)
- 内核接口：[Mihomo](https://github.com/MetaCubeX/mihomo)

## License

[MIT](LICENSE)
