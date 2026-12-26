'use strict';
'require view';
'require rpc';
'require ui';
'require poll';

var CSS_VERSION = '20270103-0251';
var URL_APPFILTER = 'admin/network/maofan_appfilter';
var URL_CLIENTS = 'admin/network/wireless';
var URL_SSH = 'admin/system/admin/dropbear';

function ensureCss() {
	var root = typeof L.resource === 'function' ? '' : ((L.resource || '/luci-static/resources') + '/');
	var list = ['maofan/ikuai.css', 'maofan/appfilter.css'];
	for (var i = 0; i < list.length; i++) {
		var href = (typeof L.resource === 'function' ? L.resource(list[i]) : root + list[i]) + '?v=' + CSS_VERSION;
		if (document.querySelector('link[rel="stylesheet"][href="' + href + '"]'))
			continue;
		document.head.appendChild(E('link', { 'rel': 'stylesheet', 'href': href }));
	}
}

var callDashboard = rpc.declare({
	object: 'maofan-appfilter',
	method: 'dashboard',
	expect: {}
});

var callNatTest = rpc.declare({
	object: 'maofan-appfilter',
	method: 'nat_test',
	expect: {}
});

var callEgressRefresh = rpc.declare({
	object: 'maofan-appfilter',
	method: 'egress_refresh',
	expect: {}
});

var callNetProbe = rpc.declare({
	object: 'maofan-appfilter',
	method: 'net_probe',
	expect: {}
});

var W = null;
var state = { data: {}, container: null, range: '24h', sysRange: '30m', natTesting: false, egressBusy: false, lastEgressAt: 0, egressRetry: 0, probeBusy: false, lastProbeAt: 0, last_update: '' };

function now_hms() {
	return new Date().toTimeString().slice(0, 8);
}

function fmt_bytes(n) {
	n = Number(n) || 0;
	if (n < 1024) return n + ' B';
	if (n < 1048576) return (n / 1024).toFixed(1) + ' KB';
	if (n < 1073741824) return (n / 1048576).toFixed(1) + ' MB';
	return (n / 1073741824).toFixed(2) + ' GB';
}

function fmt_rate(n) {
	n = Number(n) || 0;
	if (n < 1024) return n + ' B/s';
	if (n < 1048576) return (n / 1024).toFixed(1) + ' KB/s';
	return (n / 1048576).toFixed(2) + ' MB/s';
}

function fmt_pct(n) {
	return (Math.round((Number(n) || 0) * 10) / 10) + '%';
}

function fmt_ago(epoch) {
	if (!epoch) return '';
	var sec = Math.max(0, Math.floor(Date.now() / 1000) - Number(epoch));
	if (sec < 60) return '刚刚';
	if (sec < 3600) return Math.floor(sec / 60) + '分钟前';
	if (sec < 86400) return Math.floor(sec / 3600) + '小时前';
	return Math.floor(sec / 86400) + '天前';
}

function nat_device_label(dev, fallback) {
	var s = String(dev || fallback || '').toUpperCase();
	if (!s) return 'WAN';
	if (s == 'BR-LAN' || s == 'LAN') return 'LAN';
	return s;
}

function svg_el(tag, attrs, kids) {
	var el = document.createElementNS('http://www.w3.org/2000/svg', tag);
	for (var k in attrs)
		el.setAttribute(k, String(attrs[k]));
	if (kids) {
		for (var i = 0; i < kids.length; i++)
			el.appendChild(document.createTextNode(String(kids[i])));
	}
	return el;
}

function card(title, body, extra, cls) {
	var head = E('div', { 'class': 'ikuai-card-head' }, [E('span', { 'class': 'ikuai-card-title' }, [title])]);
	if (extra) head.appendChild(extra);
	return E('div', { 'class': 'ikuai-card ' + (cls || '') }, [head, body]);
}

function more_link(text, url) {
	var href = /^https?:\/\//i.test(url) ? url : L.url(url);
	return E('a', { 'class': 'ikuai-more', 'href': href }, [text || '更多', E('i', {}, ['>'])]);
}

function card_extra(note, url, text) {
	var kids = [];
	if (note) kids.push(E('small', {}, [note]));
	if (url) kids.push(more_link(text || '查看更多', url));
	return E('div', { 'class': 'fcm-card-extra' }, kids);
}

function badge(text, cls) {
	return E('span', { 'class': 'ikuai-badge ' + (cls || '') }, [text]);
}

function kv(label, value, cls) {
	return E('div', { 'class': 'ikuai-kv' }, [
		E('span', {}, [label]),
		E('b', { 'class': cls || '' }, [String(value == null || value === '' ? '--' : value)])
	]);
}

function axis_row(pos, texts, center_ends) {
	var row = E('div', { 'class': 'ikuai-axis-row' });
	for (var m = 0; m < pos.length; m++) {
		var cls = 'ikuai-axis';
		if (!center_ends)
			cls += (m == 0 ? ' first' : (m == pos.length - 1 ? ' last' : ''));
		row.appendChild(E('span', {
			'class': cls,
			style: 'left:' + pos[m].toFixed(3) + '%'
		}, [texts[m] || '']));
	}
	return row;
}

function chart_wrap(svg, row, extra) {
	var kids = [svg, row];
	if (extra) {
		for (var i = 0; i < extra.length; i++)
			kids.push(extra[i]);
	}
	return E('div', { 'class': 'ikuai-chart-wrap' }, kids);
}

function hms(epoch) {
	var dt = new Date((Number(epoch) || 0) * 1000);
	return ('0' + dt.getHours()).slice(-2) + ':' + ('0' + dt.getMinutes()).slice(-2) + ':' + ('0' + dt.getSeconds()).slice(-2);
}

function line_chart(series, labels, height, opts) {
	opts = opts || {};
	var w = 720, h = height || 170, pad = 34, padb = 22;
	var svg = svg_el('svg', { 'class': 'ikuai-chart', viewBox: '0 0 ' + w + ' ' + h, preserveAspectRatio: 'none' });
	for (var g = 0; g <= 4; g++) {
		var y = pad + (h - pad - padb) * g / 4;
		svg.appendChild(svg_el('line', {
			x1: pad, y1: y, x2: w - 8, y2: y,
			stroke: 'var(--ik-border)', 'stroke-width': 1, 'stroke-dasharray': '3 4'
		}));
	}
	var maxv = opts.max != null ? Number(opts.max) : 1;
	var minv = opts.min != null ? Number(opts.min) : 0;
	if (opts.max == null) {
		for (var s = 0; s < series.length; s++) {
			for (var i = 0; i < series[s].values.length; i++)
				maxv = Math.max(maxv, Number(series[s].values[i]) || 0);
		}
	}
	if (maxv <= minv) maxv = minv + 1;
	var n = Math.max(1, (series[0] && series[0].values.length) || 0);
	function cx(idx) { return pad + (w - pad - 8) * (n > 1 ? idx / (n - 1) : 0); }
	function cy(v) {
		return h - padb - (h - pad - padb) * Math.max(0, Math.min(1, ((Number(v) || 0) - minv) / (maxv - minv)));
	}
	for (var k = 0; k < series.length; k++) {
		var d = '';
		for (var j = 0; j < series[k].values.length; j++)
			d += (j ? ' L' : 'M') + cx(j).toFixed(1) + ' ' + cy(series[k].values[j]).toFixed(1);
		if (series[k].fill) {
			svg.appendChild(svg_el('path', {
				d: d + ' L' + cx(n - 1).toFixed(1) + ' ' + (h - padb) + ' L' + cx(0).toFixed(1) + ' ' + (h - padb) + ' Z',
				fill: series[k].color, 'fill-opacity': series[k].fill
			}));
		}
		svg.appendChild(svg_el('path', {
			d: d, fill: 'none', stroke: series[k].color, 'stroke-width': 1.8
		}));
	}
	var pos = [], texts = [], last = -1;
	if (labels && labels.length) {
		for (var m = 0; m < 7; m++) {
			var idx = Math.min(n - 1, Math.round((n - 1) * m / 6));
			if (idx <= last)
				continue;
			last = idx;
			pos.push(cx(idx) / w * 100);
			texts.push(labels[idx] || '');
		}
	}
	var extra = [];
	var fmt = opts.fmt || function(v) { return String(Math.round((Number(v) || 0) * 10) / 10); };
	if (opts.scale) {
		var scale = E('div', {
			'class': 'ikuai-scale-row',
			style: 'top:' + (pad / h * 100).toFixed(2) + '%;bottom:' + (padb / h * 100).toFixed(2) + '%'
		}, [
			E('span', {}, [fmt(maxv)]),
			E('span', {}, [fmt((maxv + minv) / 2)]),
			E('span', {}, [fmt(minv)])
		]);
		extra.push(scale);
	}
	if (opts.tip !== false && n > 0) {
		var tip = E('div', { 'class': 'ikuai-chart-tip' });
		var wrap = chart_wrap(svg, axis_row(pos, texts), extra.concat([tip]));
		wrap.addEventListener('mousemove', function(e) {
			var rect = wrap.getBoundingClientRect();
			if (!rect.width) return;
			var vx = (e.clientX - rect.left) / rect.width * w;
			var idx = Math.round((vx - pad) / (w - pad - 8) * (n - 1));
			if (idx < 0) idx = 0;
			if (idx > n - 1) idx = n - 1;
			var lines = [labels && labels[idx] ? labels[idx] : ''];
			for (var q = 0; q < series.length; q++) {
				var v = series[q].values[idx];
				if (v == null || isNaN(Number(v))) continue;
				lines.push((series[q].name ? series[q].name + ' ' : '') + fmt(v));
			}
			tip.textContent = lines.join('\n');
			tip.style.opacity = '1';
			var left = Math.max(4, Math.min(rect.width - 92, (e.clientX - rect.left) - 42));
			tip.style.left = left.toFixed(0) + 'px';
		});
		wrap.addEventListener('mouseleave', function() { tip.style.opacity = '0'; });
		return wrap;
	}
	return chart_wrap(svg, axis_row(pos, texts), extra);
}

