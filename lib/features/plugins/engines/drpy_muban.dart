/// 社区 DRPY2 公共模板库（覆盖道长 dr_py 仓库 80%+ 现成规则依赖的 `模板: 'mxpro' / '首图2' / ...`）
/// 注入到 QuickJS 沙箱后，允许 10 行短规则自动继承完整的分类、列表、详情与搜索选择器，
/// 并支持 `rule['模板修改']` 字符串热替换与字段深度合并。
class DrpyMubanRegistry {
  const DrpyMubanRegistry._();

  static const String jsMubanScript = r'''
var muban = {
  mxpro: {
    title: '',
    host: '',
    url: '/vodshow/fyclass--------fypage---.html',
    searchUrl: '/vodsearch/**----------fypage---.html',
    searchable: 2,
    quickSearch: 0,
    filterable: 0,
    headers: { 'User-Agent': MOBILE_UA },
    class_parse: '.navbar-items li:gt(1):lt(8);a&&Text;a&&href;.*/(.*?).html',
    play_parse: true,
    lazy: '',
    limit: 6,
    double: true,
    '推荐': '.tab-list.active;a.module-poster-item.module-item;.module-poster-item-title&&Text;.lazyload&&data-original||src;.module-item-note&&Text;a&&href',
    '一级': 'body a.module-poster-item.module-item;a&&title;.lazyload&&data-original||src;.module-item-note&&Text;a&&href',
    '二级': {
      title: 'h1&&Text;.module-info-tag&&Text',
      img: '.lazyload&&data-original||src',
      desc: '.module-info-item:eq(1)&&Text;.module-info-item:eq(2)&&Text;.module-info-item:eq(3)&&Text',
      content: '.module-info-introduction&&Text',
      tabs: '.module-tab-item',
      lists: '.module-play-list:eq(#id) a',
      tab_text: 'body&&Text',
      list_text: 'a&&Text',
      list_url: 'a&&href'
    },
    '搜索': 'body .module-item;.module-card-item-title&&Text;.lazyload&&data-original||src;.module-item-note&&Text;a&&href;.module-info-item-content&&Text'
  },
  mxone5: {
    title: '',
    host: '',
    url: '/show/fyclass--------fypage---.html',
    searchUrl: '/search/**----------fypage---.html',
    searchable: 2,
    quickSearch: 0,
    headers: { 'User-Agent': MOBILE_UA },
    class_parse: '.nav-menu-items&&li;a&&Text;a&&href;.*/(.*?).html',
    play_parse: true,
    lazy: '',
    limit: 6,
    double: true,
    '推荐': '.module-list;.module-items&&.module-item;a&&title;img&&data-src||data-original||src;.module-item-text&&Text;a&&href',
    '一级': '.module-items .module-item;a&&title;img&&data-src||data-original||src;.module-item-text&&Text;a&&href',
    '二级': {
      title: 'h1&&Text;.tag-link&&Text',
      img: '.module-item-pic&&img&&data-src||data-original||src',
      desc: '.video-info-items:eq(0)&&Text;.video-info-items:eq(1)&&Text;.video-info-items:eq(2)&&Text;.video-info-items:eq(3)&&Text',
      content: '.vod_content&&Text',
      tabs: '.module-tab-item',
      lists: '.module-player-list:eq(#id)&&.scroll-content&&a',
      tab_text: 'body&&Text',
      list_text: 'a&&Text',
      list_url: 'a&&href'
    },
    '搜索': '.module-items .module-search-item;a&&title;img&&data-src||data-original||src;.video-serial&&Text;a&&href'
  },
  '首图': {
    title: '',
    host: '',
    url: '/vodshow/fyclass--------fypage---/',
    searchUrl: '/vodsearch/**----------fypage---.html',
    searchable: 2,
    quickSearch: 0,
    headers: { 'User-Agent': MOBILE_UA },
    class_parse: '.myui-header__menu li.hidden-sm:gt(0):lt(6);a&&Text;a&&href;/(\\d+).html',
    play_parse: true,
    lazy: '',
    limit: 6,
    double: true,
    '推荐': 'ul.myui-vodlist.clearfix;li;a&&title;a&&data-original||src;.pic-text&&Text;a&&href',
    '一级': '.myui-vodlist li;a&&title;a&&data-original||src;.pic-text&&Text;a&&href',
    '二级': {
      title: '.myui-content__detail .title&&Text;.myui-content__detail p:eq(-2)&&Text',
      img: '.myui-content__thumb .lazyload&&data-original||src',
      desc: '.myui-content__detail p:eq(0)&&Text;.myui-content__detail p:eq(1)&&Text;.myui-content__detail p:eq(2)&&Text',
      content: '.content&&Text',
      tabs: '.nav-tabs:eq(0) li',
      lists: '.myui-content__list:eq(#id) li',
      tab_text: 'body&&Text',
      list_text: 'a&&Text',
      list_url: 'a&&href'
    },
    '搜索': '#searchList li;a&&title;.lazyload&&data-original||src;.text-muted&&Text;a&&href;.text-muted:eq(-1)&&Text'
  },
  '首图2': {
    title: '',
    host: '',
    url: '/list/fyclass-fypage.html',
    searchUrl: '/vodsearch/**----------fypage---.html',
    searchable: 2,
    quickSearch: 0,
    headers: { 'User-Agent': MOBILE_UA },
    class_parse: '.stui-header__menu li:gt(0):lt(7);a&&Text;a&&href;.*/(.*?).html',
    play_parse: true,
    lazy: '',
    limit: 6,
    double: true,
    '推荐': 'ul.stui-vodlist.clearfix;li;a&&title;.lazyload&&data-original||src;.pic-text&&Text;a&&href',
    '一级': '.stui-vodlist li;a&&title;a&&data-original||src;.pic-text&&Text;a&&href',
    '二级': {
      title: '.stui-content__detail .title&&Text;.stui-content__detail p:eq(-2)&&Text',
      img: '.stui-content__thumb .lazyload&&data-original||src',
      desc: '.stui-content__detail p:eq(0)&&Text;.stui-content__detail p:eq(1)&&Text;.stui-content__detail p:eq(2)&&Text',
      content: '.detail&&Text',
      tabs: '.stui-pannel__head h3',
      lists: '.stui-content__playlist:eq(#id) li',
      tab_text: 'body&&Text',
      list_text: 'a&&Text',
      list_url: 'a&&href'
    },
    '搜索': 'ul.stui-vodlist__media,ul.stui-vodlist,#searchList li;a&&title;.lazyload&&data-original||src;.text-muted&&Text;a&&href;.text-muted:eq(-1)&&Text'
  },
  '短视': {
    title: '',
    host: '',
    url: '/channel/fyclass-fypage.html',
    searchUrl: '/search.html?wd=**',
    searchable: 2,
    quickSearch: 0,
    headers: { 'User-Agent': MOBILE_UA },
    class_parse: '.menu_bottom&&ul&&li;a&&Text;a&&href;.*/(.*?).html',
    play_parse: true,
    lazy: '',
    limit: 6,
    double: true,
    '推荐': '.list_vod;li;a&&title;img&&data-original||src;.list_remarks&&Text;a&&href',
    '一级': '.list_vod li;a&&title;img&&data-original||src;.list_remarks&&Text;a&&href',
    '二级': {
      title: 'h2&&Text;.detail_list&&ul:eq(1)&&li&&a:eq(2)&&Text',
      img: '.vodlist_thumb&&data-original||src',
      desc: '.content_detail&&li:eq(1)&&Text;.content_detail&&li:eq(2)&&Text;.content_detail&&li:eq(3)&&Text',
      content: '.content_desc&&span&&Text',
      tabs: '.play_source_tab&&a',
      lists: '.content_playlist:eq(#id) li',
      tab_text: 'body&&Text',
      list_text: 'a&&Text',
      list_url: 'a&&href'
    },
    '搜索': '.searchlist_item;a&&title;.vodlist_thumb&&data-original||src;.pic_text&&Text;a&&href'
  },
  '短视2': {
    title: '',
    host: '',
    url: '/index.php/vod/show/id/fyclass/page/fypage.html',
    searchUrl: '/index.php/vod/search/page/fypage/wd/**.html',
    searchable: 2,
    quickSearch: 0,
    headers: { 'User-Agent': MOBILE_UA },
    class_parse: '.conch-nav&&ul&&li;a&&Text;a&&href;id/(\\d+).html',
    play_parse: true,
    lazy: '',
    limit: 6,
    double: true,
    '推荐': '.public-list-box;a&&title;img&&data-src||data-original||src;.public-list-prb&&Text;a&&href',
    '一级': '.public-list-box;a&&title;img&&data-src||data-original||src;.public-list-prb&&Text;a&&href',
    '二级': {
      title: '.slide-info-title&&Text;.slide-info:eq(3)--strong&&Text',
      img: '.detail-pic&&data-src||data-original||src',
      desc: '.fraction&&Text;.slide-info-remarks:eq(1)&&Text;.slide-info-remarks:eq(2)&&Text;.slide-info:eq(2)--strong&&Text;.slide-info:eq(1)--strong&&Text',
      content: '#height_limit&&Text',
      tabs: '.anthology-tab a',
      lists: '.anthology-list-play:eq(#id)&&li',
      tab_text: 'body&&Text',
      list_text: 'a&&Text',
      list_url: 'a&&href'
    },
    '搜索': '.public-list-box;.thumb-txt&&Text;img&&data-src||data-original||src;.public-list-prb&&Text;a&&href'
  },
  vfed: {
    title: '',
    host: '',
    url: '/index.php/vod/show/id/fyclass/page/fypage.html',
    searchUrl: '/index.php/vod/search/page/fypage/wd/**.html',
    searchable: 2,
    quickSearch: 0,
    headers: { 'User-Agent': MOBILE_UA },
    class_parse: '.fed-pops-navbar&&ul.fed-part-rows&&a;a&&Text;a&&href;.*/(.*?).html',
    play_parse: true,
    lazy: '',
    limit: 6,
    double: true,
    '推荐': 'ul.fed-list-info.fed-part-rows;li;a.fed-list-title&&Text;a&&data-original||src;.fed-list-remarks&&Text;a&&href',
    '一级': '.fed-list-info>li;a.fed-list-title&&Text;a&&data-original||src;.fed-list-remarks&&Text;a&&href',
    '二级': {
      title: 'h1.fed-part-eone&&Text;.fed-deta-content&&.fed-part-rows&&li&&Text',
      img: '.fed-list-info&&a&&data-original||src',
      desc: '.fed-deta-content&&.fed-part-rows&&li:eq(1)&&Text;.fed-deta-content&&.fed-part-rows&&li:eq(2)&&Text;.fed-deta-content&&.fed-part-rows&&li:eq(3)&&Text',
      content: '.fed-part-esan&&Text',
      tabs: '.fed-drop-boxs&&.fed-part-rows&&li',
      lists: '.fed-play-item:eq(#id)&&ul:eq(1)&&li',
      tab_text: 'body&&Text',
      list_text: 'a&&Text',
      list_url: 'a&&href'
    },
    '搜索': '.fed-deta-info;h1&&Text;.lazyload&&data-original||src;.fed-list-remarks&&Text;a&&href'
  },
  '海螺3': {
    title: '',
    host: '',
    url: '/v_type/fyclass-fypage.html',
    searchUrl: '/v_search/**----------fypage---.html',
    searchable: 2,
    quickSearch: 0,
    headers: { 'User-Agent': MOBILE_UA },
    class_parse: '.hl-nav li:gt(0);a&&Text;a&&href;.*/(.*?).html',
    play_parse: true,
    lazy: '',
    limit: 6,
    double: true,
    '推荐': '.hl-vod-list;li;a&&title;a&&data-original||src;.hl-pic-text&&Text;a&&href',
    '一级': '.hl-vod-list li;a&&title;a&&data-original||src;.hl-pic-text&&Text;a&&href',
    '二级': {
      title: '.hl-dc-title&&Text;.hl-col-xs-12&&em&&.hl-text-muted:eq(-2)&&Text',
      img: '.hl-lazy&&data-original||src',
      desc: '.hl-full-box&&ul li:eq(1)&&Text;.hl-full-box&&ul li:eq(2)&&Text;.hl-full-box&&ul li:eq(3)&&Text',
      content: '.hl-content-text&&Text',
      tabs: '.hl-tabs&&a',
      lists: '.hl-plays-list:eq(#id)&&li',
      tab_text: 'body&&Text',
      list_text: 'a&&Text',
      list_url: 'a&&href'
    },
    '搜索': '.hl-list-item;a&&title;a&&data-original||src;.hl-pic-text&&Text;a&&href'
  },
  '海螺2': {
    title: '',
    host: '',
    url: '/list/fyclass-fypage.html',
    searchUrl: '/search/**----------fypage---.html',
    searchable: 2,
    quickSearch: 0,
    headers: { 'User-Agent': MOBILE_UA },
    class_parse: '.hl-nav li:gt(0);a&&Text;a&&href;.*/(.*?).html',
    play_parse: true,
    lazy: '',
    limit: 6,
    double: true,
    '推荐': '.hl-vod-list;li;a&&title;a&&data-original||src;.hl-pic-text&&Text;a&&href',
    '一级': '.hl-vod-list li;a&&title;a&&data-original||src;.hl-pic-text&&Text;a&&href',
    '二级': {
      title: '.hl-dc-title&&Text',
      img: '.hl-lazy&&data-original||src',
      desc: '.hl-full-box&&ul li:eq(1)&&Text',
      content: '.hl-content-text&&Text',
      tabs: '.hl-tabs&&a',
      lists: '.hl-plays-list:eq(#id)&&li',
      tab_text: 'body&&Text',
      list_text: 'a&&Text',
      list_url: 'a&&href'
    },
    '搜索': '.hl-list-item;a&&title;a&&data-original||src;.hl-pic-text&&Text;a&&href'
  },
  '自动': {
    title: '',
    host: '',
    url: '/vodshow/fyclass--------fypage---.html',
    searchUrl: '/vodsearch/**----------fypage---.html',
    searchable: 2,
    quickSearch: 0,
    headers: { 'User-Agent': MOBILE_UA },
    class_parse: '.nav li;a&&Text;a&&href;.*/(.*?).html',
    play_parse: true,
    lazy: '',
    limit: 6,
    '一级': 'body a.module-poster-item,.stui-vodlist li,.myui-vodlist li,.hl-vod-list li,.public-list-box;a&&title||Text;img&&data-original||data-src||src;.module-item-note||.pic-text||.hl-pic-text&&Text;a&&href',
    '二级': {
      title: 'h1&&Text',
      img: 'img&&data-original||data-src||src',
      desc: '',
      content: '.module-info-introduction||.detail||.content&&Text',
      tabs: '.module-tab-item,.nav-tabs li,.stui-pannel__head h3,.hl-tabs a,.anthology-tab a',
      lists: '.module-play-list:eq(#id) a,.stui-content__playlist:eq(#id) li,.myui-content__list:eq(#id) li,.hl-plays-list:eq(#id) li,.anthology-list-play:eq(#id) li',
      tab_text: 'body&&Text',
      list_text: 'a&&Text',
      list_url: 'a&&href'
    },
    '搜索': 'body .module-item,#searchList li,.hl-list-item,.public-list-box;a&&title||Text;img&&data-original||data-src||src;.module-item-note||.text-muted||.hl-pic-text&&Text;a&&href'
  },
  '采集1': {
    title: '',
    host: '',
    homeTid: '',
    url: '/api.php/provide/vod/?ac=detail&t=fyclass&pg=fypage',
    searchUrl: '/api.php/provide/vod/?ac=detail&wd=**&pg=fypage',
    searchable: 2,
    quickSearch: 1,
    play_parse: false,
    '一级': 'json:list;vod_name;vod_pic;vod_remarks;vod_id',
    '二级': 'js:let j=JSON.parse(html);let v=(j.list&&j.list[0])||{};VOD=v;',
    '搜索': 'json:list;vod_name;vod_pic;vod_remarks;vod_id'
  },
  '采集1[zy]': {
    title: '',
    host: '',
    url: '/api.php/provide/vod/?ac=detail&t=fyclass&pg=fypage',
    searchUrl: '/api.php/provide/vod/?ac=detail&wd=**&pg=fypage',
    searchable: 2,
    quickSearch: 1,
    play_parse: false,
    '一级': 'json:list;vod_name;vod_pic;vod_remarks;vod_id',
    '二级': 'js:let j=JSON.parse(html);let v=(j.list&&j.list[0])||{};VOD=v;',
    '搜索': 'json:list;vod_name;vod_pic;vod_remarks;vod_id'
  },
  '默认': {
    title: '',
    host: '',
    searchable: 2,
    quickSearch: 0,
    headers: { 'User-Agent': MOBILE_UA },
    play_parse: true,
    lazy: ''
  }
};

function __lpMergeObjects(baseObj, overrideObj) {
  var out = {};
  var k;
  if (baseObj && typeof baseObj === 'object') {
    for (k in baseObj) {
      if (Object.prototype.hasOwnProperty.call(baseObj, k)) {
        out[k] = baseObj[k];
      }
    }
  }
  if (overrideObj && typeof overrideObj === 'object') {
    for (k in overrideObj) {
      if (Object.prototype.hasOwnProperty.call(overrideObj, k)) {
        var bv = out[k];
        var ov = overrideObj[k];
        if (
          bv && ov &&
          typeof bv === 'object' && !Array.isArray(bv) &&
          typeof ov === 'object' && !Array.isArray(ov)
        ) {
          out[k] = __lpMergeObjects(bv, ov);
        } else if (ov !== undefined) {
          out[k] = ov;
        }
      }
    }
  }
  return out;
}

function __lpApplyDrpyMuban(rawRule) {
  if (!rawRule || typeof rawRule !== 'object') return rawRule;
  var tplName = rawRule['模板'] || rawRule.muban || '';
  if (!tplName || typeof tplName !== 'string') return rawRule;
  var baseTpl = muban[tplName];
  if (!baseTpl) return rawRule;

  // 支持社区常见的 `模板修改: '旧串;新串'` 规则热改
  var tplCopy = JSON.parse(JSON.stringify(baseTpl));
  var modStr = rawRule['模板修改'];
  if (typeof modStr === 'string' && modStr.indexOf(';') > 0) {
    var parts = modStr.split(';');
    var fromStr = parts[0];
    var toStr = parts.slice(1).join(';');
    if (fromStr) {
      try {
        tplCopy = JSON.parse(JSON.stringify(tplCopy).split(fromStr).join(toStr));
      } catch (e) {}
    }
  }
  return __lpMergeObjects(tplCopy, rawRule);
}
''';
}
