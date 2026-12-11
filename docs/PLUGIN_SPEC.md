# 星幕 (LuminaPlay) 插件协议与远程规则热更新规范（v1）

本文档定义 星幕 (LuminaPlay) 的插件数据格式、多引擎解析协议以及类似 Kazumi 的远程 `index.json` 订阅与启动增量热更新机制。

---

## 1. 设计目标

* **壳源分离**：客户端仅包含通用解析引擎，不内置或硬编码第三方影视站点。
* **多引擎统一**：同一套规则模型与热更新框架，同时支持以下引擎类型：
  1. `js_rule`（**强烈推荐自写首选**）：跨平台标准 JS 规则（`search`/`detail`/`play` 三函数）与 DRPY2 规则，基于内置 QuickJS-NG 在 Windows + Android 双端本地执行，无需服务器。
  2. `tvbox_t4`：TVBox `type=4` 远程 HTTP JSON API。
  3. `cms_json`：标准影视采集 JSON / XML 接口（TVBox `type=0/1`）。
  4. `xpath`：Kazumi 风格声明式 HTML XPath 规则（含双端无头 WebView 嗅探兜底）。
  5. `alist_webdav`：AList / OpenList / WebDAV 网盘挂载协议（含文件名季集自动刮削）。
* **向前兼容**：通过 `apiLevel` 字段控制规则与客户端引擎兼容性，防止旧版客户端误更新新版规则导致解析崩溃。

---

## 2. 远程规则仓库目录结构

规则仓库可以托管在任意支持 HTTPS 静态文件访问的平台（如 GitHub、Gitee、Cloudflare Pages、自建 Nginx 或 WebDAV）：

```text
my-luminaplay-rules/
├── index.json               # 自动生成的总索引清单（客户端启动时拉取）
├── plugins/
│   ├── sample_cms.json      # 单个 cms_json 类型规则
│   ├── sample_xpath.json    # 单个 xpath 类型规则
│   └── ...
└── scripts/
    └── build_index.py       # GitHub Actions 自动化脚本：扫描 plugins/*.json 重建 index.json
```

### 2.1 总索引清单 `index.json` 规范

```json
{
  "schemaVersion": 1,
  "updatedAt": "2026-12-10T10:00:00Z",
  "plugins": [
    {
      "id": "demo_cms_source",
      "name": "示例标准影视源",
      "version": "1.2.0",
      "apiLevel": 1,
      "engine": "cms_json",
      "categories": ["movie", "tv", "anime", "variety"],
      "author": "community",
      "description": "支持全品类标准 JSON 搜索与多线路解析",
      "file": "plugins/sample_cms.json",
      "sha256": ""
    }
  ]
}
```

### 2.2 启动自动增量更新流程

客户端当前引擎支持的最高版本常量为 `kCurrentPluginApiLevel = 1`：

1. **首次启动种子释放**：检查本地 `<AppData>/plugins/v2/plugins.json` 是否存在；不存在则从安装包只读目录 `assets/plugins/` 复制示例规则模板写入本地。
2. **拉取远程清单**：应用启动且开启「规则自动更新」时，依次遍历所有已启用的订阅仓库，请求 `mirrorPrefix + indexUrl`。
3. **版本比对与安全过滤**：
   * 若远程条目 `apiLevel > kCurrentPluginApiLevel`：标记为「需升级客户端」，**跳过不覆盖**。
   * 若本地已安装同 `id` 规则且 `SemVer(remote.version) > SemVer(local.version)`：拉取对应 `file` 完整 JSON，更新规则内容，**同时保留用户本地的 `enabled`（启用/禁用）与 `priority`（排序优先级）设置**。
   * 若本地未安装：展示在「规则仓库商店」供用户一键安装（不强行静默安装未知新源）。
4. **原子持久化**：所有变更先写入临时文件再替换 `plugins/v2/plugins.json`，防止异常退出损坏本地配置。

---

## 3. 单条插件规则 Schema 规范

### 3.1 公共头部字段

