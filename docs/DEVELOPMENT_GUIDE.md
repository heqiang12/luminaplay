# 星幕 (LuminaPlay) 完整开发与架构设计文档

> **项目定位**：面向 **Windows + Android** 双端的跨平台全品类影视聚合播放器（电影、电视剧、动漫、综艺），采用「元数据优先 + 壳源分离 + 远程规则热更新 + 网盘标准兼容层」架构。

---

## 1. 核心架构理念

传统追番/影视工具多为「选源 → 搜片 → 播放」模式，存在片单杂乱、同名剧集重复、换源丢进度、无法联动个人网盘等痛点。星幕 (LuminaPlay) 采用 **Metadata-First（元数据优先）+ Unified Provider（统一播放源抽象）** 双层解耦设计：

1. **找片与播放彻底分离**：发现页、排行榜、分类筛选、详情海报墙均由「元数据聚合中心」驱动；用户进入详情页准备播放时，再并发调度已启用的多类型播放源（在线规则插件、标准 JSON 源、AList/WebDAV/网盘源）。
2. **壳源分离与热更新**：客户端本体保持纯净，不硬编码第三方影视站点。在线规则通过本地持久化目录加载，并支持订阅远程 `index.json` 仓库实现启动增量热更新。
3. **跨源无缝续播**：观看历史记录语义化的「统一媒体 ID + 源 ID + 线路 + 集数索引 + 毫秒级进度」，支持一键从上次的源与进度继续播放，也支持在原源失效时跨源按集数对齐无缝衔接。
4. **网盘前瞻兼容**：将 AList / OpenList / WebDAV 与未来夸克原生网盘统一抽象为 `MediaProvider` 的子类，内置目录扫描、文件名季集刮削（`S01E05` / `第05集`）与带鉴权 Header 的流式播放能力。即使暂无服务器，架构与配置入口也已就绪，后续接入零重构。

---

## 2. 技术栈选型

| 层级 | 选型 | 选型依据 |
| :--- | :--- | :--- |
| **跨端框架** | Flutter (3.x / Dart 3.x) | 单套代码原生编译 Windows 桌面与 Android APK，渲染流畅，双端一致性高 |
| **状态管理** | `flutter_riverpod` | 依赖注入清晰、可测试性强、无 `BuildContext` 强耦合，适合复杂异步多源聚合 |
| **路由系统** | `go_router` | 支持声明式路由、响应式 `ShellRoute` 导航与深度参数传递 |
| **视频引擎** | `media_kit` (`libmpv`) | Windows/Android 双端 API 统一；支持 MKV/HEVC/M3U8/外挂字幕/自定义 HTTP Header 透传 |
| **网络层** | `dio` | 支持自定义超时、代理、拦截器、Header 注入与反代域名切换 |
| **本地数据库** | `sqflite` + `sqflite_common_ffi` | Android 用原生 SQLite，Windows 与单元测试用 FFI SQLite，API 完全统一 |
| **网页解析** | `html` + `xpath_selector_html_parser` | 纯 Dart 实现，兼容 Kazumi 风格 XPath 规则，无平台原生依赖 |
| **图片缓存** | `cached_network_image` | 本地磁盘缓存与占位图管理，支持反代图片域名 |
| **测试体系** | `flutter_test` + 本地 `dart:io` `HttpServer` | 覆盖数据库、元数据解析、XPath/CMS/WebDAV 插件引擎、远程热更新与 Widget 交互 |

---

## 3. 总体分层架构

