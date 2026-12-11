# 星幕 · LuminaPlay

面向 **Windows + Android** 双端的跨平台全品类影视聚合与多源播放器（电影、电视剧、动漫、综艺）。采用 **「元数据优先 + 壳源分离 + Kazumi/TVBox 协议兼容 + 远程 `index.json` 热更新 + AList/WebDAV 网盘标准兼容」** 架构。

---

## 核心特性

* **全品类元数据聚合发现**：融合 **TMDB v3**（电影/剧集/综艺/动漫，支持分页加载与自定义 API/图片反代）、**Bangumi**（免 Key 支持动画排期、三次元剧集检索与中文简介自动补全）及开箱可播的 **开源影院（CC 公共版权）**。
* **多引擎插件系统与生态兼容**：
  * **跨平台 JS 规则引擎（内置 QuickJS-NG，推荐自写首选）**：Windows + Android 双端本地运行、无需服务器，同时原生兼容 **星幕标准 JS 规则（`search`/`detail`/`play`）** 与 **DRPY2 规则（`var rule = {...}` + 选择器 + `js:` 代码块与 `lazy` 免嗅）**。
  * **Kazumi 原生格式兼容**：直接解析 Kazumi 规则 JSON（`baseURL`/`searchURL`/`searchName`/`searchResult`/`chapterRoads`/`chapterResult`/`usePost`/`referer`）以及 Kazumi 顶层数组格式 `index.json` 规则仓库，配备 Windows WebView2 / Android WebView 双端无头媒体流嗅探兜底。
  * **一键导入 GitHub 规则仓库**：粘贴任意 GitHub 仓库主页、子目录或 `index.json` / `.js` 链接，自动批量导入全部 `.json` 与 `.js` 规则并可选保存为启动自动热更新订阅（支持国内加速镜像前缀）。
  * **TVBox 标准配置一键导入**：支持从链接或明文 JSON 文本（自动处理 `//` 注释）一次性导入 `type=0/1`（CMS XML/JSON）、`type=4`（T4 远程 HTTP API）与 `type=3` 中的跨平台 DRPY/JS 站点，安全跳过仅限安卓 JVM 的 `.jar` 爬虫。
  * **AList / OpenList / WebDAV 网盘适配**：内置文件名季集与画质刮削（`S01E05`、`第12集`、`4K/2160P`），详情页网盘源置顶，播前动态换取新鲜直链。
  * **内置规则编辑器与实时自测器**：支持应用内编辑规则 JSON / JS，输入片名即可实时诊断搜索耗时、命中数、线路与可播流。
* **精准观看历史与跨源无缝续播**：
  * SQLite (`luminaplay.db`) 记录 `当前源 + 当前线路 + 当前集数 + 毫秒进度 + 完播状态`。
  * 续播采用 `libmpv` 原生 `Media.start` 直达目标时间点，支持快进即时同步落盘、退出安全落盘、完播自动连播下一集、源失效自动按集数跨源对齐。
  * 支持导出/导入脱敏 JSON 快照实现 Windows ↔ Android 跨端时间戳合并。
* **跨端 `media_kit` (`libmpv`) 播放器**：支持自定义 HTTP Header 透传、内封音轨与字幕轨切换、倍速、静音、缓冲指示、桌面鼠标悬停唤醒播控条与键盘快捷键（空格 / `←→` 快进退 / `↑↓` 音量 / `M` 静音 / `Esc` 返回）、Android 沉浸全屏与横竖屏切换。

---

## 文档导航

* 完整系统架构与数据库设计：[docs/DEVELOPMENT_GUIDE.md](docs/DEVELOPMENT_GUIDE.md)
* 插件协议与远程 `index.json` 热更新规范：[docs/PLUGIN_SPEC.md](docs/PLUGIN_SPEC.md)
* 远程规则仓库 `index.json` 自动构建脚本：[scripts/build_index.py](scripts/build_index.py)

---

## 常用构建与验证命令

```powershell
# 1. 拉取依赖与静态分析
flutter pub get
flutter analyze

# 2. 全量单元与组件测试（32 项；Windows 下可附带 QuickJS 动态库运行真实 JS 规则测试）
flutter test

# 3. Windows 真机全流程端到端播片与续播验证（调用真实 libmpv 播 1080P HLS）
flutter test integration_test/e2e_real_playback_test.dart -d windows

# 4. 打包双端正式版
flutter build windows --release
flutter build apk --release --split-per-abi
```

---

## 合规声明

本软件本体仅提供跨平台媒体聚合框架、通用协议解析引擎、个人网盘客户端以及 100% 合法的 CC 公共版权/官方公开测试流（Blender 开源电影与 Apple 官方 HLS 测试流），**不内置任何第三方未授权影视站源**。用户可按需自行配置合规的规则仓库、TVBox 标准接口或个人网盘挂载。