| 字段 | 类型 | 必填 | 说明 |
| :--- | :--- | :--- | :--- |
| `id` | `string` | 是 | 全局唯一插件 ID（仅限字母、数字、下划线、中划线） |
| `name` | `string` | 是 | 展示名称 |
| `version` | `string` | 是 | 语义化版本号（如 `1.0.0`） |
| `apiLevel` | `int` | 是 | 所需客户端最低插件引擎版本（当前为 `1`） |
| `engine` | `string` | 是 | 引擎类型：`js_rule` \| `tvbox_t4` \| `cms_json` \| `xpath` \| `alist_webdav` |
| `categories` | `string[]` | 是 | 覆盖品类：`movie`, `tv`, `anime`, `variety` |
| `baseUrl` | `string` | 是 | 站点或服务基础地址 |
| `headers` | `map` | 否 | 请求抓取时默认附加的 HTTP Headers |
| `playHeaders` | `map` | 否 | 透传给 `media_kit` 播放器的 HTTP Headers（如 `Referer`、`User-Agent`） |
| `enabled` | `bool` | 否 | 本地状态字段（默认 `true`） |
| `priority` | `int` | 否 | 展示与匹配优先级，数值越小越靠前（默认 `100`） |

---

### 3.2 引擎类型一：`cms_json`（标准影视采集 JSON 接口）

适配标准苹果 CMS v10 JSON 接口规范（`?ac=detail&wd={keyword}`），响应体包含 `list` 数组，每项含 `vod_id`、`vod_name`、`vod_pic`、`vod_play_from`（多线路以 `$$$` 分隔）、`vod_play_url`（线路以 `$$$` 分隔，集数以 `#` 分隔，单集为 `集名$播放地址`）。

```json
{
  "id": "example_cms",
  "name": "示例 CMS 接口源",
  "version": "1.0.0",
  "apiLevel": 1,
  "engine": "cms_json",
  "categories": ["movie", "tv", "anime", "variety"],
  "baseUrl": "https://example.com/api.php/provide/vod/",
  "config": {
    "searchPath": "?ac=detail&wd=@keyword",
    "detailPath": "?ac=detail&ids=@id",
    "preferredRoutes": ["m3u8", "mp4"]
  },
  "playHeaders": {
    "User-Agent": "Mozilla/5.0"
  }
}
```

---

### 3.3 引擎类型二：`xpath`（Kazumi 风格网页规则）

适用于标准 HTML 网页，使用纯 Dart XPath 引擎提取搜索列表、多线路剧集与播放流地址：

```json
{
  "id": "example_xpath",
  "name": "示例 XPath 规则",
  "version": "1.0.0",
  "apiLevel": 1,
  "engine": "xpath",
  "categories": ["anime", "tv"],
  "baseUrl": "https://example.com",
  "config": {
    "searchUrl": "https://example.com/search?wd=@keyword",
    "searchMethod": "GET",
    "searchList": "//div[@class='video-card']",
    "searchTitle": ".//h3/text()",
    "searchLink": ".//a/@href",
    "searchPoster": ".//img/@src",
    "routeNames": "//ul[@class='route-tabs']/li/text()",
    "chapterRoads": "//div[@class='episode-list']",
    "chapterItems": ".//a",
    "chapterTitle": "./text()",
    "chapterLink": "./@href",
    "playUrlRegex": "(https?://[^\"'\\s]+\\.(?:m3u8|mp4)[^\"'\\s]*)"
  },
  "playHeaders": {
    "Referer": "https://example.com/"
  }
}
```

---

### 3.4 引擎类型三：`alist_webdav`（AList / OpenList / WebDAV 网盘兼容）

由「片库/网盘」挂载配置自动生成运行时 `MediaProvider`，与在线插件统一进入多源聚合调度：

* **协议支持**：
  * 标准 WebDAV `PROPFIND`（Depth: 1）递归或按层遍历目录，支持 HTTP Basic Auth。
  * AList / OpenList 开放接口（`/api/fs/list`、`/api/fs/get`、`/api/fs/search`），支持 Bearer Token 鉴权。
* **视频过滤**：自动识别 `.mp4`, `.mkv`, `.webm`, `.avi`, `.mov`, `.ts`, `.m3u8`, `.flv` 后缀文件。
* **智能文件名刮削**：内置 `MediaFilenameParser`，从类似 `三体.Three.Body.S01E05.2160p.WEB-DL.mkv` 或 `进击的巨人 第12集.mp4` 中提取：
  * 规范片名（供聚合详情页模糊匹配）
  * 季号 `season` 与集号 `episodeIndex`（供历史记录精准对齐）
  * 画质标签（如 `4K` / `1080P` / `HDR`）