function rate_wave(samples, combine) {
	var down = [], up = [], labels = [];
	for (var i = 0; i < samples.length; i++) {
		var pt = samples[i];
		var rx = Number(pt[1]) || 0, tx = Number(pt[2]) || 0;
		down.push(combine ? rx + tx : rx);
		if (!combine) up.push(tx);
		var dt = new Date((Number(pt[0]) || 0) * 1000);
		labels.push(('0' + dt.getHours()).slice(-2) + ':' + ('0' + dt.getMinutes()).slice(-2) + ':' + ('0' + dt.getSeconds()).slice(-2));
	}
	return { down: down, up: up, labels: labels };
}

function bar_chart(labels, down, up) {
	var w = 720, h = 172, pad = 34, padb = 22;
	var pos = [], texts = [];
	var svg = svg_el('svg', { 'class': 'ikuai-chart', viewBox: '0 0 ' + w + ' ' + h, preserveAspectRatio: 'none' });
	for (var g = 0; g <= 4; g++) {
		var y = pad + (h - pad - padb) * g / 4;
		svg.appendChild(svg_el('line', {
			x1: pad, y1: y, x2: w - 8, y2: y,
			stroke: 'var(--ik-border)', 'stroke-width': 1, 'stroke-dasharray': '3 4'
		}));
	}
	var maxv = 1, n = Math.max(labels.length, down.length, up.length);
	for (var i = 0; i < n; i++)
		maxv = Math.max(maxv, Number(down[i]) || 0, Number(up[i]) || 0);
	var step = (w - pad - 8) / Math.max(1, n);
	var bw = Math.max(3, Math.min(14, step * 0.32));
	for (var j = 0; j < n; j++) {
		var x = pad + j * step + (step - bw * 2 - 2) / 2;
		var dh = (h - pad - padb) * ((Number(down[j]) || 0) / maxv);
		var uh = (h - pad - padb) * ((Number(up[j]) || 0) / maxv);
		svg.appendChild(svg_el('rect', {
			x: x.toFixed(1), y: (h - padb - dh).toFixed(1), width: bw.toFixed(1), height: Math.max(0, dh).toFixed(1),
			fill: 'var(--ik-blue)', rx: 1
		}));
		svg.appendChild(svg_el('rect', {
			x: (x + bw + 2).toFixed(1), y: (h - padb - uh).toFixed(1), width: bw.toFixed(1), height: Math.max(0, uh).toFixed(1),
			fill: 'var(--ik-green)', rx: 1
		}));
		if (n <= 12 && labels[j]) {
			pos.push((x + bw) / w * 100);
			texts.push(labels[j]);
		}
	}
	if (n > 12) {
		/* 24 hourly buckets: one tick every 2 hours so peaks map to a time slot. */
		var tickStep = n == 24 ? 2 : Math.ceil(n / 6);
		for (var idx = 0; idx < n; idx += tickStep) {
			pos.push((pad + idx * step + step / 2) / w * 100);
			texts.push(labels[idx] || '');
		}
	}
	return chart_wrap(svg, axis_row(pos, texts, true));
}

function legend(items) {
	var box = E('div', { 'class': 'ikuai-legend' });
	for (var i = 0; i < items.length; i++)
		box.appendChild(E('span', {}, [E('i', { style: 'background:' + items[i][1] }), items[i][0]]));
	return box;
}

function score_ring(score, label, sub) {
	var pct = Math.max(0, Math.min(100, Number(score) || 0));
	var r = 46, c = 2 * Math.PI * r;
	var svg = svg_el('svg', { 'class': 'ikuai-score-svg', viewBox: '0 0 112 112' });
	svg.appendChild(svg_el('circle', { cx: 56, cy: 56, r: r, 'class': 'bg' }));
	svg.appendChild(svg_el('circle', {
		cx: 56, cy: 56, r: r, 'class': 'fg',
		'stroke-dasharray': c.toFixed(1), 'stroke-dashoffset': (c * (100 - pct) / 100).toFixed(1)
	}));
	return E('div', { 'class': 'ikuai-score' }, [
		E('div', { 'class': 'ikuai-score-wrap' }, [
			svg,
			E('div', { 'class': 'ikuai-score-text' }, [String(pct), E('small', {}, [label || '分'])])
		]),
		sub ? E('div', { 'class': 'ikuai-score-sub' }, [sub]) : ''
	]);
}

function render_topbar(d) {
	var s = d.status || {}, k = d.kpi || {};
	var temp_txt = function(v) { return Math.round((Number(v) || 0) * 10) / 10 + '°C'; };
	var temp = s.temperature != null ? temp_txt(s.temperature) : '--';
	var wifi_vals = [], wifi_tip = [];
	var wifi_list = s.wifi_temperatures;
	if (wifi_list && wifi_list.length) {
		for (var wi = 0; wi < wifi_list.length; wi++) {
			var wv = Number(wifi_list[wi] && wifi_list[wi].temp);
			if (!(wv > 0 && wv < 150))
				continue;
			wifi_vals.push(temp_txt(wv));
			var wb = wifi_list[wi].band ? String(wifi_list[wi].band) : '';
			wifi_tip.push((wb && wb != 'Wi-Fi' ? wb + ' ' : 'WiFi ') + temp_txt(wv));
		}
	} else if (s.wifi_temperature != null && Number(s.wifi_temperature) > 0) {
		wifi_vals.push(temp_txt(s.wifi_temperature));
		wifi_tip.push('WiFi ' + temp_txt(s.wifi_temperature));
	}
	var temp_span = E('span', { 'class': 'ikuai-top-temp', 'title': 'CPU 温度 ' + temp + (wifi_tip.length ? ' · ' + wifi_tip.join(' · ') : '') }, [
		'温度 ',
		wifi_vals.length ? 'CPU ' : '',
		E('b', {}, [temp]),
		wifi_vals.length ? E('span', { 'class': 'ikuai-top-wifi' }, [' · WiFi ', E('b', {}, [wifi_vals.join(' ')])]) : ''
	]);
	var npu = s.npu;
	var npu_text = '未启用 / 不支持';
	var npu_tip = '';
	if (npu && typeof npu === 'object') {
		var hwe = npu.hwe != null ? String(npu.hwe).trim() : '';
		var ecm = npu.ecm != null ? String(npu.ecm).trim() : '';
		if (hwe || ecm) {
			var hwe_pct = hwe && /^[0-9.]+$/.test(hwe) ? hwe + '%' : hwe;
			var parts = [];
			if (hwe_pct) parts.push('HWE: ' + hwe_pct);
			if (ecm) parts.push('ECM: ' + ecm);
			npu_text = parts.join(' ');
			npu_tip = ['CPU ' + fmt_pct(s.cpu)].concat(parts).join(' · ');
		} else if (npu.enabled) {
			npu_text = '已启用' + (npu.name ? ' · ' + npu.name : '');
		}
	} else if (npu != null) {
		npu_text = String(npu);
	}
	return E('div', { 'class': 'ikuai-topbar' }, [
		E('div', { 'class': 'ikuai-top-title' }, [
			E('b', {}, ['系统概览'])
		]),
		E('div', { 'class': 'ikuai-top-stats' }, [
			E('span', { 'title': npu_tip || 'NPU 硬件加速状态' }, ['NPU 硬件加速 ', E('b', {}, [npu_text])]),
			E('span', {}, ['CPU ', E('b', {}, [fmt_pct(s.cpu)])]),
			E('span', {}, ['内存 ', E('b', {}, [fmt_pct(s.memory)])]),
			E('span', {}, ['磁盘 ', E('b', {}, [fmt_pct(s.disk)])]),
			temp_span,
			E('span', {}, ['在线终端 ', E('b', {}, [k.online_users || 0])])
		]),
		E('div', { 'class': 'ikuai-top-actions' }, [
			E('button', { 'class': 'ikuai-btn primary', 'click': function() { return refresh(); } }, ['刷新'])
		])
	]);
}

