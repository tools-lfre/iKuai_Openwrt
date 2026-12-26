'use strict';
'require baseclass';

/* Shared FanchmWrt-style application analysis widgets.
 * Used by both the iKuai 4.0 home dashboard and the "应用与上网行为" view,
 * so ranking bars, donut and device table stay identical across pages.
 */

var PALETTE = ['#3167d5', '#2dbf88', '#7c5cff', '#f59e0b', '#e5484d', '#06b6d4', '#ec4899', '#84cc16', '#f97316', '#6366f1'];

/* Resolve the real color favicon of every visited domain (same as browser tabs).
 * Uses China-reachable icon API (no overseas favicon.im dependency), rejects
 * its fixed default globe icon by byte fingerprint, races API against the brand
 * site favicon.ico, and caches Blob URLs so the 3-second dashboard refresh
 * never repeats network requests. */
var FAVICON_CACHE = {};
var FAVICON_WAIT = {};
var FAVICON_CN_API = 'https://api.xinac.net/icon/?url=';
/* Default globe icons returned for unknown hosts: byte length -> FNV-1a 32-bit hex. */
var FAVICON_DEFAULT = { 5543: '618fae84', 627: '965a280e' };
/* Retry failed hosts after a short cooldown instead of caching failure forever. */
var FAVICON_FAIL_TTL = 10000;

function favicon_host(value) {
	var m = String(value || '').trim().toLowerCase()
		.match(/^([a-z0-9-]+(?:\.[a-z0-9-]+)+)(?::\d+)?(?:\/|$)/);
	return m ? m[1] : '';
}

var FAVICON_ACTIVE = 0;
var FAVICON_PENDING = [];
var FAVICON_MAX = 24;

function favicon_pump() {
	while (FAVICON_ACTIVE < FAVICON_MAX && FAVICON_PENDING.length) {
		var job = FAVICON_PENDING.shift();
		FAVICON_ACTIVE++;
		job(function() {
			FAVICON_ACTIVE--;
			favicon_pump();
		});
	}
}

/* Known hosts whose API subdomain has no favicon of its own. */
var FAVICON_OVERRIDE = {
	'www.baidu.com': 'https://www.baidu.com/favicon.ico',
	'www.qq.com': 'https://www.qq.com/favicon.ico',
	'www.taobao.com': 'https://www.taobao.com/favicon.ico',
	'www.google.com': 'https://api.xinac.net/icon/?url=google.com',
	'www.tiktok.com': 'https://api.xinac.net/icon/?url=tiktok.com',
	'www.facebook.com': 'https://api.xinac.net/icon/?url=facebook.com',
	'api.openai.com': 'https://api.xinac.net/icon/?url=openai.com',
	'api.telegram.org': 'https://api.xinac.net/icon/?url=telegram.org',
	'mmbiz.qpic.cn': FAVICON_CN_API + 'weixin.qq.com',
	'gimg.wechatpay.cn': FAVICON_CN_API + 'weixin.qq.com'
};

/* Recognized apps often report CDN/telemetry subdomains instead of their brand site.
 * Resolve their real, live favicon from the canonical brand host (no offline icons). */
var FAVICON_APP_HOST = {
	1001: 'https://im.qq.com/favicon.ico',
	1002: FAVICON_CN_API + 'weixin.qq.com',
	3001: FAVICON_CN_API + 'douyin.com',
	3003: 'https://v.qq.com/favicon.ico',
	4002: 'https://www.jd.com/favicon.ico',
	7020: FAVICON_CN_API + 'microsoft.com'
};