* **无过期直链隐患**：历史记录只保存网盘相对路径 `filePath`（或 `fid`），每次续播实时向 WebDAV/AList 获取最新直链并注入鉴权 Header。

---

### 3.5 引擎类型四（自写首选）：`js_rule` — 星幕标准 JS 规则规范

如果你准备自己找站点并编写维护规则，**最推荐使用「星幕标准 JS 规则」**：
* **无需服务器**：由软件内置的 QuickJS-NG 0.14.0 在 Windows 和 Android 本地执行，双端行为 100% 一致。
* **极简直观**：只需写 **3 个普通异步函数**（`search`、`detail`、`play`），返回普通 JSON 对象/数组，不用背复杂的 XPath 轴或 DRPY 特殊分隔符。
* **上限极高**：简单网页用内置 CSS 选择器 `pdfa`/`pdfh`/`pd` 几行写完；JSON API / POST / Base64 / MD5 / 正则用原生 JS 直接处理；遇到动态加密播放页，直接返回 `{ url: 播放页URL, parse: 1 }` 即可交给内置无头 WebView 自动嗅探视频流。
* **导入极快**：保存为 `.js` 文件即可通过「插件 → `+`」粘贴导入，或上传到你自己的 GitHub 仓库通过「一键导入 GitHub 规则仓库」批量同步。

#### 1) 完整标准模板（直接复制修改）

```javascript
// 规则元信息（星幕导入时自动提取 name 与 host，必填）
const META = {
  name: '我的示例影视站',
  host: 'https://example.com',
};

const COMMON_HEADERS = {
  'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
  'Referer': META.host + '/',
};

/**
 * 1. 搜索接口（必填）
 * @param {string} keyword 用户输入的片名
 * @returns {Promise<Array<{id: string, title: string, poster?: string, remarks?: string, year?: string, routes?: Array}>>}
 */
async function search(keyword) {
  const url = META.host + '/search?wd=' + encodeURIComponent(keyword);
  const html = await request(url, { headers: COMMON_HEADERS });

  // 用 CSS 选择器提取搜索卡片列表（返回每个卡片的 HTML 字符串数组）
  const cards = pdfa(html, '.video-list .video-card');
  const results = [];

  for (const card of cards) {
    const title = pdfh(card, 'a.title&&Text');
    const detailUrl = pd(card, 'a.title&&href', META.host);
    if (!title || !detailUrl) continue;

    results.push({
      id: detailUrl, // 会原样传给 detail(id)
      title: title,
      poster: pd(card, 'img&&data-original||src', META.host),
      remarks: pdfh(card, '.badge&&Text'),
      year: pdfh(card, '.year&&Text'),
    });
  }
  return results;
}

/**
 * 2. 详情与选集接口（必填；若 search 已直接返回 routes 则可省略）
 * @param {string} id 来自 search 返回的 item.id
 * @returns {Promise<{routes: Array<{name: string, episodes: Array<{title: string, url: string}>}>}>}
 */
async function detail(id) {
  const html = await request(id, { headers: COMMON_HEADERS });

  // 提取线路名称列表 与 对应的选集容器列表
  const tabNodes = pdfa(html, '.play-tabs li');
  const listBoxes = pdfa(html, '.play-list-box');
  const routes = [];

  for (let i = 0; i < listBoxes.length; i++) {
    const routeName = tabNodes[i] ? pdfh(tabNodes[i], 'body&&Text') : ('线路' + (i + 1));
    const linkNodes = pdfa(listBoxes[i], 'a');
    const episodes = [];

    for (const link of linkNodes) {
      const epTitle = pdfh(link, 'a&&Text');
      const epUrl = pd(link, 'a&&href', META.host);
      if (!epUrl) continue;
      episodes.push({ title: epTitle || ('第' + (episodes.length + 1) + '集'), url: epUrl });
    }

    if (episodes.length > 0) {
      routes.push({ name: routeName, episodes: episodes });
    }
  }

  return { routes: routes };
}

/**
 * 3. 播放流解析接口（必填）
 * @param {string} flag 线路名（如 '线路1'）
 * @param {string} id   该集的 url（相对路径会自动按 host 补全为绝对地址）
 * @returns {Promise<{url: string, headers?: Record<string, string>, parse?: 0 | 1}>}
 */
async function play(flag, id) {
  // 情况 A：如果选集链接本身已是直链（.m3u8 / .mp4），直接返回
  if (/\.(m3u8|mp4|flv|mkv)(\?|$)/i.test(id)) {
    return { url: id, headers: COMMON_HEADERS, parse: 0 };
  }

  // 情况 B：先请求播放页 HTML，尝试用正则提取直链（速度最快）
  const html = await request(id, { headers: COMMON_HEADERS });
  const normalized = html.replace(/\\\//g, '/');
  const m = normalized.match(/https?:\/\/[^"'\s<>]+\.(?:m3u8|mp4)(?:[^"'\s<>]*)/i);
  if (m) {
    return { url: m[0], headers: COMMON_HEADERS, parse: 0 };
  }

  // 情况 C：网页由 JS 动态解密生成视频地址，直接交给星幕内置无头 WebView 自动嗅探
  return { url: id, headers: COMMON_HEADERS, parse: 1 };
}
```