function paint_device_icon(icon, has_wireless) {
	var grad_id = 'ik-router-body-grad';
	var defs = svg_el('defs', {});
	var grad = svg_el('linearGradient', { id: grad_id, x1: '0', y1: '0', x2: '0', y2: '1' });
	grad.appendChild(svg_el('stop', { offset: '0', 'stop-color': 'var(--ik-blue)', 'stop-opacity': '.24' }));
	grad.appendChild(svg_el('stop', { offset: '1', 'stop-color': 'var(--ik-blue)', 'stop-opacity': '.06' }));
	defs.appendChild(grad);
	icon.appendChild(defs);
	var title = svg_el('title', {});
	title.textContent = has_wireless ? '无线路由器（已检测到无线芯片或信号）' : '有线路由器（未检测到无线）';
	icon.appendChild(title);
	icon.appendChild(svg_el('ellipse', { cx: 32, cy: 41, rx: 23, ry: 1.6, fill: 'var(--ik-blue)', opacity: '.18' }));

	if (has_wireless) {
		icon.appendChild(svg_el('path', {
			d: 'M17.5 24 L11.5 8.5 M46.5 24 L52.5 8.5',
			fill: 'none', stroke: 'var(--ik-blue)', 'stroke-width': 2.3, 'stroke-linecap': 'round'
		}));
		icon.appendChild(svg_el('circle', { cx: 11.5, cy: 8, r: 2, fill: 'var(--ik-blue)' }));
		icon.appendChild(svg_el('circle', { cx: 52.5, cy: 8, r: 2, fill: 'var(--ik-blue)' }));
		icon.appendChild(svg_el('circle', { cx: 17.5, cy: 24, r: 2.6, fill: 'var(--ik-blue)', 'fill-opacity': '.28' }));
		icon.appendChild(svg_el('circle', { cx: 46.5, cy: 24, r: 2.6, fill: 'var(--ik-blue)', 'fill-opacity': '.28' }));
		var arcs = [
			['M28.17 18.79 A5 5 0 0 1 35.83 18.79', '1'],
			['M25.11 16.21 A9 9 0 0 1 38.89 16.21', '.72'],
			['M22.04 13.64 A13 13 0 0 1 41.96 13.64', '.45']
		];
		for (var j = 0; j < arcs.length; j++)
			icon.appendChild(svg_el('path', { d: arcs[j][0], fill: 'none', stroke: 'var(--ik-green)', 'stroke-width': 1.7, 'stroke-linecap': 'round', opacity: arcs[j][1] }));
		icon.appendChild(svg_el('circle', { cx: 32, cy: 21.8, r: 1.9, fill: 'var(--ik-green)' }));
	}
	else {
		icon.appendChild(svg_el('path', { d: 'M12 14.5 H52', fill: 'none', stroke: 'var(--ik-blue)', 'stroke-width': 1.4, 'stroke-linecap': 'round' }));
		icon.appendChild(svg_el('circle', { cx: 12, cy: 14.5, r: 1.9, fill: 'var(--ik-blue)' }));
		icon.appendChild(svg_el('circle', { cx: 52, cy: 14.5, r: 1.9, fill: 'var(--ik-blue)' }));
		icon.appendChild(svg_el('path', { d: 'M21 14.5 V19 M29 14.5 V19 M37 14.5 V19 M45 14.5 V19', fill: 'none', stroke: 'var(--ik-blue)', 'stroke-width': 1.2, opacity: '.75' }));
		for (var p = 0; p < 4; p++)
			icon.appendChild(svg_el('rect', { x: 18 + p * 8, y: 19, width: 6, height: 5, rx: 1, fill: 'var(--ik-blue)', 'fill-opacity': '.16', stroke: 'var(--ik-blue)', 'stroke-width': 1.2 }));
	}

	icon.appendChild(svg_el('rect', { x: 8, y: 24, width: 48, height: 15, rx: 3.5, fill: 'url(#' + grad_id + ')', stroke: 'var(--ik-blue)', 'stroke-width': 1.6 }));
	icon.appendChild(svg_el('path', { d: 'M11.5 25.7 H52.5', fill: 'none', stroke: '#fff', 'stroke-opacity': '.26', 'stroke-width': 1, 'stroke-linecap': 'round' }));
	icon.appendChild(svg_el('path', { d: 'M12 28.5 v6 M14.6 28.5 v6', fill: 'none', stroke: 'var(--ik-blue)', 'stroke-opacity': '.45', 'stroke-width': 1.2, 'stroke-linecap': 'round' }));
	icon.appendChild(svg_el('circle', { cx: 24, cy: 31.5, r: 3.7, fill: 'var(--ik-green)', opacity: '.2' }));
	icon.appendChild(svg_el('circle', { cx: 24, cy: 31.5, r: 1.9, fill: 'var(--ik-green)' }));
	icon.appendChild(svg_el('circle', { cx: 30, cy: 31.5, r: 1.9, fill: 'var(--ik-green)', opacity: '.7' }));
	icon.appendChild(svg_el('circle', { cx: 36, cy: 31.5, r: 1.9, fill: 'var(--ik-green)', opacity: '.7' }));
	icon.appendChild(svg_el('circle', { cx: 49.5, cy: 31.5, r: 2.6, fill: 'none', stroke: 'var(--ik-blue)', 'stroke-width': 1.3 }));
	icon.appendChild(svg_el('path', { d: 'M49.5 29.8 v1.7', fill: 'none', stroke: 'var(--ik-blue)', 'stroke-width': 1.3, 'stroke-linecap': 'round' }));
	icon.classList.add(has_wireless ? 'is-wireless' : 'is-wired');
}

function ov_emmc_row(label, main, sub, cls, title) {
	var b = E('b', { 'class': cls || '' }, [main == null || main === '' ? '--' : String(main)]);
	if (sub)
		b.appendChild(E('small', { 'class': 'ikuai-kv-sub' }, [sub]));
	var attrs = { 'class': 'ikuai-kv ikuai-emmc-kv' };
	if (title)
		attrs.title = title;
	return E('div', attrs, [E('span', {}, [label]), b]);
}

function emmc_remain_pct(pct) {
	if (pct == null || pct === '')
		return null;
	var n = Number(pct);
	if (!isFinite(n))
		return null;
	var r = Math.round(100 - n);
	return r < 0 ? 0 : (r > 100 ? 100 : r);
}

function emmc_life_text(v) {
	if (v == null)
		return '';
	var s = String(v);
	return /NaN|undefined|null/.test(s) ? '' : s;
}

function emmc_remain_level(rem) {
	if (rem >= 85)
		return 'green';
	if (rem >= 76)
		return 'blue';
	if (rem >= 60)
		return 'yellow';
	if (rem >= 50)
		return 'orange';
	return 'red';
}

function emmc_life_row(label, life_label, pct) {
	var txt = emmc_life_text(life_label);
	var rem = emmc_remain_pct(pct);
	if (rem == null)
		return ov_emmc_row(label, txt || '未知');
	var main = rem <= 0 ? '已耗尽' : ('剩余约 ' + rem + '%');
	var sub = rem <= 0 ? '' : ('已用 ' + (txt || '--'));
	var lv = rem <= 0 ? 'red' : emmc_remain_level(rem);
	var b = E('b', { 'class': 'ikuai-emmc-val' }, [
		E('span', { 'class': 'ikuai-emmc-pill is-' + lv }, [main])
	]);
	if (sub)
		b.appendChild(E('small', { 'class': 'ikuai-kv-sub' }, [sub]));
	return E('div', { 'class': 'ikuai-kv ikuai-emmc-kv' }, [E('span', {}, [label]), b]);
}

function render_emmc_rows(emmc) {
	emmc = emmc || {};
	if (emmc.available !== true)
		return [ov_emmc_row('eMMC 健康状态', '未检测到', '', 'muted', emmc.advice || '')];
	var st = emmc.state || 'none';
	var st_cls = st == 'good' ? 'ok' : (st == 'warn' ? 'warn' : (st == 'bad' ? 'bad' : 'muted'));
	var model = emmc.model || '';
	var brand_sub = (emmc.mid ? ('MID ' + emmc.mid) : '') + (emmc.mid && model ? ' / ' : '') + model;
	return [
		ov_emmc_row('eMMC 健康状态', emmc.label || '未知', '', st_cls, emmc.advice || ''),
		emmc_life_row('eMMC 寿命 A', emmc.life_a, emmc.life_a_pct),
		ov_emmc_row('eMMC 标准', emmc.standard || '未知', emmc.ext_csd_rev || ''),
		ov_emmc_row('eMMC 品牌', emmc.brand || '未知', brand_sub)
	];
}