```text
lib/
├── main.dart                         # 应用入口（初始化 FFI SQLite、MediaKit、ProviderScope）
├── app/
│   ├── app.dart                      # MaterialApp.router 根节点与主题装配
│   ├── router.dart                   # GoRouter 路由表与 ShellRoute
│   ├── theme.dart                    # 深色影院主题 & 浅色主题定义
│   └── responsive_shell.dart         # Windows 左侧栏 / Android 底部栏自适应框架
├── core/
│   ├── constants/                    # 全局常量（插件 API Level、默认镜像、协议版本）
│   ├── models/                       # 核心领域模型（MediaItem, Episode, PlayStream, WatchHistory 等）
│   ├── network/                      # Dio 工厂、代理与反代镜像工具
│   ├── storage/                      # SQLite 数据库初始化、Schema 迁移、键值设置存储
│   └── utils/                        # 版本号比较 (SemVer)、剧集文件名解析器、时长格式化
├── features/
│   ├── catalog/                      # 元数据聚合中心 & 聚合发现页
│   │   ├── data/                     # TMDB Provider、Bangumi Provider、聚合仓储
│   │   ├── providers/                # Riverpod 状态控制器（分类/筛选/分页/搜索）
│   │   └── presentation/             # 发现页、全局搜索页、海报卡片组件
│   ├── history/                      # 观看历史、收藏追剧与精准续播引擎
│   │   ├── data/                     # SQLite HistoryDao / FavoriteDao
│   │   ├── domain/                   # ResumePlaybackService（续播定位 + 跨源集数对齐）
│   │   └── presentation/             # 首页继续观看横栏、完整历史页、收藏片库页
│   ├── plugins/                      # 多类型插件系统、远程索引与热更新
│   │   ├── domain/                   # MediaProvider 抽象接口、PluginManifest 模型
│   │   ├── engines/                  # XPath 引擎、CMS JSON 引擎、AList/WebDAV 兼容引擎
│   │   ├── data/                     # 本地持久化、Assets 种子释放、远程 index.json 增量更新
│   │   └── presentation/             # 插件管理页、订阅源管理、规则导入/测试工具
│   ├── detail/                       # 统一影视详情页（多源并发匹配 + 线路/选集切换）
│   ├── player/                       # 跨端播放器（media_kit 封装、双端手势/快捷键、自动存进度）
│   └── settings/                     # 设置中心（TMDB Key/反代、更新策略、网盘挂载配置、数据备份）
└── assets/
    └── plugins/                      # 随包内置的规则规范示例（首次启动释放至本地可读写目录）
```

---

## 4. 数据库 Schema 设计（SQLite）

数据库版本号起始为 `v1`，位于用户应用数据目录 `luminaplay.db`。

### 4.1 观看历史表 (`watch_history`)

核心目标：**精准记录“上次看的源 + 线路 + 第几集 + 毫秒进度”，并支持源失效后按 `episode_index` 跨源对齐。**

```sql
CREATE TABLE watch_history (
  media_uid         TEXT PRIMARY KEY,  -- 统一影视 ID (如 tmdb:tv:1399 / bgm:425998 / plugin:xxx:101)
  media_type        TEXT NOT NULL,     -- movie | tv | anime | variety
  media_title       TEXT NOT NULL,
  poster_url        TEXT DEFAULT '',
  year              TEXT DEFAULT '',
  provider_id       TEXT NOT NULL,     -- 上次播放使用的源 ID (插件 ID 或网盘挂载 ID)
  provider_name     TEXT NOT NULL,     -- 源展示名称
  provider_item_id  TEXT NOT NULL,     -- 该源下的资源唯一标识 (网盘存目录/文件 ID，禁止存过期直链)
  route_name        TEXT DEFAULT '',   -- 线路名称 (如 线路1 / 原画 / M3U8)
  episode_index     INTEGER NOT NULL,  -- 当前第几集 (1-based，换源对齐核心键)
  episode_id        TEXT NOT NULL,     -- 该源下的分集唯一标识 / 播放页路径
  episode_title     TEXT DEFAULT '',   -- 如 "第05集"
  position_ms       INTEGER NOT NULL DEFAULT 0,
  duration_ms       INTEGER NOT NULL DEFAULT 0,
  is_completed      INTEGER NOT NULL DEFAULT 0,
  updated_at        INTEGER NOT NULL   -- Unix 毫秒时间戳 (用于跨端同步合并)
);
CREATE INDEX idx_watch_history_updated ON watch_history(updated_at DESC);
```

### 4.2 追剧收藏表 (`favorites`)

```sql
CREATE TABLE favorites (
  media_uid         TEXT PRIMARY KEY,
  media_type        TEXT NOT NULL,
  title             TEXT NOT NULL,
  poster_url        TEXT DEFAULT '',
  year              TEXT DEFAULT '',
  rating            REAL DEFAULT 0,
  overview          TEXT DEFAULT '',
  created_at        INTEGER NOT NULL
);
```

### 4.3 插件仓库订阅表 (`plugin_subscriptions`)

```sql
CREATE TABLE plugin_subscriptions (
  id                TEXT PRIMARY KEY,
  name              TEXT NOT NULL,
  index_url         TEXT NOT NULL,     -- 远程 index.json 地址
  mirror_prefix     TEXT DEFAULT '',   -- 可选加速镜像前缀 (如 GitHub Proxy)
  enabled           INTEGER NOT NULL DEFAULT 1,
  last_synced_at    INTEGER DEFAULT 0
);
```

### 4.4 网盘 / AList / WebDAV 挂载配置表 (`cloud_mounts`)