/* Recognized Chinese app names whose entries carry no numeric app_id. */
var FAVICON_APP_NAME = {
	'微信': FAVICON_CN_API + 'weixin.qq.com',
	'QQ': 'https://im.qq.com/favicon.ico',
	'抖音': FAVICON_CN_API + 'douyin.com',
	'抖音视频': FAVICON_CN_API + 'douyin.com',
	'腾讯视频': 'https://v.qq.com/favicon.ico',
	'京东': 'https://www.jd.com/favicon.ico',
	'百度': 'https://www.baidu.com/favicon.ico',
	'淘宝': 'https://www.taobao.com/favicon.ico',
	'支付宝': FAVICON_CN_API + 'alipay.com',
	'哔哩哔哩': FAVICON_CN_API + 'bilibili.com',
	'小红书': FAVICON_CN_API + 'xiaohongshu.com',
	'快手': FAVICON_CN_API + 'kuaishou.com',
	'微博': FAVICON_CN_API + 'weibo.com',
	'网易云音乐': FAVICON_CN_API + 'music.163.com',
	'windows更新': FAVICON_CN_API + 'microsoft.com'
};

/* CDN/telemetry registrable domains whose infrastructure belongs to a brand site.
 * Without this map, subdomains such as pull-p1.wxlivecdn.com (WeChat Channels
 * live stream) resolve to their own default globe icon and appear blank. */
var FAVICON_BRAND_ROOT = {
	/* WeChat / Tencent ecosystem */
	'gtimg.cn': 'qq.com',
	'qpic.cn': 'qq.com',
	'tencent.com': 'qq.com',
	'tencentcloud.com': 'qq.com',
	'myqcloud.com': 'qq.com',
	'wechat.com': 'weixin.qq.com',
	'wechatpay.cn': 'weixin.qq.com',
	'wxlivecdn.com': 'weixin.qq.com',
	'wxalivepush.com': 'weixin.qq.com',
	'qlogo.cn': 'qq.com',
	/* Apple */
	'icloud.com': 'apple.com',
	'itunes.com': 'apple.com',
	'mzstatic.com': 'apple.com',
	'apple-cloudkit.com': 'apple.com',
	/* Microsoft */
	'windowsupdate.com': 'microsoft.com',
	'office.com': 'microsoft.com',
	'office.net': 'microsoft.com',
	'live.com': 'microsoft.com',
	'outlook.com': 'microsoft.com',
	'skype.com': 'microsoft.com',
	'msn.com': 'microsoft.com',
	'bing.com': 'microsoft.com',
	'microsoftonline.com': 'microsoft.com',
	'azure.com': 'microsoft.com',
	/* ByteDance */
	'bytedance.com': 'douyin.com',
	'bytedanceapi.com': 'douyin.com',
	'byteoversea.com': 'douyin.com',
	'toutiao.com': 'douyin.com',
	'feishu.cn': 'douyin.com',
	'larksuite.com': 'douyin.com',
	/* Alibaba / Baidu / JD / Google / certificates */
	'alicdn.com': 'taobao.com',
	'aliyun.com': 'taobao.com',
	'baidustatic.com': 'baidu.com',
	'360buy.com': 'jd.com',
	'pki.goog': 'google.com',
	'gstatic.com': 'google.com',
	'googleapis.com': 'google.com',
	'googleusercontent.com': 'google.com',
	'lencr.org': 'letsencrypt.org'
};

function favicon_root(host) {
	var parts = host.split('.');
	if (parts.length <= 2)
		return host;
	var last2 = parts.slice(-2).join('.');
	if (/^(com|net|org|gov|edu)\.cn$/.test(last2) && parts.length >= 3)
		return parts.slice(-3).join('.');
	return last2;
}

function favicon_is_api(url) {
	return url.indexOf(FAVICON_CN_API) === 0;
}