function render_overview(d) {
	var sys = d.system || {}, k = d.kpi || {}, ev = d.system_events || {}, cloud = d.cloud || {}, ssh = d.ssh || {};
	var cloud_state = cloud.state || 'missing';
	var cloud_label = cloud.label || '云管未安装';
	var ssh_state = (ssh.state === 'on' || ssh.state === 'off') ? ssh.state : 'unknown';
	var ssh_label = ssh.label || (ssh_state === 'on' ? 'SSH 已开启' : (ssh_state === 'off' ? 'SSH 已关闭' : 'SSH 状态未知'));
	var ssh_tip = ssh_state === 'on' ? 'SSH 实例已启用（存在远程登录风险），点击去更改设置' : '当前未启用 SSH 实例，点击去更改设置';
	var boot_ago = '';
	if (ev.last_boot_epoch > 0) {
		var sec = Math.max(0, Math.floor(Date.now() / 1000) - ev.last_boot_epoch);
		var days = Math.floor(sec / 86400), hrs = Math.floor((sec % 86400) / 3600);
		boot_ago = days > 0 ? (days + '天 ' + hrs + '小时前') : (hrs + '小时前');
	}
	var info = [
		E('div', { 'class': 'ikuai-device' }, [
			svg_el('svg', { viewBox: '0 0 64 44', 'class': 'ikuai-device-svg' }),
			E('div', {}, [
				E('div', { 'class': 'ikuai-device-name', title: sys.model || sys.model_short }, [sys.model_short || sys.hostname || '未识别型号']),
				E('div', { 'class': 'ikuai-device-sub', title: sys.model || '' }, [sys.model || '通用 x86 / ARM 平台'])
			])
		]),
		kv('目标平台', sys.target || '--'),
		kv('固件版本', sys.release || '--'),
		kv('内核版本', sys.kernel || '--'),
		kv('架构', sys.cpu_arch || '--'),
		E('div', { 'class': 'ikuai-kv ikuai-uptime' }, [
			E('span', {}, ['已运行时长']),
			E('b', {}, [sys.uptime_text || '--'])
		]),
		E('div', { 'class': 'ikuai-kv' }, [
			E('span', {}, ['云管状态']),
			E('b', { 'class': 'ikuai-cloud-status is-' + cloud_state }, [
				E('span', {}, [cloud_label]),
				E('i', { 'class': 'ikuai-cloud-dot', 'aria-hidden': 'true' })
			])
		]),
		E('a', {
			'class': 'ikuai-kv ikuai-ssh-row is-' + ssh_state,
			'href': L.url(URL_SSH),
			'title': ssh_tip,
			'aria-label': '设备SSH状态：' + ssh_label + '，点击去更改设置'
		}, [
			E('span', {}, ['设备SSH状态']),
			E('b', { 'class': 'ikuai-ssh-status' }, [
				E('span', { 'class': 'ikuai-ssh-text' }, [ssh_label]),
				E('span', { 'class': 'ikuai-ssh-action' }, ['去更改设置', E('i', { 'aria-hidden': 'true' }, ['›'])]),
				E('i', { 'class': 'ikuai-ssh-dot', 'aria-hidden': 'true' })
			])
		])
	];
	var body = E('div', { 'class': 'ikuai-overview' }, [
		E('div', { 'class': 'ikuai-overview-info' }, info),
		E('div', { 'class': 'ikuai-overview-events' }, [
			E('div', { 'class': 'ikuai-event-item' }, [
				E('div', { 'class': 'ikuai-event-row' }, [
					E('span', {}, ['最近登录成功']),
					E('b', {}, [ev.last_login || '暂无登录记录'])
				]),
				ev.last_login_from ? E('div', { 'class': 'ikuai-event-sub' }, [
					(ev.last_login_user || 'root') + ' · ' + ev.last_login_from
				]) : ''
			]),
			E('div', { 'class': 'ikuai-event-item' }, [
				E('div', { 'class': 'ikuai-event-row' }, [
					E('span', {}, ['最近断电 / 重启']),
					E('b', {}, [ev.last_boot || '未知'])
				]),
				boot_ago ? E('div', { 'class': 'ikuai-event-sub' }, [boot_ago]) : ''
			])
		])
	]);
	// router illustration: wireless chip/signal -> wireless router, otherwise wired router
	paint_device_icon(body.querySelector('.ikuai-device-svg'), !!sys.has_wireless);

	return card('系统概况', body, more_link('更多', 'admin/status/overview'), 'ik-ov-card');
}

function port_speed_text(speed) {
	speed = Number(speed) || 0;
	if (!speed) return '';
	if (speed >= 1000) {
		var g = speed / 1000;
		return (g % 1 ? g.toFixed(1) : g) + 'G';
	}
	return speed + 'M';
}

function port_icon_svg(p) {
	var color = p.up ? 'var(--ik-green)' : '#adb5c2';
	var name = String(p.label || p.name || '');
	var is_usb = String(p.media || '').toLowerCase() == 'usb' || /usb/i.test(name);
	var is_wan = /^(wwan|wan)/i.test(name) || String(p.role || '') == 'wan';
	var svg = svg_el('svg', { viewBox: '0 0 32 32', 'class': 'ikuai-port-svg' });
	if (is_usb) {
		svg.appendChild(svg_el('path', {
			d: 'M16 5 v16 M16 21 l-3 -3 M16 21 l3 -3 M10 15 l-3 -3 v6 a2 2 0 0 0 2 2 h4 M22 15 l3 -3 v6 a2 2 0 0 1 -2 2 h-4',
			fill: 'none', stroke: color, 'stroke-width': 1.6, 'stroke-linecap': 'round', 'stroke-linejoin': 'round'
		}));
		svg.appendChild(svg_el('circle', { cx: 16, cy: 5, r: 1.7, fill: color }));
		svg.appendChild(svg_el('rect', { x: 6, y: 19, width: 3.4, height: 3.4, rx: .5, fill: color }));
		svg.appendChild(svg_el('circle', { cx: 25, cy: 20.7, r: 1.7, fill: color }));
	} else {
		svg.appendChild(svg_el('path', {
			d: 'M8 6 h16 a3 3 0 0 1 3 3 v8 a2 2 0 0 1 -2 2 h-3.5 v2 a1.5 1.5 0 0 1 -1.5 1.5 h-6 a1.5 1.5 0 0 1 -1.5 -1.5 v-2 H7 a2 2 0 0 1 -2 -2 V9 a3 3 0 0 1 3 -3 z',
			fill: 'none', stroke: color, 'stroke-width': 1.6, 'stroke-linejoin': 'round'
		}));
		for (var j = 0; j < 6; j++)
			svg.appendChild(svg_el('rect', { x: 8.2 + j * 2.7, y: 9.5, width: 1.5, height: 4, rx: .6, fill: color }));
		if (is_wan) {
			var badge = p.up ? 'var(--ik-blue)' : '#aeb6c4';
			svg.appendChild(svg_el('circle', { cx: 25.5, cy: 25.5, r: 6, fill: badge, stroke: '#fff', 'stroke-width': 1.2 }));
			svg.appendChild(svg_el('text', {
				x: 25.5, y: 27.8, 'text-anchor': 'middle', fill: '#fff',
				style: 'font-size:8px;font-weight:700;font-family:sans-serif'
			}, ['W']));
		}
	}
	return svg;
}

function run_net_probe() {
	var now = Date.now();
	if (state.probeBusy || now - state.lastProbeAt < 10000)
		return Promise.resolve();
	state.probeBusy = true;
	state.lastProbeAt = now;
	return callNetProbe().then(function(res) {
		state.probeBusy = false;
		if (res && res.length)
			return refresh();
	}).catch(function() {
		state.probeBusy = false;
	});
}

function render_net_probe_card(d) {
	var items = d.probes || [];
	var btn = E('button', {
		'class': 'ikuai-nat-btn ghost',
		'title': '立即检测百度 / 腾讯 / 阿里 / Google / Facebook / OpenAI / Telegram / TikTok 延迟',
		'click': run_net_probe
	}, ['↻ 测速']);
	var grid = E('div', { 'class': 'ikuai-probe-grid' });
	for (var i = 0; i < items.length; i++) {
		var it = items[i];
		var cls = !it.ok ? 'bad' : (it.ms < 120 ? 'good' : 'warn');
		var hist = (it.history && it.history.length) ? it.history : [{ ms: it.ms, ok: it.ok }];
		var logo = E('img', { 'class': 'ikuai-probe-logo', 'alt': '' });
		logo.referrerPolicy = 'no-referrer';
		(function(el, host) {
			if (W && typeof W.resolve_favicon === 'function')
				W.resolve_favicon(host, function(url) {
					if (url) el.setAttribute('src', url);
				});
		})(logo, it.host);
		var head = E('div', { 'class': 'ikuai-probe-head-row' }, [
			logo,
			E('span', { 'class': 'ikuai-probe-name', title: it.name }, [it.name]),
			E('span', { 'class': 'ikuai-probe-val ' + cls }, [
				E('i', { 'class': 'ikuai-probe-dot ' + cls }),
				E('em', {}, [it.ok ? (it.ms + ' ms') : '超时'])
			])
		]);
		var chart = E('div', { 'class': 'ikuai-probe-chart' });
		var slots = 12;
		for (var k = 0; k < slots; k++) {
			var idx = k - (slots - hist.length);
			if (idx < 0) {
				chart.appendChild(E('span', { 'class': 'ikuai-probe-bar empty' }));
				continue;
			}
			var s = hist[idx];
			var sc = !s.ok ? 'bad' : (s.ms < 120 ? 'good' : 'warn');
			var h = !s.ok ? 100 : Math.max(12, Math.min(100, Math.round(s.ms / 6)));
			chart.appendChild(E('span', { 'class': 'ikuai-probe-bar ' + sc, style: 'height:' + h + '%' }));
		}
		grid.appendChild(E('div', { 'class': 'ikuai-probe-item', title: it.host + (it.ok ? '' : ' · 连接超时') }, [head, chart]));
	}
	return card('网络检测', grid, btn, 'ik-probe-card');
}