#### 2) 全部内置宿主函数速查表（无需 `import`，直接调用）

| 函数 | 参数与返回值 | 用途说明 |
| :--- | :--- | :--- |
| `await request(url, opts?)` | `opts`: `{ method?: 'GET'\|'POST', headers?: {...}, body?: any }` → `string` | 发起真实 HTTP/HTTPS 请求（走 Dart `Dio`，支持自定义 Header、POST 表单/JSON） |
| `await post(url, opts?)` | 同 `request`，默认 `method: 'POST'` | POST 快捷方法 |
| `pdfa(html, selector)` | `string[]` | 按 CSS / `&&` 链式选择器提取匹配元素列表，返回各元素 `outerHtml` |
| `pdfh(html, selector)` | `string` | 提取单个文本/属性：`&&Text` 取纯文本、`&&Html` 取内部 HTML、`&&href` 取属性、`a--span&&Text` 排除子标签、`img&&data-original\|\|src` 属性备选回退、`:eq(0)`/`:eq(-1)`/`:lt(5)` 下标切片 |
| `pd(html, selector, baseUrl)` | `string` | 同 `pdfh`，并自动把相对路径或 `//cdn...` 补全为完整 `https://...` URL |
| `urljoin(baseUrl, relative)` | `string` | 手动拼接相对 URL |
| `base64Encode(str)` / `base64Decode(str)` | `string` | UTF-8 Base64 编解码 |
| `md5(str)` | `string` | 32 位小写十六进制 MD5 |

#### 3) 三类常见网站写法速查

1. **JSON API 型站点（最简单、最稳定）**：
   * 在浏览器 F12 → Network 里找到搜索接口返回 JSON，直接 `const data = JSON.parse(await request(url))`，映射成 `{ id, title, poster, remarks }`，完全不用写 HTML 选择器。
2. **标准 HTML 网页站点**：
   * 用上面的模板，把 `.video-card`、`a.title`、`.play-tabs li`、`.play-list-box` 换成浏览器 F12 看到的真实 CSS 类名即可。
3. **复杂加密播放页站点**：
   * `search` 和 `detail` 拿到播放页链接后，在 `play(flag, id)` 里直接 `return { url: id, headers: COMMON_HEADERS, parse: 1 }`，星幕会在后台自动拉起 Windows WebView2 / Android WebView 加载页面并拦截真实的 `.m3u8` / `.mp4` 流地址。

#### 4) 调试与托管建议

* **秒级调试**：把 `.js` 复制进星幕「插件 → `+`」导入后，点击规则右侧 **小虫子图标（实时自测规则）**，输入片名即可实时查看搜索耗时、命中片名、线路集数和最终解析出的视频流 URL（或具体 JS 行号报错）。
* **多设备同步**：在 GitHub 建一个你自己的仓库，把写好的多个 `.js` 文件丢进去；在 Windows 和 Android 端星幕里，点「插件 → 一键导入 GitHub 规则仓库」粘贴你的仓库链接，就能跨设备一键同步。

---

### 3.6 引擎类型五：`tvbox_t4`（TVBox `type=4` 远程 API）

用于接入符合标准 TVBox T4 协议的 HTTP JSON 远程服务：
* 搜索：`GET {baseUrl}?wd={keyword}&quick=false&pg=1(&ext=...)`
* 详情：`GET {baseUrl}?ac=detail&ids={vod_id}(&ext=...)`
* 播放：`GET {baseUrl}?play={rawUrl}&flag={flag}(&ext=...)`（响应 `{ url, parse, header }`，当 `parse=1` 时自动走无头 WebView 嗅探）。