function favicon_urls(host) {
	if (/^https?:\/\//.test(host))
		return [host];
	if (FAVICON_OVERRIDE[host])
		return [FAVICON_OVERRIDE[host]];
	var root = favicon_root(host);
	var brand = FAVICON_BRAND_ROOT[root] || root;
	var out = [];
	/* Brand/root domain first: CDN/API subdomains rarely have their own icon. */
	if (brand != host)
		out.push(FAVICON_CN_API + brand);
	out.push(FAVICON_CN_API + host);
	out.push('https://' + brand + '/favicon.ico');
	if (root != brand)
		out.push('https://' + root + '/favicon.ico');
	if (host != root)
		out.push('https://' + host + '/favicon.ico');
	return out;
}

function favicon_fnv(buf) {
	var h = 0x811c9dc5;
	for (var i = 0; i < buf.length; i++)
		h = Math.imul(h ^ buf[i], 0x01000193) >>> 0;
	return ('00000000' + h.toString(16)).slice(-8);
}

function favicon_blob(buf, type, cb) {
	if (FAVICON_DEFAULT[buf.length] === favicon_fnv(buf)) {
		cb(null);
		return;
	}
	var blobUrl = URL.createObjectURL(new Blob([buf], { type: type || 'image/png' }));
	var img = new Image();
	img.onload = function() {
		var w = img.naturalWidth || 0, h = img.naturalHeight || 0;
		var svg = (type || '').indexOf('svg') >= 0;
		var ok = w >= 16 && h >= 16 && w <= 256 && h <= 256
			&& (svg || Math.abs(w - h) <= 4);
		if (ok) cb(blobUrl);
		else { URL.revokeObjectURL(blobUrl); cb(null); }
	};
	img.onerror = function() { URL.revokeObjectURL(blobUrl); cb(null); };
	img.src = blobUrl;
}

function resolve_favicon(host, cb) {
	if (!host) {
		cb(null);
		return;
	}
	var hit = FAVICON_CACHE[host];
	if (hit && (hit.url || (Date.now() - (hit.at || 0) < FAVICON_FAIL_TTL))) {
		cb(hit.url || null);
		return;
	}
	if (FAVICON_WAIT[host]) {
		FAVICON_WAIT[host].push(cb);
		return;
	}
	FAVICON_WAIT[host] = [cb];
	FAVICON_PENDING.push(function(release) {
		var urls = favicon_urls(host), idx = 0, defaultHit = false, doneFlag = false, first = true;
		function done(url) {
			if (doneFlag) return;
			doneFlag = true;
			FAVICON_CACHE[host] = url ? { url: url } : { fail: true, at: Date.now() };
			var waiting = FAVICON_WAIT[host] || [];
			delete FAVICON_WAIT[host];
			for (var j = 0; j < waiting.length; j++)
				waiting[j](url);
			release();
		}
		function try_one(url, cb) {
			var settled = false;
			var timer = setTimeout(function() { finish(false); }, 900);
			function finish(ok, result) {
				if (settled) return;
				settled = true;
				clearTimeout(timer);
				cb(ok, result);
			}
			if (favicon_is_api(url) && typeof fetch === 'function') {
				fetch(url, { mode: 'cors' }).then(function(resp) {
					if (!resp.ok) throw new Error('http ' + resp.status);
					var ctype = resp.headers.get('content-type') || '';
					return resp.arrayBuffer().then(function(buf) {
						return { buf: new Uint8Array(buf), type: ctype };
					});
				}).then(function(res) {
					if (settled) return;
					favicon_blob(res.buf, res.type, function(blobUrl) {
						if (!blobUrl) defaultHit = true;
						finish(!!blobUrl, blobUrl);
					});
				}).catch(function() { finish(false); });
				return;
			}
			var img = new Image();
			img.onload = function() {
				var w = img.naturalWidth || 0, h = img.naturalHeight || 0;
				img.onload = img.onerror = null;
				finish(w >= 16 && h >= 16 && w <= 256 && h <= 256 && Math.abs(w - h) <= 2);
			};
			img.onerror = function() { finish(false); };
			img.referrerPolicy = 'no-referrer';
			img.src = url;
		}
		/* Fast path: one API request; race fallbacks only when it fails,
		 * times out or returns a default globe, so normal loads stay light. */
		function race(batch) {
			if (!batch.length) { done(null); return; }
			var left = batch.length, found = false;
			for (var i = 0; i < batch.length; i++) {
				(function(u) {
					try_one(u, function(ok, result) {
						if (doneFlag || found) return;
						if (ok) { found = true; done(result || u); return; }
						if (--left <= 0) advance();
					});
				})(batch[i]);
			}
		}
		function advance() {
			while (idx < urls.length && defaultHit && favicon_is_api(urls[idx]))
				idx++;
			if (idx >= urls.length) { done(null); return; }
			var batch = [urls[idx++]];
			if (!first && idx < urls.length) batch.push(urls[idx++]);
			first = false;
			race(batch);
		}
		advance();
	});
	favicon_pump();
}

function fmt_bytes(n) {
	n = Number(n) || 0;
	if (n < 1024) return n + ' B';
	if (n < 1048576) return (n / 1024).toFixed(1) + ' KB';
	if (n < 1073741824) return (n / 1048576).toFixed(1) + ' MB';
	return (n / 1073741824).toFixed(2) + ' GB';
}

function svg_el(tag, attrs) {
	var el = document.createElementNS('http://www.w3.org/2000/svg', tag);
	for (var k in attrs)
		el.setAttribute(k, String(attrs[k]));
	return el;
}

function card(title, body, extra) {
	var head = E('div', { 'class': 'fcm-card-title' }, [E('span', {}, [title])]);
	if (extra) head.appendChild(extra);
	return E('div', { 'class': 'fcm-card' }, [head, body]);
}

function app_row(apps) {
	if (!apps || !apps.length)
		return E('div', { 'class': 'fcm-empty' }, ['暂无应用访问记录。开启 dnsmasq 查询日志或安装 OAF 增强特征库后即可在此显示终端正在访问的应用。']);
	var row = E('div', { 'class': 'fcm-apps' });
	/* Desktop: two aligned rows flowing left-to-right; mobile CSS forces 5 per row */
	row.style.setProperty('--desktop-cols', String(Math.max(1, Math.ceil(apps.length / 2))));
	for (var i = 0; i < apps.length; i++) {
		var a = apps[i];
		var icon = E('div', { 'class': 'fcm-app-icon' });
		row.appendChild(E('div', { 'class': 'fcm-app-item', title: a.app + (a.class ? ' · ' + a.class : '') + ' (' + a.count + ')' }, [
			icon,
			E('div', { 'class': 'fcm-app-name' }, [a.app])
		]));
		/* Mount before resolving: cached URLs answer synchronously and would be
		 * dropped by the !el.parentNode guard if called before appendChild. */
		var fhost = FAVICON_APP_HOST[+a.app_id] || favicon_host(a.domain || a.url || a.app) || FAVICON_APP_NAME[a.app];
		if (fhost) {
			(function(el, label) {
				resolve_favicon(fhost, function(url) {
					if (!url || !el.parentNode)
						return;
					el.className = 'fcm-app-icon fcm-app-logo fcm-app-favicon';
					el.style.background = '';
					el.textContent = '';
					var img = document.createElement('img');
					img.src = url;
					img.alt = label;
					img.referrerPolicy = 'no-referrer';
					el.appendChild(img);
				});
			})(icon, a.app || fhost);
		}
	}
	return row;
}

function donut(classes) {
	if (!classes || !classes.length)
		return E('div', { 'class': 'fcm-empty' }, ['暂无分类时长数据']);
	var total = 0;
	for (var i = 0; i < classes.length; i++) total += Number(classes[i].count) || 0;
	if (!total) total = 1;
	var r = 54, c = 2 * Math.PI * r, acc = 0;
	var svg = svg_el('svg', { 'class': 'fcm-donut', viewBox: '0 0 150 150' });
	svg.appendChild(svg_el('circle', { cx: 75, cy: 75, r: r, stroke: 'var(--fcm-border)' }));
	var sectors = [], rows = [];
	for (var j = 0; j < classes.length; j++) {
		var frac = (Number(classes[j].count) || 0) / total;
		var len = c * frac;
		var sector = svg_el('circle', {
			cx: 75, cy: 75, r: r, stroke: PALETTE[j % PALETTE.length],
			'class': 'fcm-donut-sector',
			'data-cat': j,
			'data-tip': String(classes[j].name) + ' ' + (Number(classes[j].count) || 0) + ' (' + Math.round(frac * 100) + '%)',
			'stroke-dasharray': len.toFixed(1) + ' ' + (c - len).toFixed(1),
			'stroke-dashoffset': (-acc).toFixed(1)
		});
		svg.appendChild(sector);
		sectors.push(sector);
		acc += len;
	}
	var labels = E('div', { 'class': 'fcm-donut-labels' });
	for (var k = 0; k < classes.length; k++) {
		var row = E('div', { 'class': 'fcm-donut-label', 'data-cat': k }, [
			E('i', { style: 'background:' + PALETTE[k % PALETTE.length] }),
			E('span', {}, [classes[k].name]),
			E('b', {}, [classes[k].count])
		]);
		labels.appendChild(row);
		rows.push(row);
	}
	var tip = E('div', { 'class': 'fcm-donut-tip' });
	var wrap = E('div', { 'class': 'fcm-donut-wrap' }, [svg, labels, tip]);
	var active = -1;
	function showTip(text, x, y) {
		tip.textContent = text;
		tip.className = 'fcm-donut-tip show';
		var box = wrap.getBoundingClientRect();
		tip.style.left = Math.max(4, Math.min(x - box.left + 12, box.width - 130)) + 'px';
		tip.style.top = Math.max(4, y - box.top - 30) + 'px';
	}
	function hideTip() { tip.className = 'fcm-donut-tip'; }
	function select(idx, x, y) {
		active = (active === idx) ? -1 : idx;
		svg.setAttribute('class', 'fcm-donut' + (active >= 0 ? ' has-active' : ''));
		for (var i = 0; i < sectors.length; i++) {
			sectors[i].classList.toggle('is-active', i === active);
			rows[i].classList.toggle('is-active', i === active);
		}
		if (active >= 0) showTip(sectors[active].getAttribute('data-tip'), x, y);
		else hideTip();
	}
	wrap.addEventListener('mousemove', function(ev) {
		var t = ev.target;
		var txt = t && t.getAttribute ? t.getAttribute('data-tip') : '';
		if (!txt) { if (active < 0) hideTip(); return; }
		if (active < 0) showTip(txt, ev.clientX, ev.clientY);
	});
	wrap.addEventListener('mouseleave', function() { if (active < 0) hideTip(); });
	wrap.addEventListener('click', function(ev) {
		var hit = ev.target && ev.target.closest ? ev.target.closest('[data-cat]') : null;
		if (!hit || !wrap.contains(hit)) {
			if (active >= 0) select(-1, 0, 0);
			return;
		}
		var rct = hit.getBoundingClientRect();
		select(Number(hit.getAttribute('data-cat')),
			ev.clientX || rct.left + rct.width / 2, ev.clientY || rct.top);
	});
	return wrap;
}

function user_top(rows) {
	if (!rows || !rows.length)
		return E('div', { 'class': 'fcm-empty' }, ['暂无终端流量数据']);
	var max = 1;
	for (var i = 0; i < rows.length; i++)
		max = Math.max(max, Number(rows[i].total_bytes) || 0);
	var box = E('div', {});
	for (var j = 0; j < rows.length; j++) {
		var r = rows[j];
		var up = Number(r.up_bytes) || 0, down = Number(r.down_bytes) || 0;
		var scale = function(w) { return Math.max(0, Math.round((Number(w) || 0) * 100 / max)); };
		box.appendChild(E('div', { 'class': 'fcm-top-row' }, [
			E('div', { 'class': 'fcm-top-rank' }, [String(j + 1)]),
			E('div', {}, [
				E('div', { 'class': 'fcm-top-name' }, [
					E('span', { title: r.name + ' · ' + r.ip }, [r.name + ' (' + fmt_bytes(up + down) + ')']),
					E('em', {}, [r.url || r.app || ''])
				]),
				E('div', { 'class': 'fcm-top-track' }, [
					E('i', { 'class': 'up', style: 'width:' + scale(up) + '%' }),
					E('i', { 'class': 'down', style: 'width:' + scale(down) + '%' })
				])
			])
		]));
	}
	return box;
}

function table_card(rows, opts) {
	opts = opts || {};
	var list = (rows || []).slice(0, opts.limit || 8);
	var cols = ['设备', 'IP', '上行量', '下载量', '连接数', '最近APP', '最近URL'];
	var t = E('table', { 'class': 'fcm-table' });
	var thead = E('thead', {}), tr = E('tr', {});
	for (var i = 0; i < cols.length; i++) tr.appendChild(E('th', {}, [cols[i]]));
	thead.appendChild(tr); t.appendChild(thead);
	var tbody = E('tbody', {});
	for (var j = 0; j < list.length; j++) {
		var r = list[j], line = E('tr', {});
		var cells = [
			E('span', { title: r.name + ' · ' + r.mac }, [r.name]),
			r.ip, fmt_bytes(r.up_bytes), fmt_bytes(r.down_bytes), String(r.conns || 0),
			r.app || '--',
			r.url ? E('span', { 'class': 'fcm-url-link', title: r.url }, [r.url]) : '--'
		];
		for (var k = 0; k < cells.length; k++) {
			var txt = typeof cells[k] == 'string' ? cells[k] : '';
			line.appendChild(E('td', { title: txt }, [cells[k]]));
		}
		tbody.appendChild(line);
	}
	t.appendChild(tbody);
	return E('div', { 'class': 'fcm-card', style: 'overflow-x:auto' }, [
		E('div', { 'class': 'fcm-card-title' }, [
			E('span', {}, [opts.title || '设备流量 Top8']),
			E('div', { 'class': 'fcm-card-extra' }, [
				E('small', {}, ['按今日流量排序']),
				opts.extra || ''
			])
		]),
		t
	]);
}

/* Copy text on HTTP router pages where navigator.clipboard is often unavailable. */
function copy_text(text) {
	text = String(text || '').trim();
	if (!text)
		return;
	var old = document.querySelector('.ikuai-copy-tip');
	if (old && old.parentNode)
		old.parentNode.removeChild(old);
	var tip = document.createElement('div');
	tip.className = 'ikuai-copy-tip';
	tip.textContent = '已复制 ' + text;
	document.body.appendChild(tip);
	setTimeout(function() {
		if (tip.parentNode)
			tip.parentNode.removeChild(tip);
	}, 1400);
	var ok = false;
	try {
		var ta = document.createElement('textarea');
		ta.value = text;
		ta.setAttribute('readonly', '');
		ta.style.cssText = 'position:fixed;left:-9999px;top:0;opacity:0';
		document.body.appendChild(ta);
		ta.focus();
		ta.select();
		if (ta.setSelectionRange)
			ta.setSelectionRange(0, text.length);
		ok = document.execCommand('copy');
		document.body.removeChild(ta);
	} catch (e) {}
	if (!ok && navigator.clipboard && navigator.clipboard.writeText) {
		try {
			navigator.clipboard.writeText(text).catch(function() {
				tip.textContent = '复制失败，请长按选择';
			});
		} catch (e) {
			tip.textContent = '复制失败，请长按选择';
		}
	}
	else if (!ok) {
		tip.textContent = '复制失败，请长按选择';
	}
}

function frequent_card(domains, apps, clients, extra) {
	var list = (domains && domains.length) ? domains : (apps || []).map(function(a) {
		return { domain: a.app, app: a.app, class: a.class, count: a.count, mac: '' };
	});
	var names = {};
	for (var i = 0; i < (clients || []).length; i++)
		names[clients[i].mac] = clients[i].name;
	var max = 1;
	for (var j = 0; j < list.length; j++)
		max = Math.max(max, Number(list[j].count) || 0);
	var box = E('div', { 'class': 'fcm-freq-list' });
	if (!list.length) {
		box.appendChild(E('div', { 'class': 'fcm-empty' }, ['暂无频繁访问记录；终端通过路由器 DNS 上网后会自动统计域名频次']));
	} else {
		for (var k = 0; k < list.length; k++) {
			var r = list[k];
			var cnt = Number(r.count) || 1;
			var who = r.client || (r.mac ? (names[r.mac] || r.mac) : '');
			box.appendChild(E('div', {
				'class': 'fcm-freq-row',
				title: r.domain + (r.app ? ' · ' + r.app : '') + (r.class ? ' · ' + r.class : '') + (who ? ' · ' + who : '') + ' · ' + cnt + ' 次'
			}, [
				E('i', { 'class': 'fcm-freq-bar', style: 'width:' + Math.max(4, Math.round(cnt * 100 / max)) + '%' }),
				E('span', { 'class': 'fcm-freq-rank' }, [String(k + 1)]),
				E('span', { 'class': 'fcm-freq-domain fcm-copy-text', title: r.domain + ' · 点击复制', click: (function(domain) { return function() { copy_text(domain); }; })(r.domain) }, [r.domain]),
				r.app ? E('span', { 'class': 'fcm-freq-app' }, [r.app]) : '',
				E('span', { 'class': 'fcm-freq-client' }, [who]),
				E('b', { 'class': 'fcm-freq-count' }, [cnt + ' 次'])
			]));
		}
	}
	return card('频繁访问域名 / 应用 排名', box, E('div', { 'class': 'fcm-card-extra' }, [
		E('small', {}, ['按访问次数排序']), extra || ''
	]));
}

function frequent_apps_card(apps, extra) {
	var list = (apps || []).filter(function(a) { return !!a.app; });
	var max = 1;
	for (var i = 0; i < list.length; i++)
		max = Math.max(max, Number(list[i].count) || 0);
	var box = E('div', { 'class': 'fcm-appfreq-list' });
	if (!list.length) {
		box.appendChild(E('div', { 'class': 'fcm-empty' }, ['暂无应用频次统计']));
	} else {
		for (var j = 0; j < list.length; j++) {
			var r = list[j];
			var cnt = Number(r.count) || 1;
			box.appendChild(E('div', { 'class': 'fcm-appfreq-row' }, [
				E('span', { 'class': 'fcm-appfreq-rank' }, [String(j + 1)]),
				E('span', { 'class': 'fcm-appfreq-name fcm-copy-text', title: r.app + (r.class ? ' · ' + r.class : '') + ' · 点击复制', click: (function(app) { return function() { copy_text(app); }; })(r.app) }, [r.app]),
				E('div', { 'class': 'fcm-appfreq-track' }, [
					E('i', { style: 'width:' + Math.max(4, Math.round(cnt * 100 / max)) + '%' })
				]),
				E('b', {}, [cnt + ' 次'])
			]));
		}
	}
	return card('频繁访问应用 排名', box, E('div', { 'class': 'fcm-card-extra' }, [
		E('small', {}, ['按识别次数排序']), extra || ''
	]));
}

return baseclass.extend({
	__init__: function() {},

	fmt_bytes: fmt_bytes,
	copy_text: copy_text,
	resolve_favicon: resolve_favicon,
	card: card,
	app_row: app_row,
	donut: donut,
	user_top: user_top,
	table_card: table_card,
	frequent_card: frequent_card,
	frequent_apps_card: frequent_apps_card
});