function render_interfaces(d) {
	var net = d.network || {}, ports = net.ports || [];
	var upCount = 0, prevMedia = null;
	for (var i = 0; i < ports.length; i++)
		if (ports[i].up) upCount++;
	var strip = E('div', { 'class': 'ikuai-port-strip' });
	if (!ports.length)
		strip.appendChild(E('div', { 'class': 'ikuai-empty' }, ['未检测到物理网口']));
	for (var j = 0; j < ports.length; j++) {
		var p = ports[j];
		var media = String(p.media || 'rj45').toLowerCase();
		var group_start = prevMedia && prevMedia != media;
		prevMedia = media;
		var item = E('div', { 'class': 'ikuai-port-item' + (group_start ? ' group-start' : '') }, [
			E('div', { 'class': 'ikuai-port-icon ' + (p.up ? 'up' : 'off') }, [port_icon_svg(p)]),
			E('div', { 'class': 'ikuai-port-name', title: p.label || p.name || 'ETH' }, [p.label || p.name || 'ETH']),
			E('div', { 'class': 'ikuai-port-sub ' + (p.up ? 'ok' : 'off'), title: p.name || '' }, [
				!p.up ? '未连接' : (
					p.speed_text || (p.media == 'usb' ? (p.usb_gen || port_speed_text(p.speed)) :
						(port_speed_text(p.speed) || '--'))
				)
			])
		]);
		strip.appendChild(item);
	}
	var head_icon = svg_el('svg', { viewBox: '0 0 16 16', 'class': 'ikuai-port-head-svg' });
	head_icon.appendChild(svg_el('path', { d: 'M8 5 V3 M8 8 H3 M8 8 H13 M8 11 V13', fill: 'none', stroke: 'currentColor', 'stroke-width': 1.3, 'stroke-linecap': 'round' }));
	head_icon.appendChild(svg_el('circle', { cx: 8, cy: 8, r: 2, fill: 'none', stroke: 'currentColor', 'stroke-width': 1.3 }));
	head_icon.appendChild(svg_el('circle', { cx: 8, cy: 2.5, r: 1.6, fill: 'none', stroke: 'currentColor', 'stroke-width': 1.3 }));
	head_icon.appendChild(svg_el('circle', { cx: 2.5, cy: 8, r: 1.6, fill: 'none', stroke: 'currentColor', 'stroke-width': 1.3 }));
	head_icon.appendChild(svg_el('circle', { cx: 13.5, cy: 8, r: 1.6, fill: 'none', stroke: 'currentColor', 'stroke-width': 1.3 }));
	head_icon.appendChild(svg_el('circle', { cx: 8, cy: 13.5, r: 1.6, fill: 'none', stroke: 'currentColor', 'stroke-width': 1.3 }));
	var title = E('div', { 'class': 'ikuai-port-title' }, [
		head_icon, E('b', {}, ['物理接口']),
		E('span', { 'class': 'ikuai-port-pill' }, ['已连接 ' + upCount + '/' + ports.length])
	]);
	var extra = E('div', { 'class': 'ikuai-port-extra' }, [
		E('span', { 'class': 'ikuai-port-legend' }, [
			E('i', { 'class': 'ok' }), '已连接',
			E('i', { 'class': 'off' }), '未连接'
		]),
		more_link('更多', 'admin/network/network')
	]);
	var emmc_block = E('div', { 'class': 'ikuai-port-emmc', 'aria-label': 'eMMC 健康状态' }, render_emmc_rows(d.emmc));
	return card(title, E('div', { 'class': 'ikuai-port-body' }, [strip, emmc_block]), extra, 'ikuai-port-card');
}

function render_nat(d) {
	var n = d.nat || {};
	var running = !!n.running || !!state.natTesting;
	var pill_text = running ? '检测中…' : (n.code ? (n.code + ' · ' + n.name) : (n.name || '未检测'));
	var cls = running ? 'testing' : (n.cls || 'idle');
	var dev = nat_device_label(n.device, (d.network || {}).device);
	var ago = n.time ? fmt_ago(n.time) : (running ? '正在连接 STUN' : '尚未检测');
	var tip = n.note || n.error || (running ? '正在进行 STUN NAT 类型探测' : '点击「测 NAT」立即重新检测');
	var test_btn = E('button', {
		'class': 'ikuai-nat-btn primary',
		'title': '立即执行 STUN NAT 类型检测',
		'click': function() {
			if (state.natTesting) return;
			state.natTesting = true;
			refresh();
			return callNatTest().then(function(res) {
				if (res && res.started) {
					ui.showNotification('已开始 NAT 类型检测，结果将在几秒内自动更新', 'info');
				} else {
					state.natTesting = false;
					ui.showNotification('NAT 检测未启动：' + ((res && res.reason) || '请稍后再试'), 'warning');
				}
				return refresh();
			}).catch(function(err) {
				state.natTesting = false;
				ui.showNotification('无法启动 NAT 检测：' + err, 'error');
				return refresh();
			});
		}
	}, [running ? '检测中…' : '测 NAT ↗']);
	if (running)
		test_btn.setAttribute('disabled', '');
	var refresh_btn = E('button', {
		'class': 'ikuai-nat-btn ghost',
		'title': '刷新检测结果',
		'click': function() { return refresh(); }
	}, ['↻ 刷新']);
	return E('div', { 'class': 'ikuai-nat', title: tip }, [
		E('div', { 'class': 'ikuai-nat-head' }, [
			E('b', {}, ['NAT 类型']),
			refresh_btn
		]),
		E('div', { 'class': 'ikuai-nat-body' }, [
			E('span', { 'class': 'ikuai-nat-pill ' + cls }, [pill_text]),
			E('span', { 'class': 'ikuai-nat-meta', title: dev + ' · ' + ago }, [dev + ' · ' + ago]),
			test_btn
		])
	]);
}