```sql
CREATE TABLE cloud_mounts (
  id                TEXT PRIMARY KEY,
  name              TEXT NOT NULL,     -- 如 "我的夸克(AList)"
  protocol          TEXT NOT NULL,     -- webdav | alist_api | quark_native
  base_url          TEXT NOT NULL,     -- 如 https://nas.example.com/dav/quark
  root_path         TEXT DEFAULT '/',
  username          TEXT DEFAULT '',
  secret_token      TEXT DEFAULT '',   -- 密码 / Token / Cookie
  enabled           INTEGER NOT NULL DEFAULT 1,
  created_at        INTEGER NOT NULL
);
```

### 4.5 应用配置表 (`app_settings`)

采用 `key TEXT PRIMARY KEY, value TEXT NOT NULL` 存储结构化配置：
* `tmdb_api_key`：用户自填 TMDB API Key
* `tmdb_api_base`：TMDB API 反代地址（默认官方，可一键切换自定义反代）
* `tmdb_image_base`：TMDB 图片 CDN 反代地址
* `auto_update_plugins`：启动自动检查并增量更新规则开关（默认开启）
* `playback_speed`：默认播放倍速
* `webdav_sync_config`：预留跨端同步配置 JSON（后续扩展 Windows ↔ Android 历史合并）

---

## 5. 核心业务流程规范

### 5.1 聚合发现与搜索降级策略
* **已配置 TMDB API Key**：电影、电视剧、综艺、动漫全品类由 TMDB Discover/Trending/Search 提供，动漫排期与中文标签由 Bangumi 增强。
* **未配置 TMDB API Key（开箱即用体验）**：自动启用 Bangumi 公开 API（免 Key 拉取每日放送与动漫搜索），并在顶部给出轻量引导提示配置 TMDB Key 解锁全影视片库；同时仍可直接通过「聚合搜索」直搜所有已启用的在线插件与网盘挂载。

### 5.2 多源聚合与网盘优先策略
用户点击任意影视卡片进入 `MediaDetailPage` 后：
1. 若存在对应 `media_uid` 的 `watch_history`，顶部主按钮显示：**「继续观看 · 第 X 集 (mm:ss) · 来自 XXX 源」**。
2. 后台并发调用所有已启用的 `MediaProvider.search(title)`：
   * `cloud_mounts`（AList / WebDAV / 未来夸克直连）结果**置顶优先显示**，自动按文件名正则识别季集（`S01E05`、`EP05`、`第05集`）。
   * 在线插件按用户配置的优先级依次展示线路与选集。
3. **跨源无缝换源**：若上次使用的源已下线或播不动，点击任意其他可用源时，`ResumePlaybackService` 根据历史记录中的 `episode_index` 自动定位目标源对应集数，并默认带上上次的 `position_ms` 续播。

### 5.3 播放器与进度持久化契约
* 播放器底层采用 `media_kit`，通过 `Media(url, httpHeaders: stream.headers)` 原生注入防盗链所需的 `Referer`、`User-Agent`、`Cookie`、`Authorization`。
* 进度落盘触发点（四重保障防丢失）：
  1. 播放中每 5 秒节流保存一次；
  2. 用户暂停或拖动进度条结束时保存；
  3. 切换集数/换源前保存；
  4. 退出播放页 (`dispose`) 或 App 切后台时立即保存。
* 播放进度达到总时长 **95%** 以上时，自动标记当前集 `is_completed = 1`，播放结束后自动连播下一集并更新历史记录为下一集 `position_ms = 0`。

---

## 6. 跨端适配规范（Windows + Android）

| 场景 | Windows 桌面端 | Android 移动端 |
| :--- | :--- | :--- |
| **一级导航** | 左侧 `NavigationRail`（宽屏自动展开标签） | 底部 `NavigationBar` |
| **海报网格** | 动态响应宽度（4~7 列，支持鼠标悬停高亮） | 竖屏 3 列，横屏 5 列 |
| **播放操控** | 空格暂停、方向键 `←/→` 快退/进 10 秒、`↑/↓` 音量、`F`/`Esc` 全屏 | 双击暂停、左侧上下滑调亮度、右侧调音量、左右滑调进度、横竖屏全屏切换 |
| **持久化目录** | `getApplicationSupportDirectory()` 下独立子目录 | App 专属外部/内部存储目录 |

---

## 7. 逐项开发与测试验证标准

每一模块开发完毕必须通过以下验收才进入下一模块：
1. **静态分析零错误**：`flutter analyze` 无 Error/Warning。
2. **模块级自动化测试**：每项核心逻辑具备独立单元测试（使用内存 SQLite 与本地 `HttpServer` Mock，不依赖外网稳定性）。
3. **双端构建验证**：核心里程碑分别验证 `flutter build windows` 与 `flutter build apk`，确保原生依赖（`media_kit`、`sqlite3`）在双端链接完整、运行无崩溃。