function isp_svg(code) {
	if (code == 'telecom')
		return '<svg viewBox="0 0 46 46" width="16" height="16" aria-hidden="true"><path fill="#1E6292" d="M14.762 3.93c.117.448.205.89.349 1.311.11.324.036.468-.282.607-1.764.769-3.446 1.687-4.967 2.874-1.045.817-2.01 1.715-2.67 2.889-1.146 2.034-.603 3.932 1.448 5.06 1.416.778 2.954 1.131 4.548 1.299.359.037.446-.079.49-.423.475-3.69 1.321-7.278 3.023-10.62.808-1.585 1.787-3.053 3.167-4.207 1.084-.907 2.3-1.517 3.755-1.513 1.608.005 2.906.74 4.051 1.79 1.417 1.297 2.382 2.912 3.24 4.704-.607.162-1.186.323-1.77.462-.07.016-.178-.09-.256-.152-1.244-1.014-2.484-.918-3.56.287-.793.886-1.291 1.94-1.702 3.042-.697 1.862-1.074 3.8-1.34 5.762-.011.085-.001.172-.001.33.684-.155 1.326-.28 1.957-.447 3.2-.847 6.278-1.996 9.085-3.786 1.629-1.039 3.134-2.218 4.131-3.926 1.08-1.85.686-3.702-1.138-4.818-.805-.492-1.742-.776-2.633-1.117-.26-.1-.441-.181-.506-.48-.144-.657-.323-1.305-.513-2.059.85.079 1.636.13 2.416.227 2.225.276 4.389.787 6.416 1.78 1.408.69 2.656 1.592 3.527 2.917 1.225 1.86 1.222 3.835.389 5.836-.955 2.294-2.63 4.017-4.514 5.562-3.098 2.54-6.629 4.292-10.365 5.663a46 46 0 0 1-8.192 2.172c-.312.052-.438.177-.416.5.224 3.247.526 6.484 1.699 9.56.27.707.672 1.365 1.036 2.035.105.192.27.36.43.514.803.77 1.735.749 2.49-.072.863-.938 1.363-2.087 1.681-3.291.39-1.473.657-2.978.993-4.465.034-.151.15-.368.272-.403.962-.273 1.935-.51 2.906-.754.038-.01.083.015.147.028a36.3 36.3 0 0 1-1.276 6.37c-.568 1.9-1.276 3.74-2.295 5.449-.771 1.294-1.664 2.49-2.86 3.437-2.213 1.754-4.749 1.79-6.983.066-1.491-1.15-2.536-2.659-3.396-4.308-1.448-2.778-2.302-5.75-2.801-8.824-.258-1.594-.393-3.209-.548-4.817-.038-.389-.23-.414-.524-.43-2.542-.144-5.033-.556-7.406-1.513-1.645-.664-3.159-1.548-4.251-2.99-1.496-1.971-1.568-4.108-.61-6.322.88-2.028 2.326-3.623 3.977-5.04 2.968-2.55 6.382-4.334 10.004-5.754.025-.01.057-.001.148-.001"/></svg>';
	if (code == 'unicom')
		return '<svg viewBox="0 0 46 46" width="16" height="16" aria-hidden="true"><g fill="#E50017"><path d="M33.685 14.235c1.15-2.094.943-4.28-.668-6.558-2.393-1.933-4.81-2.301-7.202-1.174L22.96 9.265l-2.99-2.647c-1.91-1.196-4.142-.966-6.673.69-2.117 2.21-2.462 4.488-1.036 6.858l2.83-1.864c-.322-.828-.207-1.541.323-2.232.483-.69 1.426-.828 2.83-.368l2.025 1.818-2.048 2.209 2.439 2.485 2.324-2.232 2.232 2.209 2.785-2.624-2.255-1.956 1.633-1.887q1.934-1.035 2.831 0c.76.621.943 1.473.46 2.554l-7.8 8.054-7.778-8.03-2.854 1.863 8.215 8.676-8.283 8.744c-1.312 2.025-1.082 4.349.759 6.926 2.508 1.933 4.81 2.14 6.972.621l2.992-2.646 2.83 2.577c2.67 1.404 5.085 1.058 7.203-1.035l-2.716-1.75c-.943.438-1.91.37-2.923-.206l-1.68-1.887 2.256-1.956-2.762-2.623-2.255 2.209-2.3-2.232-2.463 2.485 2.095 2.209-2.048 1.818c-1.312.69-2.255.713-2.9.138-.759-.644-.874-1.588-.253-2.762l7.778-8.053 7.87 7.961c.667 1.197.483 2.163-.415 2.9l2.715 1.748c1.75-1.748 1.956-3.935.668-6.512l-8.146-8.582z"/><path d="m34.835 20.356-2.715-2.693-2.578 2.716 2.716 2.623-2.462 2.508 2.37 2.762 2.784-2.762 2.716-2.508-.047-.069c.53-1.105 1.427-1.68 2.67-1.749 1.311.139 1.978.76 2.025 1.75.069.966-.599 1.587-2.025 1.863-1.22-.23-2.117-.851-2.647-1.795l-2.715 2.508c1.91 2.025 3.659 3.037 5.178 2.992 3.129-.138 5.016-1.473 5.614-4.096.69-2.278.115-4.234-1.818-5.868-2.3-1.588-4.763-1.588-7.34-.023zm-18.316-.093-2.6-2.715-2.716 2.67-1.749-1.819c-2.577-1.542-5.04-1.542-7.34.023-1.91 1.611-2.531 3.59-1.841 5.869.62 2.623 2.508 3.957 5.637 4.096l-.184-3.728c-1.427-.276-2.094-.898-2.025-1.864.046-.99.69-1.61 2.025-1.749 1.22.07 2.048.69 2.393 1.818l.046.092c-.345.852-1.173 1.45-2.439 1.68l.184 3.728c1.542.023 3.268-.967 5.224-2.992l2.784 2.762 2.37-2.762-2.485-2.485z"/></g></svg>';
	if (code == 'mobile')
		return '<svg viewBox="0 0 46 46" width="16" height="16" aria-hidden="true"><path fill="#0E84C7" d="M43.848 28.039c-3.782-5.117-9.441-10.338-10.99-11.688C31.794 15.416 30.652 15 29.586 15s-2.132.493-3.045 1.273a7.5 7.5 0 0 1-.736.675c-2.233 1.948-9.187 8.494-9.365 8.675a2.88 2.88 0 0 1-1.98.831c-.659 0-1.395-.337-2.13-1.012-.483-.494-2.869-2.442-5.66-5.637a87 87 0 0 1-3.122-3.688s-.33.675-.482 1.09 0 .598.076.754c.914 1.35 5.177 6.546 10.989 11.688 1.066.935 2.208 1.351 3.274 1.351s2.131-.494 3.045-1.273c.152-.156.482-.415.736-.675 2.208-1.922 6.471-5.87 8.45-7.818.407-.416.737-.676.914-.831a2.88 2.88 0 0 1 1.98-.832c.66 0 1.396.338 2.132 1.013 1.243 1.091 3.273 3.013 5.659 5.533a87 87 0 0 1 3.121 3.688s.33-.675.483-1.169c.177-.26 0-.493-.077-.597"/><path fill="#95C122" d="M21.578 9.568C19.598 10.939 11.548 18.27 10 20.04c0 0 1.143 1.221 2.793 2.568.406.399.99.324 1.396-.15 3.123-3.067 9.446-8.552 10.258-9.2 2.387-2.02 5.18-2.17 7.719-.325C38.336 17.447 43.82 24.63 44.734 26c0 0 .152-.648.254-1.222 0 0 .076-.573-.152-1.047-5.84-8.229-11.985-13.315-14.371-14.587-2.565-1.346-5.764-1.845-8.887.424"/><path fill="#0E84C7" d="M15.263 5.307C11.383 8.494 6.302 13.249 5 14.64c0 0 .976 1.24 2.428 2.706.325.253.576.152.901-.076 3.88-3.768 8.085-7.689 10.513-9.586 4.13-3.186 8.911-3.515 13.692.253 1.778 1.391 3.33 2.782 5.582 5.16C41.02 16.284 42.897 18.99 45 22c0 0 0-.81-.25-1.872a1.5 1.5 0 0 0-.25-.733c-.401-.81-2.279-3.996-4.932-7.107-5.256-6.222-8.585-8.094-10.763-9.232-2.754-1.492-8.26-1.922-13.542 2.25m10.184 31.18C27.423 35.12 35.455 27.808 37 26.042c0 0-1.14-1.218-2.787-2.56-.405-.399-.988-.324-1.393.148-3.192 2.984-9.501 8.455-10.312 9.077-2.381 2.014-5.168 2.163-7.702.323C8.65 28.529 3.178 21.368 2.266 20c0 0-.152.646-.254 1.218 0 0-.076.572.152 1.045 5.827 8.206 11.958 13.278 14.34 14.546 2.71 1.443 5.827 1.84 8.943-.323"/><path fill="#0E84C7" d="M31.693 40.64c3.887-3.182 9.003-7.93 10.307-9.318 0 0-.978-1.237-2.433-2.701-.326-.253-.576-.152-.802.075-3.887 3.763-8.1 7.676-10.533 9.545-4.138 3.181-8.928 3.51-13.718-.253-1.78-1.388-3.335-2.777-5.592-5.15C5.962 29.705 4.107 27.004 2 24c0 0 0 .732.25 1.869.076.151.076.48.252.732.4.808 2.282 3.99 4.94 7.196 5.267 6.211 8.602 8.08 10.784 9.216 2.758 1.389 8.35 1.869 13.467-2.373"/></svg>';
	return '<svg viewBox="0 0 20 20" width="15" height="15" aria-hidden="true"><circle cx="10" cy="10" r="8" fill="none" stroke="#6B7C93" stroke-width="1.4"/><path d="M2.2 10h15.6M10 2c2.6 2.6 2.6 13.4 0 16M10 2c-2.6 2.6-2.6 13.4 0 16" fill="none" stroke="#6B7C93" stroke-width="1.2"/></svg>';
}
function query_egress(force) {
	force = force === true;
	var now = Date.now();
	if (state.egressBusy || (!force && now - state.lastEgressAt < 5000))
		return Promise.resolve();
	state.egressBusy = true;
	state.lastEgressAt = now;
	return callEgressRefresh().then(function(res) {
		state.egressBusy = false;
		if (!res || !res.ip)
			return;
		if (res.fresh === false && !state.egressRetry) {
			state.egressRetry = 1;
			setTimeout(function() { query_egress(true); }, 4000);
		}
		else if (res.fresh !== false) {
			state.egressRetry = 0;
		}
		return refresh();
	}).catch(function() {
		state.egressBusy = false;
	});
}

function copy_ip(ip) {
	var text = String(ip || '').trim();
	if (!text || text == '--')
		return;
	L.require('maofan/appfilter-widgets').then(function(W) {
		W.copy_text(text);
	});
}

function is_private_ipv4(ip) {
	var p = String(ip || '').trim().split('.');
	if (p.length != 4)
		return true;
	var a = +p[0], b = +p[1];
	if (isNaN(a) || isNaN(b))
		return true;
	if (a == 10 || a == 127 || a == 0 || a == 169)
		return true;
	if (a == 172 && b >= 16 && b <= 31)
		return true;
	if (a == 192 && b == 168)
		return true;
	if (a >= 224)
		return true;
	return false;
}

function egress_pair_row(label, ip, isp_name, isp_code, region, as, source, ip_type) {
	var val = E('b', { 'class': 'ikuai-egress-val' });
	var tip = [ip || '未获取', ip_type, source, region, as].filter(Boolean).join(' · ');
	var ip_tip = tip + '（点击复制）';
	var refresh_tip = tip + '（点击重新查询）';
	if (region)
		val.appendChild(E('span', {
			'class': 'ikuai-egress-region',
			'title': 'IP归属地：' + region
		}, [region]));
	val.appendChild(E('span', {
		'class': 'ikuai-egress-pub',
		'title': ip_tip,
		'click': function() { copy_ip(ip); }
	}, [ip || '--']));
	if (ip_type) {
		var cls = ip_type.indexOf('住宅') >= 0 ? 'is-home'
			: (ip_type.indexOf('代理') >= 0 ? 'is-proxy'
			: (ip_type.indexOf('移动') >= 0 ? 'is-mobile' : 'is-idc'));
		val.appendChild(E('span', {
			'class': 'ikuai-ip-type ' + cls,
			'title': refresh_tip,
			'click': query_egress
		}, [ip_type]));
	}
	var badge = E('span', {
		'class': 'ikuai-isp logo ' + (isp_code || 'other'),
		'title': [isp_name || '未获取运营商', ip, region, as].filter(Boolean).join(' · ') + '（点击重新查询）',
		'click': query_egress
	});
	var logo = E('span', { 'class': 'ikuai-isp-mark' });
	logo.innerHTML = isp_svg(isp_code || 'other');
	badge.appendChild(logo);
	if (isp_name)
		badge.appendChild(E('span', {}, [isp_name]));
	val.appendChild(badge);
	return E('div', { 'class': 'ikuai-kv' }, [E('span', {}, [label]), val]);
}

function render_wan(d) {
	var net = d.network || {}, k = d.kpi || {};
	var bypass = !!net.bypass;
	var mode_badge = E('span', { 'class': 'ikuai-isp ' + (bypass ? 'lan' : 'wan') }, [bypass ? 'LAN' : 'WAN']);
	var mode_text = E('span', { 'class': 'ikuai-mode-breath ' + (bypass ? 'is-lan' : 'is-wan') }, [
		E('i', { 'class': 'ikuai-mode-dot' }),
		bypass ? '旁路' : '网关'
	]);
	var wan_ip = net.wan_ip || '';
	var wan_priv = !wan_ip || is_private_ipv4(wan_ip);
	var wan_val = E('b', { 'class': wan_priv ? 'muted' : 'ok' }, [
		wan_priv ? E('span', { 'class': 'ikuai-wan-priv-tag' }, ['（内网 / 未获取公网） ']) : null,
		wan_ip || '--'
	]);

	var body = E('div', { 'class': 'ikuai-wan' }, [
		render_nat(d),
		E('div', { 'class': 'ikuai-wan-head' }, [
			E('span', { 'class': 'ikuai-dot ' + (k.online ? 'ok' : 'bad') }),
			E('b', {}, [k.online ? '已连接' : '未连接'])
		]),
		egress_pair_row('国际IP', net.intl_ip || net.egress_ip,
			net.intl_isp || net.egress_isp, net.intl_isp_code || net.egress_isp_code,
			net.intl_region || net.egress_region, net.intl_as || net.egress_as,
			net.intl_source || net.egress_source, net.intl_ip_type || net.egress_ip_type),
		egress_pair_row('国内IP', net.domestic_ip,
			net.domestic_isp, net.domestic_isp_code, net.domestic_region, '', net.domestic_source, net.domestic_ip_type),
		E('div', { 'class': 'ikuai-kv' }, [
			E('span', {}, ['部署方式']),
			E('div', { 'class': 'ikuai-mode-wrap' }, [mode_badge, mode_text])
		]),
		kv('连接类型', net.proto ? net.proto.toUpperCase() + '（' + (net.device || '--') + '）' : '--'),
		E('div', { 'class': 'ikuai-kv' }, [E('span', {}, ['WAN IP']), wan_val]),
		kv('默认网关', net.gateway || '--'),
		kv('主 DNS', (net.dns || [])[0] || '--'),
		kv('备用 DNS', (net.dns || [])[1] || '--'),
		kv('网关延迟', net.latency_ms ? net.latency_ms + ' ms' : '--')
	]);
	return card('WAN 信息', body, more_link('连接管理', 'admin/network/network'), 'ik-wan-card');
}

function render_wan_traffic(d) {
	var t = d.traffic || {}, hourly = t.hourly || [], lr = t.latest_rate || {};
	var samples = t.samples || [];
	var down = [], up = [], labels = [], unit = '单位：字节 / 小时';
	if (samples.length >= 2) {
		var wv = rate_wave(samples, false);
		down = wv.down; up = wv.up; labels = wv.labels;
		unit = '单位：字节 / 秒 · 近 3 分钟';
	} else {
		for (var i = 0; i < hourly.length; i++) {
			down.push(Number(hourly[i][1]) || 0);
			up.push(Number(hourly[i][0]) || 0);
			var h = i % 24;
			labels.push((h < 10 ? '0' : '') + h + ':00');
		}
	}
	var body = E('div', {}, [
		line_chart([
			{ name: '下行', color: 'var(--ik-blue)', values: down, fill: '.12' },
			{ name: '上行', color: 'var(--ik-green)', values: up, fill: '.10' }
		], labels, undefined, { scale: true, fmt: fmt_rate }),
		E('div', { 'class': 'ikuai-chart-foot' }, [
			E('span', {}, ['实时下行 ', E('b', {}, [fmt_rate(lr.rx)])]),
			E('span', {}, ['实时上行 ', E('b', {}, [fmt_rate(lr.tx)])]),
			E('span', {}, [unit])
		])
	]);
	return card('WAN 实时流量', body, legend([['下行速率', 'var(--ik-blue)'], ['上行速率', 'var(--ik-green)']]));
}

function sys_history_series(d, range, col) {
	var sh = d.status_history || {};
	var arr = (range == '24h') ? (sh.long || []) : (sh.recent || []);
	var vals = [], labels = [];
	for (var i = 0; i < arr.length; i++) {
		var p = arr[i];
		if (!p || p.length <= col || p[col] == null || isNaN(Number(p[col])))
			continue;
		vals.push(Number(p[col]));
		labels.push(hms(p[0]));
	}
	return { values: vals, labels: labels };
}

function render_clients(d) {
	var k = d.kpi || {}, ex = d.extras || {}, proto = ex.proto_counts || {};
	var bands = ex.wireless_bands || {};
	var wired = bands.wired != null ? bands.wired : (ex.wired_clients || 0);
	var wireless = bands.wireless != null ? bands.wireless : (ex.wireless_clients || 0);
	var ss = sys_history_series(d, '30m', 10);
	var total = ss.values, labels = ss.labels;
	if (total.length < 2) {
		total = [k.connections || 0, k.connections || 0];
		labels = ['--', '--'];
	}
	var peak = 0;
	for (var i = 0; i < total.length; i++) peak = Math.max(peak, total[i] || 0);
	var chart_max = Math.max(1, Math.ceil(peak * 1.2));
	var body = E('div', {}, [
		E('div', { 'class': 'ikuai-client-stats' }, [
			E('div', {}, [E('b', {}, [k.connections || 0]), E('span', {}, ['当前连接总数'])]),
			E('div', {}, [E('b', {}, [proto.tcp || 0]), E('span', {}, ['TCP 连接'])]),
			E('div', {}, [E('b', {}, [proto.udp || 0]), E('span', {}, ['UDP 连接'])]),
			E('div', {}, [E('b', {}, [wired]), E('span', {}, ['有线终端'])]),
			E('div', {}, [E('b', {}, [wireless]), E('span', {}, ['无线终端'])])
		]),
		line_chart([
			{ name: '会话数', color: 'var(--ik-blue)', values: total, fill: '.12' }
		], labels, 150, { max: chart_max, scale: true, fmt: function(v) { return Math.round(v) + ''; }, tip: true }),
		E('div', { 'class': 'ikuai-chart-foot' }, [
			E('span', {}, ['波形：实时会话数（近 30 分钟）']),
			E('span', {}, ['纵轴：会话数 0 ~ ' + chart_max]),
			E('span', {}, ['当前 ', E('b', {}, [k.connections || 0]), ' 个 · 悬停查看数值'])
		])
	]);
	return card('在线终端状态', body, badge('实时会话数波形', 'muted'));
}

function signal_level(dbm) {
	if (dbm == null || isNaN(dbm))
		return { text: '--', pct: 0, cls: 'muted' };
	if (dbm >= -55) return { text: dbm + ' dBm · 极强', pct: 100, cls: 'ok' };
	if (dbm >= -67) return { text: dbm + ' dBm · 良好', pct: 75, cls: 'ok' };
	if (dbm >= -75) return { text: dbm + ' dBm · 一般', pct: 50, cls: 'warn' };
	return { text: dbm + ' dBm · 较弱', pct: 25, cls: 'bad' };
}

function render_wlan(d) {
	var ex = d.extras || {}, bands = ex.wireless_bands || {};
	var wired = bands.wired != null ? bands.wired : (ex.wired_clients || 0);
	var w24 = bands['2.4g'] || 0, w5 = bands['5g'] || 0, w6 = bands['6g'] || 0, wunk = bands.unknown || 0;
	var wireless = bands.wireless != null ? bands.wireless : (ex.wireless_clients || 0);
	var signals = bands.signals || [];
	var tiles = [
		['有线用户', wired + ' 个', 'wired'],
		['2.4G 用户', w24 + ' 个', 'band'],
		['5G 用户', w5 + ' 个', 'band']
	];
	if (w6 > 0)
		tiles.push(['6G 用户', w6 + ' 个', 'band']);
	else if (wunk > 0)
		tiles.push(['其他无线', wunk + ' 个', 'band']);
	else
		tiles.push(['无线合计', wireless + ' 个', 'band']);
	var grid = E('div', { 'class': 'ikuai-wireless-stats' });
	for (var i = 0; i < tiles.length; i++)
		grid.appendChild(E('div', { 'class': 'ikuai-wireless-tile ' + tiles[i][2] }, [
			E('b', {}, [tiles[i][1]]), E('span', {}, [tiles[i][0]])
		]));
	var list = E('div', { 'class': 'ikuai-signal-list' });
	if (signals.length) {
		for (var j = 0; j < signals.length; j++) {
			var s = signals[j], lv = signal_level(s.signal);
			var band_text = (s.band || '无线').toUpperCase() == 'UNKNOWN' ? '无线' : (s.band || '无线').toUpperCase();
			list.appendChild(E('div', { 'class': 'ikuai-signal-row' }, [
				E('span', { 'class': 'ikuai-signal-name', title: s.name }, [s.name]),
				E('span', { 'class': 'ikuai-signal-band', title: (s.ssid || '未读取到 SSID') + ' · ' + band_text }, [
					E('i', { 'class': 'ikuai-signal-ssid' }, [s.ssid || '无线']),
					E('em', { 'class': 'ikuai-signal-band-tag' }, [band_text])
				]),
				E('span', { 'class': 'ikuai-signal-bar' }, [E('i', { style: 'width:' + lv.pct + '%' })]),
				E('b', { 'class': lv.cls }, [lv.text])
			]));
		}
	} else {
		list.appendChild(E('div', { 'class': 'ikuai-signal-empty' }, [
			'当前未检测到无线客户端信号 · 所有在线终端均为有线接入'
		]));
	}
	var body = E('div', { 'class': 'ikuai-wireless' }, [grid, list]);
	return card('终端状态', body, E('div', { 'class': 'fcm-card-extra' }, [
		badge('有线 ' + wired + ' · 无线 ' + wireless, 'info'),
		more_link('查看更多', URL_CLIENTS)
	]));
}

function render_accumulated(d) {
	var t = d.traffic || {}, ex = d.extras || {};
	var hourly = t.hourly || [], daily = ex.daily || [], dates = ex.dates || [];
	var is24 = state.range == '24h';
	var down = [], up = [], labels = [];
	if (is24) {
		for (var i = 0; i < hourly.length; i++) {
			down.push(Number(hourly[i][1]) || 0);
			up.push(Number(hourly[i][0]) || 0);
			var h = i % 24;
			labels.push((h < 10 ? '0' : '') + h + ':00');
		}
	} else {
		for (var j = 0; j < daily.length; j++) {
			down.push(Number(daily[j][1]) || 0);
			up.push(Number(daily[j][0]) || 0);
			labels.push((dates[j] || '').slice(5) || ('D' + (j + 1)));
		}
	}
	var sumDown = 0, sumUp = 0;
	for (var k = 0; k < down.length; k++) { sumDown += down[k]; sumUp += up[k]; }
	var tabs = E('div', { 'class': 'ikuai-tabs' });
	var opts = [['24h', '24小时'], ['7d', '7天']];
	for (var m = 0; m < opts.length; m++) {
		(function(opt) {
			tabs.appendChild(E('button', {
				'class': 'ikuai-tab ' + (state.range == opt[0] ? 'active' : ''),
				'click': function() { state.range = opt[0]; refresh(); }
			}, [opt[1]]));
		})(opts[m]);
	}
	var body = E('div', {}, [
		bar_chart(labels, down, up),
		E('div', { 'class': 'ikuai-acc-foot' }, [
			E('span', {}, ['总计 ', E('b', {}, [fmt_bytes(sumDown + sumUp)])]),
			E('span', {}, ['下行流量 ', E('b', {}, [fmt_bytes(sumDown)])]),
			E('span', {}, ['上行流量 ', E('b', {}, [fmt_bytes(sumUp)])])
		])
	]);
	var headExtra = E('div', { 'class': 'ikuai-acc-head-extra' }, [
		legend([['下行', 'var(--ik-blue)'], ['上行', 'var(--ik-green)']]),
		tabs
	]);
	return card('累计流量', body, headExtra);
}

function render_sys_history(d) {
	var s = d.status || {}, npu = s.npu || {};
	var pct = function(v) { return Math.round((Number(v) || 0) * 10) / 10 + '%'; };
	var num = function(v) { return String(Math.round(Number(v) || 0)); };
	var temp_txt = function(v) { return Math.round((Number(v) || 0) * 10) / 10 + '°C'; };
	var metrics = [
		{ key: 'cpu', name: 'CPU 使用率', col: 1, color: 'var(--ik-blue)', max: 100, fmt: pct,
		  cur: s.cpu != null ? pct(s.cpu) : '--' },
		{ key: 'memory', name: '内存占用', col: 2, color: 'var(--ik-green)', max: 100, fmt: pct,
		  cur: s.memory != null ? pct(s.memory) : '--' },
		{ key: 'disk', name: '磁盘占用', col: 3, color: 'var(--ik-orange)', max: 100, fmt: pct,
		  cur: s.disk != null ? pct(s.disk) : '--' },
		{ key: 'temp', name: 'CPU 温度', col: 4, color: 'var(--ik-red)', max: null, fmt: temp_txt,
		  cur: s.temperature != null ? temp_txt(s.temperature) : '--' },
		{ key: 'hwe', name: 'NPU 硬件加速 HWE', col: 5, color: 'var(--ik-blue)', max: 100, fmt: pct,
		  cur: npu.hwe_pct != null ? pct(npu.hwe_pct) : (npu.hwe != null ? npu.hwe + '%' : '--') },
		{ key: 'ecm', name: 'ECM 加速连接', col: 9, color: 'var(--ik-green)', max: null, fmt: num,
		  cur: npu.ecm_total != null ? num(npu.ecm_total) : '--',
		  sub: npu.ecm_total != null ? ('TCP ' + (npu.ecm_tcp || 0) + ' · UDP ' + (npu.ecm_udp || 0) + ' · 其他 ' + (npu.ecm_other || 0)) : '' }
	];
	var tabs = E('div', { 'class': 'ikuai-tabs' });
	var opts = [['30m', '近 30 分钟'], ['24h', '近 24 小时']];
	for (var t = 0; t < opts.length; t++) {
		(function(opt) {
			tabs.appendChild(E('button', {
				'class': 'ikuai-tab ' + (state.sysRange == opt[0] ? 'active' : ''),
				'click': function() { state.sysRange = opt[0]; refresh(); }
			}, [opt[1]]));
		})(opts[t]);
	}
	var extra = E('div', { 'class': 'ikuai-acc-head-extra' }, [
		E('small', { 'class': 'ikuai-sys-hist-note' }, ['历史参数 · 悬停查看数值']),
		tabs
	]);
	var grid = E('div', { 'class': 'ikuai-sys-hist-grid' });
	for (var i = 0; i < metrics.length; i++) {
		var m = metrics[i];
		var ss = sys_history_series(d, state.sysRange, m.col);
		var vals = ss.values, labels = ss.labels;
		var sampling = false;
		if (vals.length < 2) {
			var cv = m.cur == '--' ? null : parseFloat(m.cur);
			vals = cv != null && !isNaN(cv) ? [cv, cv] : [0, 0];
			labels = ['--', '--'];
			sampling = m.cur != '--';
		}
		var chart = line_chart([
			{ name: m.name, color: m.color, values: vals, fill: '.12' }
		], labels, 104, { max: m.max, scale: true, fmt: m.fmt });
		chart.setAttribute('data-metric', m.key);
		var box = E('div', { 'class': 'ikuai-sys-metric' }, [
			E('div', { 'class': 'ikuai-sys-metric-head' }, [
				E('span', {}, [E('i', { style: 'background:' + m.color }), m.name]),
				E('b', {}, [m.cur])
			]),
			chart,
			m.sub ? E('div', { 'class': 'ikuai-sys-metric-sub' }, [m.sub]) : '',
			sampling ? E('div', { 'class': 'ikuai-sys-metric-note' }, ['正在采样历史数据…']) : ''
		]);
		grid.appendChild(box);
	}
	return card('系统概览历史波形', grid, extra, 'ik-sys-hist-card');
}

function render_app_blocks(d) {
	if (!W)
		return E('div', { 'class': 'ikuai-app-blocks fcm-dash' });
	var legend = E('div', { 'class': 'fcm-legend' }, [
		E('span', {}, [E('i', { style: 'background:var(--fcm-blue)' }), '上行']),
		E('span', {}, [E('i', { style: 'background:var(--fcm-green)' }), '下行'])
	]);
	var users = (d.user_top || []).slice(0, 10);
	return E('div', { 'class': 'ikuai-app-blocks fcm-dash' }, [
		E('div', { 'class': 'fcm-two' }, [
			W.card('APP 实时分布', W.donut(d.class_durations), E('small', {}, ['按访问次数归类'])),
			W.card('用户流量 Top10', W.user_top(users), card_extra('', URL_APPFILTER, '查看更多'))
		]),
		W.table_card(users, { title: '设备流量 Top10', limit: 10, extra: more_link('查看更多', URL_APPFILTER) }),
		W.card('正在访问', W.app_row(d.active_apps), card_extra('按访问记录统计', URL_APPFILTER, '查看更多')),
		E('div', { 'class': 'ikuai-app-pair' }, [
			W.frequent_apps_card(d.frequent_apps || [], more_link('查看更多', URL_APPFILTER)),
			W.frequent_card(d.frequent_domains || [], d.frequent_apps || [], d.user_top || [], more_link('查看更多', URL_APPFILTER))
		])
	]);
}

function render_content() {
	var d = state.data || {};
	var parts = [
		render_topbar(d),
		E('div', { 'class': 'ikuai-grid ik-top' }, [render_overview(d), render_interfaces(d), render_net_probe_card(d), render_wan(d)]),
		render_sys_history(d),
		E('div', { 'class': 'ikuai-grid ik-2' }, [render_wan_traffic(d), render_accumulated(d)]),
		E('div', { 'class': 'ikuai-grid ik-2' }, [render_clients(d), render_wlan(d)]),
		render_app_blocks(d),
		E('div', { 'class': 'ikuai-foot' }, [
			E('span', {}, ['数据来源：MaoFan Telemetry + ' + ((d.source && d.source.feature_rules) || 0) + ' 条域名特征规则 + OAF']),
			E('span', {}, ['自动刷新：3 秒 · 最近更新 ' + (state.last_update || '--:--:--')])
		])
	];
	return E('div', { 'class': 'mf-dashboard maf-appfilter ikuai-home' }, parts);
}

function refresh() {
	return callDashboard().then(function(res) {
		state.data = res || {};
		state.last_update = now_hms();
		var node = render_content();
		if (state.container && state.container.parentNode)
			state.container.parentNode.replaceChild(node, state.container);
		state.container = node;
	}).catch(function(err) {
		ui.showNotification('无法读取系统概览数据：' + err, 'error');
	});
}

return view.extend({
	load: function() {
		return Promise.all([callDashboard(), L.require('maofan/appfilter-widgets')]);
	},
	render: function(data) {
		ensureCss();
		W = (data && data[1]) || null;
		// Defer settings modal off the first-paint critical path; #settings fallback in theme.js covers early clicks
		setTimeout(function() {
			try {
				var sm = L.require('maofan/settings-modal');
				if (sm && typeof sm.then === 'function') sm.then(function(m) { m.attach(); });
				else if (sm) sm.attach();
			} catch (e) {}
		}, 350);
		state.data = (data && data[0]) || {};
		state.last_update = now_hms();
		state.container = render_content();
		poll.add(function() { return refresh(); }, 3);
		setTimeout(function() { query_egress(true); }, 300);
		setInterval(function() { query_egress(false); }, 20000);
		setTimeout(function() { run_net_probe(); }, 450);
		setInterval(function() { run_net_probe(); }, 60000);
		return state.container;
	},
	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
