'use strict';
import * as fs from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';

const MAX_LIST = 200;
const MAX_URL = 512;
const MAX_PAGE = 1000;
const MAX_PAGE_SIZE = 200;
const PROC_CLIENT = '/proc/net/af_client';
const PROC_CONN = '/proc/net/af_conn';
const PROC_VISIT = '/proc/net/af_visit';
const SYS_ENABLE = '/proc/sys/oaf/enable';
const EMMC_CACHE = '/tmp/maofan-emmc-health.json';
const EMMC_TTL = 300;
const CHANNEL_CACHE = '/tmp/maofan-channel-cache.json';

const bus = connect();
const cfg = cursor();

function call(obj, method, args) {
	try {
		return bus.call(obj, method, args ?? {});
	} catch (e) {
		return null;
	}
}

function read_file(path) {
	try {
		return fs.readfile(path);
	} catch (e) {
		return null;
	}
}

function trim_str(v) {
	if (v == null)
		return '';
	return trim('' + v);
}

function is_nan_num(v) {
	return ('' + v) == 'NaN';
}

function clamp_int(v, fallback, min, max) {
	let n = +v;
	if (n == null || is_nan_num(n))
		return fallback;
	n = int(n);
	if (n < min)
		return min;
	if (n > max)
		return max;
	return n;
}

function norm_mac(v) {
	return lc(trim_str(v));
}

function parse_lines(raw) {
	if (!raw)
		return [];
	let out = [];
	for (let line in split(raw, '\n')) {
		line = trim_str(line);
		if (line != '')
			push(out, line);
	}
	return out;
}

function tokens(line, limit) {
	let out = [];
	let i = 0;
	let n = length(line);
	while (i < n && length(out) < limit) {
		while (i < n && (substr(line, i, 1) == ' ' || substr(line, i, 1) == '\t' || substr(line, i, 1) == '\r'))
			i++;
		if (i >= n)
			break;
		let start = i;
		while (i < n && substr(line, i, 1) != ' ' && substr(line, i, 1) != '\t' && substr(line, i, 1) != '\r')
			i++;
		push(out, substr(line, start, i - start));
	}
	return out;
}

function safe_url(v) {
	let s = trim_str(v);
	if (s == '' || s == 'none' || s == '-')
		return '';
	if (length(s) > MAX_URL)
		s = substr(s, 0, MAX_URL);
	return s;
}

function parse_proc_visits() {
	let lines = parse_lines(read_file(PROC_VISIT));
	let out = [];
	for (let i = 1; i < length(lines) && length(out) < MAX_LIST; i++) {
		let t = tokens(lines[i], 3);
		if (length(t) < 2)
			continue;
		let mac = norm_mac(t[0]);
		let appid = +t[1];
		if (mac == '' || is_nan_num(appid))
			continue;
		push(out, {
			mac: mac,
			app_id: appid,
			url: safe_url(length(t) > 2 ? t[2] : ''),
			source: 'proc'
		});
	}
	return out;
}

function parse_proc_clients() {
	let lines = parse_lines(read_file(PROC_CLIENT));
	let out = {};
	for (let i = 1; i < length(lines) && length(out) < MAX_LIST; i++) {
		let t = tokens(lines[i], 6);
		if (length(t) < 6)
			continue;
		let mac = norm_mac(t[1]);
		if (mac == '')
			continue;
		out[mac] = {
			id: +t[0],
			mac: mac,
			ip: t[2],
			ipv6: t[3],
			up_rate: +t[4] || 0,
			down_rate: +t[5] || 0
		};
	}
	return out;
}

function parse_proc_conns() {
	let lines = parse_lines(read_file(PROC_CONN));
	let out = [];
	for (let i = 1; i < length(lines) && length(out) < MAX_LIST; i++) {
		let t = tokens(lines[i], 10);
		if (length(t) < 10)
			continue;
		push(out, {
			id: +t[0],
			src_ip: t[1],
			dst_ip: t[2],
			src_port: +t[3],
			dst_port: +t[4],
			protocol: t[5],
			app_id: +t[6],
			drop: +t[7],
			inactive: +t[8],
			total_pkts: +t[9]
		});
	}
	return out;
}

function build_app_names(class_resp) {
	let names = {};
	let groups = [];
	let list = class_resp?.class_list ?? [];
	for (let grp in list) {
		let cname = trim_str(grp?.name);
		let apps = [];
		for (let entry in (grp?.app_list ?? [])) {
			let parts = split('' + entry, ',');
			let appid = +parts[0];
			let appname = trim_str(length(parts) > 1 ? parts[1] : '');
			if (!is_nan_num(appid) && appname != '') {
				names['' + appid] = { name: appname, class: cname };
				push(apps, { id: appid, name: appname });
			}
		}
		push(groups, { name: cname, apps: apps });
	}
	return { names: names, groups: groups };
}

function app_meta(names, appid) {
	let key = '' + (appid ?? 0);
	if (key == '0' || key == 'undefined')
		return { name: '', class: '' };
	return names[key] ?? { name: '', class: '' };
}

function normalize_clients(users_resp, dev_resp, proc_clients) {
	let out = [];
	if (users_resp?.data?.list) {
		for (let u in users_resp.data.list) {
			let mac = norm_mac(u?.mac);
			if (mac == '')
				continue;
			let pc = proc_clients[mac] ?? {};
			push(out, {
				mac: mac,
				ip: trim_str(u?.ip ?? pc.ip),
				ipv6: trim_str(u?.ipv6 ?? pc.ipv6),
				hostname: trim_str(u?.hostname),
				nickname: trim_str(u?.nickname),
				online: u?.online ? 1 : 0,
				active: u?.active ? 1 : 0,
				app_id: +u?.app_id || 0,
				app: trim_str(u?.app),
				url: safe_url(u?.url),
				up_rate: +u?.up_rate || +pc.up_rate || 0,
				down_rate: +u?.down_rate || +pc.down_rate || 0,
				today_up_bytes: +u?.today_up_bytes || 0,
				today_down_bytes: +u?.today_down_bytes || 0,
				today_active_minutes: +u?.today_active_minutes || 0,
				applist: u?.applist ?? []
			});
		}
	}
	else if (dev_resp?.devlist) {
		for (let d in dev_resp.devlist) {
			let mac = norm_mac(d?.mac);
			if (mac == '')
				continue;
			let pc = proc_clients[mac] ?? {};
			push(out, {
				mac: mac,
				ip: trim_str(d?.ip ?? pc.ip),
				ipv6: trim_str(d?.ipv6 ?? pc.ipv6),
				hostname: trim_str(d?.hostname),
				nickname: trim_str(d?.nickname),
				online: d?.online ? 1 : 0,
				active: 0,
				app_id: 0,
				app: '',
				url: '',
				up_rate: +pc.up_rate || 0,
				down_rate: +pc.down_rate || 0,
				today_up_bytes: 0,
				today_down_bytes: 0,
				today_active_minutes: 0,
				applist: d?.applist ?? []
			});
		}
	}
	else {
		for (let mac, pc in proc_clients) {
			push(out, {
				mac: mac,
				ip: trim_str(pc.ip),
				ipv6: trim_str(pc.ipv6),
				hostname: '',
				nickname: '',
				online: 1,
				active: 0,
				app_id: 0,
				app: '',
				url: '',
				up_rate: +pc.up_rate || 0,
				down_rate: +pc.down_rate || 0,
				today_up_bytes: 0,
				today_down_bytes: 0,
				today_active_minutes: 0,
				applist: []
			});
		}
	}
	return out;
}

function normalize_visit_item(item, names, mac_override) {
	let appid = +item?.app_id || +item?.id || +item?.appid || 0;
	let meta = app_meta(names, appid);
	let appname = trim_str(item?.appname ?? item?.app ?? item?.name ?? meta.name);
	let cls = trim_str(item?.class ?? meta.class);
	let url = safe_url(item?.url);
	let lt = +item?.lt || +item?.latest_time || +item?.end_time || 0;
	let ft = +item?.ft || +item?.first_time || +item?.start_time || 0;
	let tt = +item?.tt || +item?.total_time || +item?.duration || 0;
	if (lt > 0 && ft > 0 && tt <= 0)
		tt = lt - ft;
	return {
		mac: norm_mac(item?.mac ?? mac_override),
		hostname: trim_str(item?.hostname),
		app_id: appid,
		app: appname,
		class: cls,
		url: url,
		action: +item?.act ?? +item?.action ?? 0,
		online: item?.online ? 1 : 0,
		first_time: ft,
		latest_time: lt,
		total_time: tt,
		source: item?.source ?? 'ubus'
	};
}

function collect_snapshot(args) {
	let status = call('appfilter', 'get_oaf_status', {})?.data ?? {};
	let enabled = (+status?.enable || +status?.config_enable || +read_file(SYS_ENABLE) || 0) == 1;
	let users_resp = call('appfilter', 'get_all_users', { flag: 3, page: 1, page_size: 100 });
	let dev_resp = call('appfilter', 'dev_list', {});
	let class_resp = call('appfilter', 'class_list', {});
	let active_resp = call('appfilter', 'get_active_app_records', { page: 1, page_size: 50 });
	let visit_resp = call('appfilter', 'dev_visit_list', { page: 1, page_size: 50 });
	let class_time_resp = call('appfilter', 'app_class_visit_time', {});
	let visit_time_resp = call('appfilter', 'dev_visit_time', {});

	let proc_clients = parse_proc_clients();
	let proc_visits = parse_proc_visits();
	let proc_conns = parse_proc_conns();
	let names_info = build_app_names(class_resp);
	let names = names_info.names;
	let clients = normalize_clients(users_resp, dev_resp, proc_clients);

	for (let c in clients) {
		let meta = app_meta(names, c.app_id);
		if (c.app == '' && meta.name != '')
			c.app = meta.name;
		c.class = meta.class;
	}

	let active_apps = [];
	for (let a in (active_resp?.list ?? []))
		push(active_apps, normalize_visit_item(a, names));
	if (length(active_apps) == 0) {
		for (let v in (visit_resp?.list ?? []))
			push(active_apps, normalize_visit_item(v, names, visit_resp?.mac));
	}

	let history = [];
	for (let v in (visit_resp?.list ?? []))
		push(history, normalize_visit_item(v, names, visit_resp?.mac));
	for (let v in proc_visits)
		push(history, normalize_visit_item(v, names));

	history = filter(history, item => item.app_id > 0 || item.url != '' || item.latest_time > 0);
	history = slice(history, 0, MAX_LIST);

	let class_time = [];
	let ct = class_time_resp?.class_list ?? visit_time_resp?.class_list ?? [];
	for (let c in ct) {
		push(class_time, {
			type: +c?.type || 0,
			name: trim_str(c?.name),
			visit_time: +c?.visit_time || 0
		});
	}

	let visit_time = [];
	for (let v in (visit_time_resp?.list ?? [])) {
		let meta = app_meta(names, v?.id);
		push(visit_time, {
			app_id: +v?.id || 0,
			name: trim_str(v?.name ?? meta.name),
			class: meta.class,
			total_time: +v?.t || 0
		});
	}

	let url_count = 0;
	for (let h in history) {
		if (h.url != '')
			url_count++;
	}

	return {
		available: !!(status?.version || status?.engine_status || users_resp || dev_resp || length(history) > 0),
		enabled: enabled,
		engine: {
			version: trim_str(status?.version),
			engine_version: trim_str(status?.engine_version),
			kernel_version: trim_str(status?.kernel_version),
			engine_status: +status?.engine_status || 0,
			feature_mode: enabled ? 'fanchmwrt-enhanced-or-oaf' : 'disabled'
		},
		counts: {
			clients: length(clients),
			active_apps: length(active_apps),
			history: length(history),
			url_records: url_count,
			proc_conns: length(proc_conns),
			classes: length(names_info.groups)
		},
		clients: clients,
		active_apps: slice(active_apps, 0, MAX_LIST),
		history: history,
		class_time: slice(class_time, 0, MAX_LIST),
		visit_time: slice(visit_time, 0, MAX_LIST),
		proc_conns: proc_conns,
		class_groups: names_info.groups,
		updated: time()
	};
}

function collect_status() {
	let status = call('appfilter', 'get_oaf_status', {})?.data ?? {};
	let sys_enable = +read_file(SYS_ENABLE) || 0;
	return {
		available: !!(status?.version || status?.engine_status),
		enabled: (+status?.enable || +status?.config_enable || sys_enable) == 1,
		sys_enable: sys_enable,
		status: status,
		proc_files: {
			af_client: read_file(PROC_CLIENT) != null,
			af_conn: read_file(PROC_CONN) != null,
			af_visit: read_file(PROC_VISIT) != null
		}
	};
}

function collect_visit_list(args) {
	let page = clamp_int(args?.page, 1, 1, MAX_PAGE);
	let page_size = clamp_int(args?.page_size, 20, 1, MAX_PAGE_SIZE);
	let mac = norm_mac(args?.mac);
	let class_resp = call('appfilter', 'class_list', {});
	let names = build_app_names(class_resp).names;
	let items = [];

	let ubus_resp = mac != ''
		? call('appfilter', 'dev_visit_list', { mac: mac, page: page, page_size: page_size })
		: call('appfilter', 'dev_visit_list', { page: page, page_size: page_size });
	for (let v in (ubus_resp?.list ?? []))
		push(items, normalize_visit_item(v, names, ubus_resp?.mac ?? mac));

	for (let v in parse_proc_visits())
		push(items, normalize_visit_item(v, names));

	if (mac != '')
		items = filter(items, item => item.mac == mac);

	items = sort(items, (a, b) => (b?.latest_time || 0) - (a?.latest_time || 0));
	let total = length(items);
	let start = (page - 1) * page_size;
	return {
		total: total,
		page: page,
		page_size: page_size,
		total_pages: max(1, int((total + page_size - 1) / page_size)),
		list: slice(items, start, start + page_size)
	};
}

function collect_class_list() {
	let class_resp = call('appfilter', 'class_list', {});
	return {
		available: !!class_resp,
		class_list: class_resp?.class_list ?? [],
		is_factory: !!class_resp?.is_factory
	};
}

/* ---- FanchmWrt-style dashboard aggregation (user-space DPI fallback) ---- */

const FEATURE_CFG = '/etc/appfilter/feature.cfg';
const DNS_HISTORY_FILE = '/tmp/maofan-dns-history.json';
const DNS_LOG_CMD = "logread | grep -F 'query[A]' | grep -v -F 'in-addr.arpa' | grep -v -F 'ip6.arpa' | grep -v -F 'from 127.0.0.1' | tail -400";
const APP_GLYPHS = {
	'微博': '微', 'QQ': 'Q', '微信': '微', '腾讯视频': '腾', '支付宝': '支',
	'淘宝': '淘', '抖音': '抖', '抖音短视频': '抖', '百度': '百', '哔哩哔哩': 'B', '京东': '京',
	'工商银行': '工', '百度网盘': '云', 'AppStore': 'A', '网易大神': '网'
};
const EXTRA_HOSTS = [
	{ needle: 'qq.com', app_id: 1001, name: 'QQ', class: '聊天' },
	{ needle: 'weixin.qq.com', app_id: 1002, name: '微信', class: '聊天' },
	{ needle: 'icbc.com.cn', app_id: 8060, name: '工商银行', class: '常用网站' },
	{ needle: 'douyin.com', app_id: 3001, name: '抖音短视频', class: '视频' }
];

function read_proc(cmd) {
	let f = null;
	try {
		f = fs.popen(cmd);
	} catch (e) {
		return '';
	}
	if (!f)
		return '';
	let out = '';
	for (let i = 0; i < 64; i++) {
		let chunk = null;
		try {
			chunk = f.read(8192);
		} catch (e) {
			break;
		}
		if (chunk == null || chunk == '')
			break;
		out += chunk;
		if (length(out) >= 262144)
			break;
	}
	return out;
}

function parse_feature_map() {
	let raw = read_file(FEATURE_CFG) ?? '';
	let cur_class = '';
	let names = {};
	let hosts = [];
	for (let line in parse_lines(raw)) {
		if (substr(line, 0, 7) == '#class ') {
			let p = tokens(line, 6);
			cur_class = trim_str(p[3] ?? p[2] ?? '');
			continue;
		}
		if (substr(line, 0, 1) == '#' || substr(line, 0, 1) == '$')
			continue;
		let m = match(line, /^([0-9]+)\s+([^:\[]+):\[(.*)\]$/);
		if (!m)
			continue;
		let app_id = +m[1];
		let name = trim_str(m[2]);
		let sig = m[3];
		names[app_id] = { name: name, class: cur_class };
		for (let part in split(sig, ',')) {
			let f = split(part, ';');
			let host = trim_str(f[3] ?? '');
			if (length(host) >= 3 && !match(host, /^[0-9.:*\-]+$/)) {
				push(hosts, {
					needle: lc(host), app_id: app_id,
					name: name, class: cur_class
				});
			}
		}
	}
	for (let e in EXTRA_HOSTS)
		push(hosts, e);
	return { names: names, hosts: hosts };
}

function match_app_by_domain(domain, fmap) {
	let d = lc(trim_str(domain));
	if (d == '')
		return null;
	let best = null;
	for (let h in fmap.hosts) {
		if (index(d, h.needle) >= 0) {
			if (best == null || length(h.needle) > length(best.needle))
				best = h;
		}
	}
	return best;
}

const SYSLOG_MONTHS = {
	Jan: '01', Feb: '02', Mar: '03', Apr: '04', May: '05', Jun: '06',
	Jul: '07', Aug: '08', Sep: '09', Oct: '10', Nov: '11', Dec: '12'
};

function parse_syslog_stamp(line) {
	let t = tokens(line, 5);
	if (length(t) < 5 || !SYSLOG_MONTHS[t[1]])
		return '';
	return t[4] + '-' + SYSLOG_MONTHS[t[1]] + '-' + (length(t[2]) == 1 ? '0' + t[2] : t[2]) + ' ' + t[3];
}

function sync_dns_history(fmap, ip_to_mac) {
	let state = {};
	let raw_state = read_file(DNS_HISTORY_FILE) ?? '';
	if (raw_state != '') {
		try {
			let obj = json(raw_state);
			if (type(obj) == 'object')
				state = obj;
		} catch (e) {}
	}
	let items = (type(state.items) == 'array') ? state.items : [];
	let prev_seq = +state.last_seq || 0;
	let last_stamp = trim_str(state.last_stamp ?? '');
	let seen = {};
	if (type(state.seen) == 'array')
		for (let k in state.seen)
			seen[k] = true;
	/* Keep the previous second's fingerprints across idle polls, otherwise a
	 * poll with no new lines would wipe the de-dup cursor and re-count them. */
	let fresh_seen = (type(state.seen) == 'array') ? state.seen : [];
	let max_seq = 0;
	let raw = read_proc(DNS_LOG_CMD);
	let now = time();
	let cutoff = now - 86400;
	for (let line in parse_lines(raw)) {
		let m = match(line, /query\[A\][ \t]+([^ \t]+)[ \t]+from[ \t]+([0-9a-fA-F.:]+)/);
		if (!m)
			continue;
		let domain = lc(trim_str(m[1]));
		let ip = trim_str(m[2]);
		if (ip == '127.0.0.1' || ip == '::1' || match(domain, /\.in-addr\.arpa$|\.ip6\.arpa$/))
			continue;
		let stamp = parse_syslog_stamp(line);
		let sm = match(line, /dnsmasq\[[0-9]+\]:[ \t]+([0-9]+)[ \t]+/);
		let seq = sm ? +sm[1] : 0;
		let key = stamp + '|' + seq + '|' + domain + '|' + ip;
		/* dnsmasq/logd restarts reset the query sequence to 1, so a monotonic
		 * seq cursor would silently discard every new record forever. Use the
		 * syslog timestamp plus a per-second line fingerprint instead. */
		if (stamp != '') {
			if (stamp < last_stamp || (stamp == last_stamp && seen[key]))
				continue;
			if (stamp > last_stamp) {
				last_stamp = stamp;
				seen = {};
				fresh_seen = [];
			}
		} else if (seq > 0 && seq <= prev_seq) {
			continue;
		}
		if (seq > max_seq)
			max_seq = seq;
		seen[key] = true;
		push(fresh_seen, key);
		let hit = match_app_by_domain(domain, fmap);
		push(items, {
			ts: now,
			ip: ip,
			mac: ip_to_mac[ip] ?? '',
			domain: domain,
			app_id: hit ? +hit.app_id : 0,
			app: hit ? hit.name : '',
			class: hit ? hit.class : ''
		});
	}
	let kept = [];
	for (let it in items) {
		if (+it?.ts >= cutoff)
			push(kept, it);
	}
	if (length(kept) > 3000)
		kept = slice(kept, length(kept) - 3000);
	if (length(fresh_seen) > 3000)
		fresh_seen = slice(fresh_seen, length(fresh_seen) - 3000);
	try {
		fs.writefile(DNS_HISTORY_FILE, sprintf('%J', {
			last_seq: max_seq || prev_seq,
			last_stamp: last_stamp,
			seen: fresh_seen,
			items: kept
		}));
	} catch (e) {}
	return kept;
}

function parse_dns_queries(fmap, ip_to_mac) {
	let items = sync_dns_history(fmap, ip_to_mac);
	let out = [];
	let seen = {};
	for (let it in items) {
		let mac = trim_str(it?.mac ?? '');
		let domain = lc(trim_str(it?.domain ?? ''));
		if (domain == '')
			continue;
		let ts = +it?.ts || time();
		let key = mac + '|' + domain;
		if (seen[key]) {
			out[seen[key] - 1].count += 1;
			if (ts > out[seen[key] - 1].latest_time)
				out[seen[key] - 1].latest_time = ts;
			continue;
		}
		seen[key] = length(out) + 1;
		push(out, {
			mac: mac,
			ip: trim_str(it?.ip ?? ''),
			domain: domain,
			url: domain,
			app_id: +it?.app_id || 0,
			app: trim_str(it?.app ?? ''),
			class: trim_str(it?.class ?? ''),
			count: 1,
			ts: ts,
			latest_time: ts,
			source: 'dns'
		});
	}
	return out;
}

function build_ip_mac_map(snap, proc_clients) {
	let map = {};
	for (let c in (snap?.clients ?? []))
		map[trim_str(c?.ip)] = norm_mac(c?.mac);
	for (let c in (proc_clients ?? [])) {
		if (c?.ip && c?.mac)
			map[trim_str(c.ip)] = norm_mac(c.mac);
	}
	let leases = read_file('/tmp/dhcp.leases') ?? '';
	for (let line in parse_lines(leases)) {
		let p = tokens(line, 6);
		if (length(p) >= 3 && p[2] != '*')
			map[trim_str(p[2])] = norm_mac(p[1]);
	}
	for (let line in parse_lines(read_proc('ip -6 neigh show') ?? '')) {
		let m = match(line, /^([0-9a-fA-F:.]+)\s+.*\s+lladdr\s+([0-9a-fA-F:]{17})/);
		if (m)
			map[lc(m[1])] = norm_mac(m[2]);
	}
	for (let line in parse_lines(read_proc('ip -4 neigh show') ?? '')) {
		let m = match(line, /^([0-9.]+)\s+.*\s+lladdr\s+([0-9a-fA-F:]{17})/);
		if (m)
			map[trim_str(m[1])] = norm_mac(m[2]);
	}
	return map;
}

function parse_conntrack_proto() {
	let proto = { tcp: 0, udp: 0, other: 0 };
	for (let line in parse_lines(read_file('/proc/net/nf_conntrack') ?? '')) {
		let t = tokens(line, 4);
		if (length(t) < 3)
			continue;
		let p = lc(t[2]);
		if (p == 'tcp') proto.tcp += 1;
		else if (p == 'udp') proto.udp += 1;
		else proto.other += 1;
	}
	return proto;
}

function host_of_url(v) {
	let s = lc(trim_str(v));
	if (s == '')
		return '';
	let m = match(s, /^https?:\/\/([^\/:]+)/);
	if (m)
		return m[1];
	let p = split(s, '/');
	s = p[0];
	if (length(split(s, ':')) == 2)
		s = split(s, ':')[0];
	return s;
}

function fmt_bytes(n) {
	let v = +n || 0;
	if (v < 0)
		v = 0;
	return v;
}

const LOGIN_EVENT_FILE = '/tmp/maofan-login-event.json';

function fmt_epoch(sec) {
	return trim_str(read_proc('date -d @' + int(sec) + " '+%Y-%m-%d %H:%M:%S'"));
}

function parse_stamp_epoch(stamp) {
	return +trim_str(read_proc("date -d '" + stamp + "' +%s"));
}

function collect_system_events() {
	let best = { stamp: '', user: '', from: '', source: '' };
	let ssh_newest = null;
	let persistent = {};

	// Web login event written by LuCI dispatcher on successful authentication
	let ev_raw = read_file(LOGIN_EVENT_FILE) ?? '';
	if (ev_raw != '') {
		try {
			let obj = json(ev_raw);
			if (type(obj) == 'object') {
				persistent = obj;
				if (+obj.time > 0) {
					let stamp = fmt_epoch(obj.time);
					if (stamp != '' && stamp > best.stamp)
						best = { stamp: stamp, user: trim_str(obj.user ?? 'root'), from: trim_str(obj.ip ?? ''), source: 'Web' };
				}
			}
		} catch (e) {}
	}

	// SSH (dropbear) and Web (LuCI) login lines from syslog
	let login_raw = read_proc("logread | grep -E 'Password auth succeeded|luci: accepted login' | tail -40") ?? '';
	for (let line in parse_lines(login_raw)) {
		let stamp = parse_syslog_stamp(line);
		if (stamp == '')
			continue;
		let m = match(line, /Password auth succeeded for '([^']+)' from ([0-9a-fA-F.:]+)/);
		let src = 'SSH';
		if (!m) {
			m = match(line, /luci: accepted login on [^ ]+ for ([^ ]+) from ([0-9a-fA-F.:]+)/);
			src = 'Web';
		}
		if (!m)
			continue;
		if (stamp > best.stamp)
			best = { stamp: stamp, user: m[1], from: m[2], source: src };
		if (src == 'SSH' && (!ssh_newest || stamp > ssh_newest.stamp))
			ssh_newest = { stamp: stamp, user: m[1], from: m[2], source: 'SSH' };
	}

	// Persist latest SSH login so syslog rotation cannot erase it
	let pstamp = persistent.stamp ?? (persistent.time > 0 ? fmt_epoch(persistent.time) : '');
	if (ssh_newest && ssh_newest.stamp > pstamp) {
		let epoch = parse_stamp_epoch(ssh_newest.stamp);
		if (epoch > 0) {
			try {
				fs.writefile(LOGIN_EVENT_FILE, sprintf('%J', {
					time: epoch, stamp: ssh_newest.stamp,
					user: ssh_newest.user, ip: ssh_newest.from, source: 'SSH'
				}));
			} catch (e) {}
		}
	}

	let btime = 0;
	for (let line in parse_lines(read_file('/proc/stat') ?? '')) {
		let m = match(line, /^btime\s+([0-9]+)/);
		if (m)
			btime = +m[1];
	}
	let last_boot = '';
	if (btime > 0)
		last_boot = fmt_epoch(btime);
	return {
		last_login: best.stamp,
		last_login_user: best.user,
		last_login_from: best.from,
		last_login_source: best.source,
		last_boot: last_boot,
		last_boot_epoch: btime
	};
}

function short_model(model, fallback) {
	let s = trim_str(model ?? '');
	if (s == '')
		return fallback || 'OpenWrt 路由器';
	// Drop corporate prefixes like "VMware, Inc. " or "FanchmWrt, Inc. "
	let cleaned = s;
	let parts = split(s, ',');
	if (length(parts) > 1) {
		let first = lc(trim_str(parts[0]));
		let second = lc(trim_str(parts[1] ?? ''));
		if (index(first, 'inc') >= 0 || index(first, 'corp') >= 0 || index(first, 'ltd') >= 0 ||
		    match(second, /^(inc|corp|ltd|co)\.?/))
			cleaned = trim_str(join(' ', slice(parts, 1)));
	}
	let tokens = split(cleaned, ' ');
	// Prefer a recognizable hardware model token (e.g. AK1800Pro, MT7981, IPQ6018)
	for (let t in tokens) {
		let bare = trim_str(t);
		if (length(bare) >= 4 && match(bare, /^[A-Za-z0-9.-]+$/) && match(bare, /[A-Za-z]/) && match(bare, /[0-9]/))
			return bare;
	}
	// Otherwise keep concise vendor + model words
	let words = [];
	for (let t in tokens) {
		let bare = trim_str(t);
		if (bare == '')
			continue;
		if (match(lc(bare), /^(inc\.?|corp\.?|ltd\.?|co\.?)$/))
			continue;
		push(words, bare);
		if (length(words) >= 3)
			break;
	}
	return length(words) ? join(' ', words) : cleaned;
}

function is_private_ipv4(ip) {
	let s = trim_str(ip ?? '');
	let p = split(s, '.');
	if (length(p) != 4)
		return true;
	let a = +p[0], b = +p[1];
	if (a != a || b != b)
		return true;
	if (a == 10 || a == 127 || a == 0 || a == 169)
		return true;
	if (a == 172 && b >= 16 && b <= 31)
		return true;
	if (a == 192 && b == 168)
		return true;
	if (a == 100 && b >= 64 && b <= 127)
		return true;
	return false;
}

function guess_isp(ip) {
	let s = trim_str(ip ?? '');
	if (s == '' || is_private_ipv4(s))
		return { name: '局域网', logo: 'LAN', code: 'lan' };
	let a = +split(s, '.')[0], b = +split(s, '.')[1];
	if ((a == 202 && (b == 96 || b == 97 || b == 98 || b == 99)) || a == 218 || a == 221 || a == 113 || a == 114)
		return { name: '中国电信', logo: '中国电信', code: 'telecom' };
	if (a == 27 || a == 111 || a == 123 || a == 125 || a == 58 || a == 110 || a == 112)
		return { name: '中国联通', logo: '中国联通', code: 'unicom' };
	if (a == 117 || a == 120 || a == 211 || a == 223)
		return { name: '中国移动', logo: '中国移动', code: 'mobile' };
	if (a == 202 && b == 112)
		return { name: '教育网', logo: '教育网', code: 'edu' };
	return { name: '宽带运营商', logo: 'ISP', code: 'other' };
}

function collect_wan_ident(wan) {
	let uci_isp = trim_str(cfg.get('maofan', 'main', 'isp_name') ?? '');
	let uci_pub = trim_str(cfg.get('maofan', 'main', 'public_ip') ?? '');
	let ip = uci_pub != '' ? uci_pub : trim_str(wan?.ip ?? '');
	let isp = guess_isp(ip);
	if (uci_isp != '')
		isp = { name: uci_isp, logo: uci_isp, code: 'custom' };
	return {
		public_ip: is_private_ipv4(ip) ? '' : ip,
		isp: isp.name,
		isp_logo: isp.logo,
		isp_code: isp.code,
		bypass: !!wan?.bypass
	};
}

const EGRESS_CACHE = '/tmp/maofan-egress.json';
const DOMESTIC_CACHE = '/tmp/maofan-domestic-egress.json';

function classify_ip_type(j) {
	if (!j || trim_str(j.status ?? '') != 'success')
		return '';
	let s = lc(trim_str(trim_str(j.isp ?? '') + ' ' + trim_str(j.org ?? '') + ' ' + trim_str(j.as ?? '')));
	if (j.proxy == true)
		return '代理IP';
	let cloud = /amazon|aws|google cloud|gcp|azure|aliyun|alibaba cloud|tencent cloud|huawei cloud|digitalocean|hetzner|ovh|vultr|linode|oracle|ibm cloud|cloudflare|equinix|contabo|leaseweb|rackspace|softlayer|upcloud|scaleway/;
	let bgp = /anycast|bgp|broadcast|tier.?1|backbone|cogent|arelion|telia|level ?3|lumen|hurricane electric|ntt|tata|gtt|pccw|zayo/;
	let residential = /chinanet|unicom|cucc|cmcc|cmnet|cernet|china telecom|china mobile|中国电信|中国联通|中国移动|教育网/;
	if (j.hosting == true) {
		if (match(s, cloud))
			return '云端IDC';
		if (match(s, bgp))
			return '广播IDC';
		return '原生IDC';
	}
	if (j.mobile == true)
		return '移动网络';
	if (match(s, residential))
		return '原生住宅';
	if (match(s, cloud))
		return '云端IDC';
	if (match(s, bgp))
		return '广播IDC';
	return trim_str(j.isp ?? '') != '' ? '宽带IP' : '';
}

function curl_read_text(cmd, max_bytes) {
	let p = fs.popen(cmd, 'r');
	let out = p ? trim_str(p.read(max_bytes || 4096) ?? '') : '';
	if (p)
		p.close();
	return out;
}

function curl_read_json(cmd, max_bytes) {
	let out = curl_read_text(cmd, max_bytes);
	if (out == '')
		return null;
	try { return json(out); } catch (e) {}
	return null;
}

function query_ip_details(ip) {
	return curl_read_json(sprintf('/usr/bin/curl -4 -fsS --connect-timeout 2 --max-time 4 "http://ip-api.com/json/%s?fields=status,isp,org,as,asnum,mobile,proxy,hosting,query,regionName,city&lang=zh-CN" 2>/dev/null', ip), 2048);
}

/* Overseas IP-egress judges (HTTPS, no key, global infrastructure).
 * They are queried through the local proxy first when one is available, so the
 * international IP row reflects the overseas route instead of the domestic one. */
const INTL_IP_SOURCES = [
	{ name: 'ipinfo.io', url: 'https://ipinfo.io/json' },
	{ name: 'ipwho.is', url: 'https://ipwho.is/' },
	{ name: 'ifconfig.me', url: 'https://ifconfig.me/all.json' },
	{ name: 'icanhazip.com', url: 'https://icanhazip.com' }
];

function push_unique(list, val) {
	for (let i = 0; i < length(list); i++)
		if (list[i] == val)
			return;
	push(list, val);
}

/* Prefer a local SOCKS5 proxy egress (PassWall / HomeProxy / OpenClash / etc.).
 * UCI override: uci set maofan.main.intl_proxy_port=1080 (0 = force direct). */
function intl_proxy_candidates() {
	let list = [];
	let manual = trim_str(cfg.get('maofan', 'main', 'intl_proxy_port') ?? '');
	if (manual == '0' || manual == 'direct') {
		push(list, '');
		return list;
	}
	if (manual != '' && manual != 'auto') {
		if (index(manual, ':') >= 0)
			push(list, 'socks5h://' + manual);
		else {
			let n = +manual;
			if (n == n && n > 0 && n < 65536)
				push(list, sprintf('socks5h://127.0.0.1:%d', n));
		}
		push(list, '');
		return list;
	}
	if (trim_str(cfg.get('passwall', '@global[0]', 'enabled') ?? '') == '1'
		&& trim_str(cfg.get('passwall', '@global[0]', 'socks_enabled') ?? '') == '1')
		push_unique(list, sprintf('socks5h://127.0.0.1:%d', +cfg.get('passwall', '@global[0]', 'node_socks_port') || 1070));
	let hn = trim_str(cfg.get('homeproxy', 'config', 'main_node') ?? '');
	if (hn != '' && hn != 'nil')
		push_unique(list, sprintf('socks5h://127.0.0.1:%d', +cfg.get('homeproxy', 'infra', 'mixed_port') || 5330));
	for (let p in [7890, 1080])
		push_unique(list, sprintf('socks5h://127.0.0.1:%d', p));
	let trimmed = [];
	for (let i = 0; i < length(list) && i < 3; i++)
		push(trimmed, list[i]);
	push(trimmed, '');
	return trimmed;
}

/* Normalize ipinfo.io / ipwho.is / ifconfig.me / ip-api.com into one shape for
 * classify_ip_type() and isp_from_text(). */
function normalize_intl_json(j) {
	if (!j || type(j) != 'object')
		return null;
	let ip = trim_str(j.ip ?? j.query ?? j.ip_addr ?? '');
	let parts = split(ip, '.');
	if (length(parts) != 4)
		return null;
	let ok = true;
	for (let i = 0; i < 4; i++) {
		let n = +parts[i];
		if (parts[i] == '' || n != n || n < 0 || n > 255)
			ok = false;
	}
	if (!ok)
		return null;
	let conn = j?.connection;
	let sec = j?.security;
	let as = trim_str(j.as ?? '');
	let isp = trim_str(j.isp ?? '');
	let org = trim_str(j.org ?? '');
	let mobile = j.mobile == true;
	let proxy = j.proxy == true;
	let hosting = j.hosting == true;
	let asnum = j.asnum ?? j.asn ?? 0;
	if (conn && type(conn) == 'object') {
		if (isp == '')
			isp = trim_str(conn.isp ?? '');
		if (org == '')
			org = trim_str(conn.org ?? '');
		let ctype = lc(trim_str(conn.type ?? ''));
		if (index(ctype, 'mobile') >= 0)
			mobile = true;
		if (index(ctype, 'host') >= 0 || index(ctype, 'cloud') >= 0)
			hosting = true;
		if (as == '' && conn.asn)
			as = sprintf('AS%s %s', conn.asn, org || isp);
		if (asnum == 0)
			asnum = conn.asn ?? 0;
	}
	if (as == '' && org != '')
		as = org;
	if (sec && type(sec) == 'object') {
		if (sec.proxy == true)
			proxy = true;
		if (sec.hosting == true)
			hosting = true;
	}
	if (as == '' && isp != '')
		as = isp;
	return {
		status: 'success',
		query: ip,
		isp: isp,
		org: org,
		as: as,
		asnum: asnum,
		mobile: mobile,
		proxy: proxy,
		hosting: hosting,
		country: trim_str(j.country ?? j.country_code ?? ''),
		regionName: trim_str(j.regionName ?? j.region ?? ''),
		city: trim_str(j.city ?? '')
	};
}

function query_intl_ip() {
	let proxies = intl_proxy_candidates();
	for (let pi = 0; pi < length(proxies); pi++) {
		let px = proxies[pi];
		let px_arg = px != '' ? sprintf(' --proxy "%s"', px) : '';
		/* Proxy hops only try the two full JSON judges to stay fast. */
		let limit = px != '' ? 2 : length(INTL_IP_SOURCES);
		for (let si = 0; si < limit; si++) {
			let src = INTL_IP_SOURCES[si];
			let cmd = sprintf('/usr/bin/curl -4 -fsS%s --connect-timeout 2 --max-time 3 "%s" 2>/dev/null', px_arg, src.url);
			let j = src.name == 'icanhazip.com'
				? { ip: curl_read_text(cmd, 256) }
				: curl_read_json(cmd, 4096);
			let n = normalize_intl_json(j);
			if (n)
				return { data: n, source: src.name + (px != '' ? '(proxy)' : '') };
		}
	}
	return null;
}

function ensure_ip_type(entry, cache_path) {
	if (!entry || trim_str(entry.ip ?? '') == '' || trim_str(entry.ip_type ?? '') != '' || is_private_ipv4(entry.ip))
		return entry;
	let j = query_ip_details(entry.ip);
	entry.ip_type = classify_ip_type(j) || '宽带IP';
	try { fs.writefile(cache_path, sprintf('%J', entry)); } catch (e) {}
	return entry;
}

function isp_from_text(text) {
	let s = lc(trim_str(text ?? ''));
	if (index(s, 'chinanet') >= 0 || index(s, 'telecom') >= 0 || index(s, '中国电信') >= 0 || index(s, '电信') >= 0)
		return { name: '中国电信', logo: '中国电信', code: 'telecom' };
	if (index(s, 'unicom') >= 0 || index(s, 'cucc') >= 0 || index(s, 'china169') >= 0 || index(s, '中国联通') >= 0 || index(s, '联通') >= 0)
		return { name: '中国联通', logo: '中国联通', code: 'unicom' };
	if (index(s, 'mobile') >= 0 || index(s, 'cmcc') >= 0 || index(s, 'cmnet') >= 0 || index(s, '中国移动') >= 0 || index(s, '移动') >= 0)
		return { name: '中国移动', logo: '中国移动', code: 'mobile' };
	if (index(s, 'cernet') >= 0 || index(s, '教育网') >= 0)
		return { name: '教育网', logo: '教育网', code: 'edu' };
	return {};
}

/* Only map Chinese carrier brands for CN results so overseas ISPs such as
 * "T-Mobile" are never mislabeled as 中国移动. */
function intl_known_isp(j) {
	let country = lc(trim_str(j?.country ?? ''));
	if (country != '' && country != 'cn' && country != 'china')
		return {};
	let known = isp_from_text(trim_str(j?.as ?? ''));
	if (!known.name)
		known = isp_from_text(trim_str(j?.isp ?? '') + ' ' + trim_str(j?.org ?? ''));
	return known;
}

function collect_egress_info(nat) {
	let raw = trim_str(read_file(EGRESS_CACHE));
	let j = null;
	if (raw != '') {
		try { j = json(raw); } catch (e) {}
	}
	if (j && type(j) == 'object' && trim_str(j.ip ?? '') != '' && (+j.time || 0) > 0) {
		return {
			ip: trim_str(j.ip),
			isp: trim_str(j.isp ?? '') || '宽带运营商',
			isp_logo: trim_str(j.isp_logo ?? '') || 'ISP',
			isp_code: trim_str(j.isp_code ?? '') || 'other',
			ip_type: trim_str(j.ip_type ?? ''),
			region: trim_str(j.region ?? ''),
			as: trim_str(j.as ?? ''),
			source: trim_str(j.source ?? 'http'),
			time: +j.time
		};
	}
	let sip = trim_str(nat?.public_ip ?? '');
	if (sip != '' && !is_private_ipv4(sip)) {
		let g = guess_isp(sip);
		return {
			ip: sip, isp: g.name, isp_logo: g.logo, isp_code: g.code,
			ip_type: '宽带IP', region: '', as: '', source: 'stun', time: +nat?.time || 0
		};
	}
	return { ip: '', isp: '', isp_logo: '', isp_code: '', region: '', as: '', source: '', time: 0 };
}

function collect_domestic_egress(nat) {
	let raw = trim_str(read_file(DOMESTIC_CACHE));
	let j = null;
	if (raw != '') {
		try { j = json(raw); } catch (e) {}
	}
	if (j && type(j) == 'object' && trim_str(j.ip ?? '') != '' && (+j.time || 0) > 0) {
		let g = guess_isp(trim_str(j.ip));
		return {
			ip: trim_str(j.ip),
			isp: trim_str(j.isp ?? '') || g.name,
			isp_logo: trim_str(j.isp_logo ?? '') || g.logo,
			isp_code: trim_str(j.isp_code ?? '') || g.code,
			ip_type: trim_str(j.ip_type ?? ''),
			region: trim_str(j.region ?? ''),
			source: trim_str(j.source ?? 'domestic'),
			time: +j.time
		};
	}
	let sip = trim_str(nat?.public_ip ?? '');
	if (sip != '' && !is_private_ipv4(sip)) {
		let g = guess_isp(sip);
		return {
			ip: sip, isp: g.name, isp_logo: g.logo, isp_code: g.code,
			ip_type: '宽带IP', region: '', source: 'stun', time: +nat?.time || 0
		};
	}
	return { ip: '', isp: '', isp_logo: '', isp_code: '', region: '', source: '', time: 0 };
}

/* Compact Chinese region label: 广东省 + 深圳市 -> 广东 深圳. */
function compact_region_name(s) {
	s = trim_str(s ?? '');
	if (s == '')
		return '';
	const specials = {
		'内蒙古自治区': '内蒙古', '广西壮族自治区': '广西', '西藏自治区': '西藏',
		'宁夏回族自治区': '宁夏', '新疆维吾尔自治区': '新疆',
		'香港特别行政区': '香港', '澳门特别行政区': '澳门', '台湾省': '台湾'
	};
	if (specials[s])
		return specials[s];
	return replace(s, /(省|市)$/, '');
}

function format_region(region, city) {
	let r = compact_region_name(region);
	let c = compact_region_name(city);
	if (r == '')
		return c;
	if (c == '' || c == r)
		return r;
	return r + ' ' + c;
}

function query_egress_ip() {
	let intl = query_intl_ip();
	let j = intl ? intl.data : null;
	let dout = curl_read_text('/usr/bin/curl -4 -fsS --connect-timeout 2 --max-time 4 "http://ip.3322.net" 2>/dev/null', 256);
	let res = { ip: '', isp: '', isp_logo: '', isp_code: '', ip_type: '', region: '', as: '', source: '', time: 0 };
	let ok_intl = false;
	if (j && j.status == 'success' && trim_str(j.query ?? '') != '') {
		let known = intl_known_isp(j);
		let fallback = guess_isp(trim_str(j.query));
		ok_intl = true;
		let name = known.name || trim_str(j.isp ?? '') || trim_str(j.org ?? '') || fallback.name;
		res = {
			ip: trim_str(j.query),
			isp: name,
			isp_logo: known.logo || name,
			isp_code: known.code || (fallback.code != 'lan' ? fallback.code : 'other'),
			ip_type: classify_ip_type(j) || '宽带IP',
			region: format_region(j.regionName, j.city),
			as: trim_str(j.as ?? ''),
			source: intl.source,
			time: time()
		};
	}
	let det = null;
	let prev = collect_egress_info(null);
	let prev_dom = collect_domestic_egress(null);
	if (res.ip != '') {
		/* ip-api zh-CN supplies the localized province/city for both rows. */
		if (!is_private_ipv4(res.ip)) {
			det = query_ip_details(res.ip);
			if (det && det.status == 'success') {
				let lr = format_region(det.regionName, det.city);
				if (lr != '')
					res.region = lr;
			}
		}
		/* Keep the last Chinese label when the lookup transiently fails. */
		if ((!(det && det.status == 'success') || res.region == '')
			&& prev.ip == res.ip && prev.region != '')
			res.region = prev.region;
		try { fs.writefile(EGRESS_CACHE, sprintf('%J', res)); } catch (e) {}
	}
	else {
		let cached = prev;
		if (cached.ip != '') {
			res = cached;
			if (res.region == '' && !is_private_ipv4(res.ip)) {
				det = query_ip_details(res.ip);
				if (det && det.status == 'success')
					res.region = format_region(det.regionName, det.city);
				if (res.region == '' && prev_dom.ip == res.ip && prev_dom.region != '')
					res.region = prev_dom.region;
			}
		}
	}
	let dparts = split(dout, '.');
	let dip = '';
	if (length(dparts) == 4) {
		let ok = true;
		for (let i = 0; i < 4; i++) {
			let n = +dparts[i];
			if (dparts[i] == '' || n != n || n < 0 || n > 255)
				ok = false;
		}
		if (ok)
			dip = dout;
	}
	let ok_dom = true;
	if (dip != '' && !is_private_ipv4(dip)) {
		let dj = (det && det.status == 'success' && dip == trim_str(det.query ?? ''))
			? det
			: ((j && j.status == 'success' && dip == trim_str(j.query ?? '')) ? j : query_ip_details(dip));
		let g = guess_isp(dip);
		let dknown = dj && dj.status == 'success'
			? (isp_from_text(trim_str(dj.as ?? '')) || isp_from_text(trim_str(dj.isp ?? '') + ' ' + trim_str(dj.org ?? '')))
			: {};
		let dtype = classify_ip_type(dj);
		let dregion = format_region(dj?.regionName ?? '', dj?.city ?? '');
		if ((dj == j || !(dj && dj.status == 'success')) && prev_dom.ip == dip && prev_dom.region != '')
			dregion = prev_dom.region;
		let dres = {
			ip: dip,
			isp: dknown.name || trim_str(dj?.isp ?? '') || g.name,
			isp_logo: dknown.logo || g.logo,
			isp_code: dknown.code || g.code,
			ip_type: dtype || (g.code == 'lan' ? '' : '宽带IP'),
			region: dregion,
			source: 'ip.3322.net', time: time()
		};
		try { fs.writefile(DOMESTIC_CACHE, sprintf('%J', dres)); } catch (e) {}
		res.domestic = dres;
		ok_dom = !!(dj && dj.status == 'success');
	}
	res.fresh = ok_intl && ok_dom;
	return res;
}

const SYS_HISTORY_FILE = '/tmp/maofan-sys-history.json';
const PROBE_CACHE = '/tmp/maofan-net-probe.json';
const PROBE_TARGETS = [
	{ name: '百度', host: 'www.baidu.com' },
	{ name: '腾讯', host: 'www.qq.com' },
	{ name: '阿里', host: 'www.taobao.com' },
	{ name: 'Google', host: 'www.google.com' },
	{ name: 'Facebook', host: 'www.facebook.com' },
	{ name: 'OpenAI', host: 'api.openai.com' },
	{ name: 'Telegram', host: 'api.telegram.org' },
	{ name: 'TikTok', host: 'www.tiktok.com' }
];

function collect_probes() {
	let raw = trim_str(read_file(PROBE_CACHE));
	let j = null;
	if (raw != '') {
		try { j = json(raw); } catch (e) {}
	}
	let hist = (j && type(j) == 'object' && type(j.history) == 'object') ? j.history : {};
	let by_host = {};
	if (j && type(j) == 'object' && type(j.items) == 'array') {
		for (let i = 0; i < length(j.items); i++) {
			let it = j.items[i];
			if (it && it.host)
				by_host[it.host] = it;
		}
	}
	let out = [];
	for (let i = 0; i < length(PROBE_TARGETS); i++) {
		let t = PROBE_TARGETS[i];
		let it = by_host[t.host] || {};
		let arr = type(hist[t.host]) == 'array' ? hist[t.host] : [];
		let series = [];
		for (let k = 0; k < length(arr); k++)
			if (type(arr[k]) == 'object')
				push(series, { ms: +arr[k].ms || 0, ok: !!arr[k].ok });
		if (length(series) > 12)
			series = slice(series, length(series) - 12);
		// Keep the newest bar in sync with the displayed latency/status
		if (length(series) > 0)
			series[length(series) - 1] = { ms: +it.ms || 0, ok: !!it.ok };
		else
			push(series, { ms: +it.ms || 0, ok: !!it.ok });
		push(out, {
			name: t.name, host: t.host,
			ms: +it.ms || 0, ok: !!it.ok,
			history: series
		});
	}
	return out;
}

function probe_once(hosts, limit) {
	let cmd = 'sh -c \'p=$$; ';
	for (let i = 0; i < length(hosts); i++) {
		cmd += sprintf('(/usr/bin/curl -o /dev/null -sS -w "%%{http_code} %%{time_connect}" --connect-timeout %d --max-time %d "https://%s" 2>/dev/null || echo "000 0") > /tmp/maofan-probe-$p-%d & ', limit, limit + 1, hosts[i], i);
	}
	cmd += 'wait; ';
	for (let i = 0; i < length(hosts); i++) {
		cmd += sprintf('cat /tmp/maofan-probe-$p-%d; echo; rm -f /tmp/maofan-probe-$p-%d; ', i, i);
	}
	cmd += '\'';
	let out = '';
	let p = fs.popen(cmd, 'r');
	if (p) {
		out = trim_str(p.read(4096) ?? '');
		p.close();
	}
	return split(out, '\n');
}

function run_probes() {
	let hosts = [], names = [];
	for (let i = 0; i < length(PROBE_TARGETS); i++) {
		push(hosts, PROBE_TARGETS[i].host);
		push(names, PROBE_TARGETS[i].name);
	}
	let prev_raw = trim_str(read_file(PROBE_CACHE));
	let prev = null;
	if (prev_raw != '') {
		try { prev = json(prev_raw); } catch (e) {}
	}
	let hist = (prev && type(prev) == 'object' && type(prev.history) == 'object') ? prev.history : {};
	let lines = probe_once(hosts, 2);
	let items = [];
	for (let i = 0; i < length(hosts); i++) {
		let parts = split(trim_str(lines[i] ?? ''), ' ');
		let code = trim_str(parts[0] ?? '000');
		let conn = +parts[1] || 0;
		let ok = code != '000' && conn > 0;
		push(items, {
			name: names[i], host: hosts[i],
			ms: ok ? int(conn * 1000 + 0.5) : 0,
			ok: ok
		});
	}
	let retry = [];
	for (let i = 0; i < length(items); i++)
		if (!items[i].ok)
			push(retry, i);
	if (length(retry) > 0) {
		let hosts2 = [];
		for (let k = 0; k < length(retry); k++)
			push(hosts2, hosts[retry[k]]);
		let lines2 = probe_once(hosts2, 1);
		for (let k = 0; k < length(retry); k++) {
			let idx = retry[k];
			let parts = split(trim_str(lines2[k] ?? ''), ' ');
			let code = trim_str(parts[0] ?? '000');
			let conn = +parts[1] || 0;
			if (code != '000' && conn > 0) {
				items[idx].ms = int(conn * 1000 + 0.5);
				items[idx].ok = true;
			}
		}
	}
	for (let i = 0; i < length(items); i++) {
		let key = items[i].host;
		let arr = type(hist[key]) == 'array' ? hist[key] : [];
		push(arr, { ms: items[i].ms, ok: items[i].ok });
		if (length(arr) > 12)
			arr = slice(arr, length(arr) - 12);
		hist[key] = arr;
	}
	try { fs.writefile(PROBE_CACHE, sprintf('%J', { items: items, history: hist, time: time() })); } catch (e) {}
	return items;
}

function ssid_band_key(text) {
	let s = lc(trim_str(text ?? ''));
	if (index(s, '6g') >= 0 || index(s, '6 ghz') >= 0 || index(s, '6ghz') >= 0)
		return '6g';
	if (index(s, '2.4g') >= 0 || index(s, '2.4ghz') >= 0 || index(s, '2.4 ghz') >= 0 || index(s, '2g') >= 0)
		return '2.4g';
	if (index(s, '5g') >= 0 || index(s, '5ghz') >= 0 || index(s, '5 ghz') >= 0)
		return '5g';
	return '';
}

function iface_band_key(f) {
	let k = ssid_band_key(f?.ssid ?? '');
	if (k != '')
		return k;
	k = ssid_band_key((f?.band ?? '') + ' ' + (f?.hwmode ?? '') + ' ' + (f?.channel ?? ''));
	if (k != '')
		return k;
	let b = lc(trim_str(f?.band ?? ''));
	if (b == '5g' || b == 'a' || b == 'ac' || b == 'ax')
		return '5g';
	if (b == '2.4g' || b == '2g' || b == 'b' || b == 'g' || b == 'n')
		return '2.4g';
	if (b == '6g')
		return '6g';
	return '';
}

function unquote_uci(v) {
	let s = trim_str(v ?? '');
	if (length(s) >= 2 && substr(s, 0, 1) == "'" && substr(s, length(s) - 1, 1) == "'")
		return substr(s, 1, length(s) - 2);
	return s;
}

function parse_wireless_ssids() {
	let raw = trim_str(read_file('/etc/config/wireless') ?? '');
	let lines = split(raw, '\n');
	let ifaces = [], devs = {};
	let cur_iface = null, cur_dev = null;
	for (let i = 0; i < length(lines); i++) {
		let line = trim_str(lines[i]);
		if (line == '' || index(line, '#') == 0)
			continue;
		let p = split(line, /\s+/);
		if (p[0] == 'config') {
			cur_iface = null;
			cur_dev = null;
			let name = unquote_uci(p[2] ?? '');
			if (p[1] == 'wifi-iface') {
				cur_iface = { ssid: '', device: name, band: '', hwmode: '', channel: '' };
				push(ifaces, cur_iface);
			}
			else if (p[1] == 'wifi-device') {
				cur_dev = { band: '', hwmode: '', channel: '' };
				devs[name] = cur_dev;
			}
			continue;
		}
		if (p[0] != 'option')
			continue;
		let k = p[1] ?? '';
		let v = unquote_uci(p[2] ?? '');
		if (cur_iface) {
			if (k == 'ssid') cur_iface.ssid = v;
			else if (k == 'device') cur_iface.device = v;
			else if (k == 'band') cur_iface.band = v;
			else if (k == 'hwmode') cur_iface.hwmode = v;
			else if (k == 'channel') cur_iface.channel = v;
		}
		else if (cur_dev) {
			if (k == 'band') cur_dev.band = v;
			else if (k == 'hwmode') cur_dev.hwmode = v;
			else if (k == 'channel') cur_dev.channel = v;
		}
	}
	for (let j = 0; j < length(ifaces); j++) {
		let f = ifaces[j];
		let d = devs[f.device] ?? {};
		if (f.band == '') f.band = d.band ?? '';
		if (f.hwmode == '') f.hwmode = d.hwmode ?? '';
		if (f.channel == '') f.channel = d.channel ?? '';
	}
	return { ifaces: ifaces, devs: devs };
}

function pick_client_ssid(c, key, wcfg) {
	let direct = trim_str(c?.wireless?.ssid ?? c?.ssid ?? '');
	if (direct != '')
		return direct;
	let ifname = lc(trim_str(c?.wireless?.ifname ?? c?.ifname ?? c?.access ?? ''));
	let ifaces = wcfg.ifaces ?? [];
	for (let i = 0; i < length(ifaces); i++) {
		let dev = lc(trim_str(ifaces[i].device ?? ''));
		if (dev != '' && ifname != '' && index(ifname, dev) >= 0 && ifaces[i].ssid != '')
			return ifaces[i].ssid;
	}
	for (let j = 0; j < length(ifaces); j++) {
		if (ifaces[j].ssid != '' && iface_band_key(ifaces[j]) == key)
			return ifaces[j].ssid;
	}
	if (length(ifaces) == 1)
		return trim_str(ifaces[0].ssid ?? '');
	return '';
}

function collect_wireless_bands(clients, radios) {
	let bands = { '2.4g': 0, '5g': 0, '6g': 0, 'unknown': 0 };
	let wired = 0;
	let signals = [];
	let wcfg = parse_wireless_ssids();
	let ssids = { '2.4g': '', '5g': '', '6g': '', all: [] };
	for (let i = 0; i < length(wcfg.ifaces ?? []); i++) {
		let f = wcfg.ifaces[i];
		if (f.ssid == '')
			continue;
		let bk = iface_band_key(f);
		if (bk != '' && ssids[bk] == '')
			ssids[bk] = f.ssid;
		if (index(ssids.all, f.ssid) < 0)
			push(ssids.all, f.ssid);
	}
	for (let c in (clients ?? [])) {
		let access = lc(trim_str(c?.access ?? ''));
		let w = c?.wireless ?? null;
		let signal = c?.signal != null ? +c.signal : null;
		let is_wifi = !!w || index(access, '无线') >= 0 || index(access, 'wi-fi') >= 0 || index(access, 'wifi') >= 0 || (signal != null && signal < 0);
		if (!is_wifi) {
			wired += 1;
			continue;
		}
		let band_raw = type(w) == 'object' ? (w?.band ?? w?.frequency ?? '') : (w != null ? '' + w : '');
		let band = lc(trim_str(band_raw)) + ' ' + access;
		let key = 'unknown';
		if (index(band, '6g') >= 0 || index(band, '6 ghz') >= 0 || index(band, '6ghz') >= 0)
			key = '6g';
		else if (index(band, '5g') >= 0 || index(band, '5 ghz') >= 0 || index(band, '5ghz') >= 0)
			key = '5g';
		else if (index(band, '2.4g') >= 0 || index(band, '2.4 ghz') >= 0 || index(band, '2.4ghz') >= 0 || index(band, '2g') >= 0)
			key = '2.4g';
		bands[key] += 1;
		if (length(signals) < 8) {
			let quality = null;
			if (signal != null) {
				quality = int((signal + 90) * 100 / 60);
				if (quality < 0) quality = 0;
				if (quality > 100) quality = 100;
			}
			push(signals, {
				name: trim_str(c?.name ?? c?.mac ?? ''),
				mac: trim_str(c?.mac ?? ''),
				band: key,
				ssid: pick_client_ssid(c, key, wcfg),
				signal: signal,
				quality: quality
			});
		}
	}
	let total = bands['2.4g'] + bands['5g'] + bands['6g'] + bands.unknown;
	return {
		wired: wired,
		wireless: total,
		'2.4g': bands['2.4g'],
		'5g': bands['5g'],
		'6g': bands['6g'],
		unknown: bands.unknown,
		signals: signals,
		ssids: ssids,
		has_radio: length(radios ?? []) > 0 || total > 0
	};
}

function collect_target_platform(snap) {
	let raw = trim_str(read_file('/etc/openwrt_release'));
	let m = match(raw, /DISTRIB_TARGET=['"]?([^"'\n]+)/);
	if (m && m[1] != '')
		return m[1];
	let arch = trim_str(snap?.board?.arch ?? '');
	if (arch != '')
		return arch;
	let p = fs.popen('uname -m', 'r');
	if (p) {
		let out = trim_str(p.read(128) ?? '');
		p.close();
		if (out != '')
			return out;
	}
	return '';
}

function collect_cpu_arch(snap) {
	let raw = trim_str(read_file('/proc/cpuinfo'));
	let model = '', freq = '', cpu_cores = 0, threads = 0;
	for (let line in split(raw, '\n')) {
		let m = match(line, /^model name[ \t]*:[ \t]*(.+)$/);
		if (m && model == '')
			model = trim_str(m[1]);
		m = match(line, /^cpu MHz[ \t]*:[ \t]*([0-9.]+)/);
		if (m && freq == '')
			freq = m[1];
		m = match(line, /^cpu cores[ \t]*:[ \t]*([0-9]+)/);
		if (m && cpu_cores == 0)
			cpu_cores = +m[1];
		if (match(line, /^processor[ \t]*:/))
			threads++;
	}
	if (!cpu_cores)
		cpu_cores = +snap?.cpu_cores || threads || 1;
	if (!threads)
		threads = +snap?.cpu_cores || cpu_cores || 1;
	if (model == '')
		model = trim_str(snap?.board?.model ?? '');
	let out = model;
	if (cpu_cores > 0 && threads > 0)
		out += ' x ' + cpu_cores + 'C ' + threads + 'T';
	if (freq != '')
		out += ' (' + freq + 'MHz)';
	else if (+snap?.cpu_freq_mhz > 0)
		out += ' (' + snap.cpu_freq_mhz + 'MHz)';
	return trim_str(out);
}

function collect_wireless_capability() {
	let phys = [];
	try { phys = fs.lsdir('/sys/class/ieee80211') ?? []; } catch (e) {}
	if (length(phys) > 0)
		return true;
	let nets = [];
	try { nets = fs.lsdir('/sys/class/net') ?? []; } catch (e) {}
	for (let name in nets) {
		if (match('' + name, /^(wlan|wifi|wlp|ath|ra)[0-9]/i))
			return true;
	}
	try {
		if (length(fs.glob('/sys/class/net/*/wireless')) > 0)
			return true;
	} catch (e) {}
	let wr = read_file('/proc/net/wireless') ?? '';
	for (let line in split(wr, '\n')) {
		let m = match(line, /^\s*([A-Za-z0-9_.:-]+)\s*:\s*[0-9]+\s+([0-9.]+)/);
		if (m && m[1] != 'lo' && +m[2] > 0)
			return true;
	}
	let uci_wifi = read_file('/etc/config/wireless') ?? '';
	if (match(uci_wifi, /config\s+wifi-device\b/))
		return true;
	return false;
}

function nat_label(type, has_public) {
	if (type == 'open') return ['NAT0', '公网直连', 'open'];
	if (type == 'full-cone') return ['NAT1', '全锥形', 'nat1'];
	if (type == 'restricted') return ['NAT2', '受限锥形', 'nat2'];
	if (type == 'port-restricted') return ['NAT3', '端口受限锥形', 'nat3'];
	if (type == 'symmetric') return ['NAT4', '对称形', 'nat4'];
	if (has_public) return ['NAT?', '已获取公网', 'unknown'];
	return ['', '未检测', 'idle'];
}

function parse_ecm_counts(raw) {
	let out = { tcp: 0, udp: 0, other: 0, total: 0 };
	if (type(raw) == 'object' && raw != null) {
		out.tcp = +raw.tcp || 0;
		out.udp = +raw.udp || 0;
		out.other = +raw.other || 0;
		out.total = +raw.total || (out.tcp + out.udp + out.other);
		return out;
	}
	let s = trim_str(raw ?? '');
	let mt = match(s, /tcp\s+([0-9]+)/);
	let mu = match(s, /udp\s+([0-9]+)/);
	let mo = match(s, /other\s+([0-9]+)/);
	let ma = match(s, /total\s+([0-9]+)/);
	out.tcp = mt ? +mt[1] : 0;
	out.udp = mu ? +mu[1] : 0;
	out.other = mo ? +mo[1] : 0;
	out.total = ma ? +ma[1] : (out.tcp + out.udp + out.other);
	return out;
}

function collect_npu_info(snap) {
	// Read debugfs on every dashboard call so HWE/ECM refresh at the same 3s
	// cadence as CPU and memory, even when the MaoFan snapshot cache is stale.
	let hwe = null, ecm = null;
	let hwe_lines = split(trim_str(read_file('/sys/kernel/debug/qca-nss-drv/stats/cpu_load_ubi') ?? ''), '\n');
	let cols = split(trim_str(hwe_lines[5] ?? ''), /\s+/);
	if (cols[1] != null && cols[1] != '')
		hwe = cols[1];
	let ecm_raw = trim_str(read_file('/sys/kernel/debug/ecm/ecm_db/connection_count_simple') ?? '');
	if (ecm_raw != '')
		ecm = ecm_raw;
	let cached = snap?.npu ?? null;
	if (hwe == null && cached && cached.hwe != null)
		hwe = cached.hwe;
	if (ecm == null && cached && cached.ecm != null)
		ecm = cached.ecm;
	if (hwe != null || ecm != null) {
		let hm = match(trim_str('' + (hwe ?? '')), /([0-9.]+)/);
		let ec = parse_ecm_counts(ecm);
		return {
			hwe: hwe, ecm: ecm,
			hwe_pct: hm ? +hm[1] : null,
			ecm_tcp: ec.tcp, ecm_udp: ec.udp, ecm_other: ec.other, ecm_total: ec.total
		};
	}
	return cached;
}

function num_or_null(v) {
	if (v == null || v == '')
		return null;
	let n = +v;
	return is_nan_num(n) ? null : n;
}

function merge_sample(prev, sample) {
	// Keep the committed sample timestamp so the 8s/280s cadence is never reset
	// by 3s dashboard refreshes that only update the newest values.
	return [
		prev[0], sample[1], sample[2], sample[3], sample[4], sample[5],
		sample[6], sample[7], sample[8], sample[9], sample[10]
	];
}

function collect_status_history(status, connections) {
	// [ts, cpu%, mem%, disk%, temp°C, hwe%, ecm_tcp, ecm_udp, ecm_other, ecm_total, sessions]
	let ts = time();
	let npu = status?.npu ?? {};
	let sample = [
		ts,
		num_or_null(status?.cpu),
		num_or_null(status?.memory),
		num_or_null(status?.disk),
		num_or_null(status?.temperature),
		num_or_null(npu.hwe_pct),
		num_or_null(npu.ecm_tcp),
		num_or_null(npu.ecm_udp),
		num_or_null(npu.ecm_other),
		num_or_null(npu.ecm_total),
		num_or_null(connections)
	];
	let cache = null;
	let raw = trim_str(read_file(SYS_HISTORY_FILE) ?? '');
	if (raw != '') {
		try { cache = json(raw); } catch (e) {}
	}
	let recent = (cache && type(cache.recent) == 'array') ? cache.recent : [];
	let long = (cache && type(cache.long) == 'array') ? cache.long : [];
	let clean = [];
	for (let i = 0; i < length(recent); i++) {
		let p = recent[i];
		if (type(p) == 'array' && length(p) >= 11 && +p[0] > 0)
			push(clean, p);
	}
	recent = clean;
	clean = [];
	for (let j = 0; j < length(long); j++) {
		let q = long[j];
		if (type(q) == 'array' && length(q) >= 11 && +q[0] > 0)
			push(clean, q);
	}
	long = clean;
	let last_recent = length(recent) > 0 ? recent[length(recent) - 1] : null;
	if (last_recent && ts - (+last_recent[0] || 0) < 8)
		recent[length(recent) - 1] = merge_sample(last_recent, sample);
	else
		push(recent, sample);
	while (length(recent) > 180)
		recent = slice(recent, length(recent) - 180);
	let last_long = length(long) > 0 ? long[length(long) - 1] : null;
	if (last_long && ts - (+last_long[0] || 0) < 280)
		long[length(long) - 1] = merge_sample(last_long, sample);
	else
		push(long, sample);
	while (length(long) > 288)
		long = slice(long, length(long) - 288);
	try { fs.writefile(SYS_HISTORY_FILE, sprintf('%J', { recent: recent, long: long, updated: ts })); } catch (e) {}
	return { recent: recent, long: long, updated: ts };
}

function collect_cloud_status() {
	// ZeroTier-backed cloud management status:
	// not installed -> red, installed but disabled/unjoined -> yellow, enabled & joined -> green.
	if (read_file('/etc/init.d/zerotier') == null && read_file('/usr/bin/zerotier-cli') == null)
		return { state: 'missing', label: '云管未安装' };
	let enabled = trim_str(read_proc('/etc/init.d/zerotier enabled >/dev/null 2>&1 && echo 1')) == '1';
	if (!enabled)
		return { state: 'off', label: '云管未接入' };
	let joined = trim_str(read_proc("zerotier-cli listnetworks 2>/dev/null | grep -q ' OK ' && echo 1")) == '1';
	if (!joined)
		return { state: 'off', label: '云管未接入' };
	return { state: 'on', label: '云管已连接' };
}

function collect_ssh_status() {
	// 以 /etc/config/dropbear 中是否存在「启用」的 Dropbear 实例为准（与 LuCI「SSH 访问」页一致）：
	// 删除实例即视为关闭；实例存在且未显式关闭 enable 即视为开启（与 init 脚本默认值一致）。
	// 只读取配置文件，不执行外部命令，避免 ARM 低性能设备每 3 秒轮询时的进程开销。
	let raw = read_file('/etc/config/dropbear') ?? '';
	let instances = 0, enabled = 0, cur = null;
	for (let line in parse_lines(raw)) {
		if (substr(line, 0, 1) == '#')
			continue;
		if (match(line, /^config\s+dropbear(\s|$)/)) {
			if (cur == 1)
				enabled++;
			instances++;
			cur = 1;
			continue;
		}
		if (cur == null)
			continue;
		let m = match(line, /^option\s+enable\s+(.+)$/);
		if (m) {
			let v = lc(trim_str(m[1]));
			v = replace(v, /^['"]/, '');
			v = replace(v, /['"]$/, '');
			cur = (v == '1' || v == 'on' || v == 'true' || v == 'yes' || v == 'enabled') ? 1 : 0;
		}
	}
	if (cur == 1)
		enabled++;
	let on = enabled > 0;
	return {
		state: on ? 'on' : 'off',
		running: on,
		label: on ? 'SSH 已开启' : 'SSH 已关闭',
		instances: instances,
		enabled: enabled
	};
}

function emmc_num(v) {
	if (v == null)
		return null;
	let s = trim_str('' + v);
	if (!match(s, /^(0x[0-9a-fA-F]+|[0-9]+)$/))
		return null;
	let n = +s;
	if (n != n)
		return null;
	return n;
}

function emmc_life_label(code) {
	let c = emmc_num(code);
	if (c == null || c < 1)
		return { label: '未知', pct: null };
	if (c >= 11)
		return { label: '已耗尽', pct: 100 };
	let lo = (c - 1) * 10;
	return { label: lo + '%-' + (lo + 10) + '%', pct: lo + 5 };
}

function emmc_pre_eol_label(code) {
	let c = emmc_num(code);
	if (c == 1) return { label: '正常', state: 'good' };
	if (c == 2) return { label: '警告', state: 'warn' };
	if (c == 3) return { label: '紧急', state: 'bad' };
	return { label: '未知', state: 'unknown' };
}

function emmc_vendor(mid) {
	let map = {
		'0x88': 'FORESEE/Longsys', '0x45': 'SanDisk', '0x2c': 'Micron',
		'0xec': 'Samsung', '0xad': 'SK Hynix', '0x98': 'Kingston',
		'0x9e': 'Kioxia/Toshiba', '0x04': 'Lexar', '0x13': 'Silicon Motion',
		'0x1b': 'Transcend', '0x76': 'KingSpec'
	};
	let n = emmc_num(mid);
	let key = n != null ? sprintf('0x%02x', n) : lc(trim_str('' + (mid ?? '')));
	return map[key] || null;
}

function emmc_parse_extcsd(raw) {
	let out = {};
	let m = match(raw, /CSD rev\s+([0-9.]+)/i);
	if (m) out.ext_csd_rev = 'EXT_CSD rev ' + m[1];
	m = match(raw, /MMC\s+([0-9.]+)/i);
	if (m) out.standard = 'MMC ' + m[1];
	m = match(raw, /MANUFACTURER_ID:\s*(0x[0-9a-fA-F]+)/i);
	if (!m) m = match(raw, /Manufacturer ID[^\n]*(0x[0-9a-fA-F]+)/i);
	if (m) out.mid = m[1];
	m = match(raw, /OEM_ID:\s*(0x[0-9a-fA-F]+)/i);
	if (!m) m = match(raw, /OEM ID[^\n]*(0x[0-9a-fA-F]+)/i);
	if (m) out.oem = m[1];
	m = match(raw, /PRODUCT_NAME:\s*([^\]\r\n]+)/i);
	if (!m) m = match(raw, /Product Name:?\s*([A-Za-z0-9_.-]+)/i);
	if (m) out.model = trim_str(m[1] ?? '');
	let la = match(raw, /DEVICE_LIFE_TIME_EST_TYP_A:\s*(0x[0-9a-fA-F]+)/i);
	if (la) out.life_a = +la[1];
	let lb = match(raw, /DEVICE_LIFE_TIME_EST_TYP_B:\s*(0x[0-9a-fA-F]+)/i);
	if (lb) out.life_b = +lb[1];
	let pe = match(raw, /PRE_EOL_INFO:\s*(0x[0-9a-fA-F]+)/i);
	if (pe) out.pre_eol_code = +pe[1];
	return out;
}

function emmc_read_sysfs(dev) {
	let base = '/sys/block/' + dev + '/device/';
	let out = {};
	let n = emmc_num(read_file(base + 'manfid'));
	if (n != null)
		out.mid = sprintf('0x%02x', n);
	n = emmc_num(read_file(base + 'oemid'));
	if (n != null)
		out.oem = sprintf('0x%04x', n);
	let name = trim_str(read_file(base + 'name') ?? '');
	if (name != '')
		out.model = name;
	let rev = trim_str(read_file(base + 'rev') ?? '');
	n = emmc_num(rev);
	if (n != null) {
		out.ext_csd_rev = 'EXT_CSD rev 0x' + sprintf('%x', n);
		if (n == 8) out.standard = 'MMC 5.1';
		else if (n == 7) out.standard = 'MMC 5.0';
		else if (n == 6) out.standard = 'MMC 4.5';
		else if (n == 5) out.standard = 'MMC 4.41';
		else if (n == 4) out.standard = 'MMC 4.4';
		else out.standard = 'MMC ' + rev;
	}
	else if (rev != '' && !match(rev, /^[0-9]/)) {
		out.standard = index(lc(rev), 'mmc') >= 0 ? rev : ('MMC ' + rev);
	}
	// Do not use /g with match(): ucode returns an array of arrays here.
	let lt = trim_str(read_file(base + 'life_time') ?? '');
	if (lt != '') {
		let m = match(lt, /(0x[0-9a-fA-F]+)/);
		if (m) out.life_a = emmc_num(m[1]);
		m = match(lt, /0x[0-9a-fA-F]+[ \t]+(0x[0-9a-fA-F]+)/);
		if (m) out.life_b = emmc_num(m[1]);
	}
	let pe = trim_str(read_file(base + 'pre_eol_info') ?? '');
	if (pe != '') {
		let m = match(pe, /(0x[0-9a-fA-F]+)/);
		let v = m ? emmc_num(m[1]) : emmc_num(pe);
		if (v != null) out.pre_eol_code = v;
	}
	return out;
}

function emmc_capacity_gb(dev) {
	let sz = trim_str(read_file('/sys/block/' + dev + '/size') ?? '');
	let sectors = +sz;
	return sectors > 0 ? int(sectors * 512 / 1073741824 + 0.5) : null;
}

function emmc_storage_usage() {
	let st = null;
	try { st = fs.statvfs('/overlay'); } catch (e) {}
	if (!st) {
		try { st = fs.statvfs('/'); } catch (e) {}
	}
	if (!st || !(+st.totalsize > 0))
		return { used: null, total: null, used_pct: null };
	let total = +st.totalsize, free = +st.freesize;
	let used = total - free > 0 ? total - free : 0;
	return {
		used: sprintf('%.2f', used / 1073741824),
		total: sprintf('%.2f', total / 1073741824),
		used_pct: int(used * 1000 / total + 0.5) / 10
	};
}

function run_emmc_refresh() {
	let dev = null;
	for (let i = 0; i < 4; i++) {
		let d = 'mmcblk' + i;
		if (fs.access('/dev/' + d) || fs.access('/sys/block/' + d)) {
			dev = d;
			break;
		}
	}
	let usage = emmc_storage_usage();
	let out = {
		available: !!dev,
		device: dev ? ('/dev/' + dev) : null,
		state: 'none', label: dev ? '正常' : '未检测到',
		advice: dev ? '当前 eMMC 状态正常，建议保持定期备份。' : '当前设备未检测到 eMMC 存储',
		life_a: null, life_b: null, life_a_pct: null, life_b_pct: null,
		pre_eol: '未知', pre_eol_code: null, standard: null, ext_csd_rev: null,
		brand: null, model: null, mid: null,
		capacity: dev ? emmc_capacity_gb(dev) : null,
		used: usage.used, total: usage.total, used_pct: usage.used_pct,
		source: null, updated: time()
	};
	if (dev) {
		let mmc_bin = null;
		for (let bin in ['/usr/bin/mmc', '/bin/mmc', '/sbin/mmc', '/usr/sbin/mmc']) {
			if (fs.access(bin)) { mmc_bin = bin; break; }
		}
		let info = {};
		let source = null;
		if (mmc_bin) {
			let raw = read_proc(mmc_bin + ' extcsd read /dev/' + dev + ' 2>/dev/null');
			info = emmc_parse_extcsd(raw);
			if (raw != '') source = 'mmc';
		}
		if (!source) {
			info = emmc_read_sysfs(dev);
			source = 'sysfs';
		}
		out.source = source;
		out.mid = info.mid ?? null;
		out.model = info.model || null;
		out.standard = info.standard || null;
		out.ext_csd_rev = info.ext_csd_rev || null;
		if (out.mid) out.brand = emmc_vendor(out.mid);
		let la = emmc_life_label(info.life_a ?? null);
		let lb = emmc_life_label(info.life_b ?? null);
		out.life_a = la.label; out.life_a_pct = la.pct;
		out.life_b = lb.label; out.life_b_pct = lb.pct;
		let pe = emmc_pre_eol_label(info.pre_eol_code ?? null);
		out.pre_eol = pe.label;
		out.pre_eol_code = info.pre_eol_code ?? null;
		let la_pct = out.life_a_pct ?? 0, lb_pct = out.life_b_pct ?? 0;
		let worst = la_pct > lb_pct ? la_pct : lb_pct;
		if (pe.state == 'bad' || worst >= 90)
			out.state = 'bad';
		else if (pe.state == 'warn' || worst >= 60)
			out.state = 'warn';
		else
			out.state = 'good';
		out.label = out.state == 'bad' ? '异常' : (out.state == 'warn' ? '注意' : '正常');
		if (out.life_a_pct == null && out.life_b_pct == null && pe.state == 'unknown')
			out.advice = '已检测到 eMMC，但寿命信息不可读；建议保持定期备份。';
		else if (out.state == 'bad')
			out.advice = 'eMMC 寿命接近耗尽，请尽快备份数据并考虑更换。';
		else if (out.state == 'warn')
			out.advice = 'eMMC 磨损偏高，建议尽快备份重要数据。';
	}
	try { fs.writefile(EMMC_CACHE, sprintf('%J', out)); } catch (e) {}
	return out;
}

function collect_emmc_health() {
	let cached = null;
	let now = time();
	try { cached = json(trim_str(read_file(EMMC_CACHE) ?? '')); } catch (e) {}
	if (cached && type(cached) == 'object' && cached.updated != null) {
		let age = now - (+cached.updated);
		if (age >= 0 && age < EMMC_TTL)
			return cached;
	}
	return run_emmc_refresh();
}

function channel_freq_to_chan(freq) {
	let f = +freq;
	if (f >= 2400 && f <= 2500) return int((f - 2407) / 5);
	if (f >= 5000 && f <= 5900) return int((f - 5000) / 5);
	if (f >= 5900 && f <= 7100) return int((f - 5950) / 5);
	return null;
}

function channel_band_from_uci(d, dev) {
	let band = lc(trim_str(d?.band ?? d?.hwmode ?? ''));
	let label = '未知', min = 1, max = 14;
	if (index(band, '6g') >= 0 || index(band, '6ghz') >= 0) {
		label = '6GHz'; min = 1; max = 233;
	}
	else if (index(band, '5g') >= 0 || index(band, '5ghz') >= 0 || band == 'a' || band == 'an' || band == 'ac' || band == 'anac') {
		label = '5GHz'; min = 36; max = 165;
	}
	else if (index(band, '2.4g') >= 0 || index(band, '2g') >= 0 || band == 'bg' || band == 'b' || band == 'g') {
		label = '2.4GHz'; min = 1; max = 13;
	}
	else {
		let info = read_proc('iwinfo ' + dev + ' info 2>/dev/null');
		let m = match(info, /Channel:\s*(\d+)/i);
		if (m) {
			let ch = +m[1];
			if (ch > 14) { label = '5GHz'; min = 36; max = 165; }
			else { label = '2.4GHz'; min = 1; max = 13; }
		}
	}
	return { band: label, min: min, max: max };
}

function channel_radios() {
	let wcfg = parse_wireless_ssids();
	let uci_devs = wcfg.devs ?? {};
	let phys = fs.glob('/sys/class/ieee80211/phy*') ?? [];
	let seen = {}, radios = [];
	for (let i = 0; i < length(phys); i++) {
		let p = phys[i];
		let pm = match(p, /phy(\d+)$/);
		let idx = pm ? +pm[1] : i;
		let rid = 'radio' + idx;
		if (seen[rid]) continue;
		seen[rid] = 1;
		let dev = 'wlan' + idx;
		let nets = fs.glob(p + '/device/net/*') ?? [];
		if (length(nets) > 0) {
			let nm = match(nets[0], /([^\/]+)$/);
			if (nm) dev = nm[1];
		}
		let b = channel_band_from_uci(uci_devs[rid] ?? {}, dev);
		push(radios, { id: rid, device: dev, band: b.band, min: b.min, max: b.max });
	}
	for (let rid in uci_devs) {
		if (seen[rid]) continue;
		seen[rid] = 1;
		let nm = match(rid, /radio(\d+)$/);
		let idx = nm ? +nm[1] : length(radios);
		let dev = 'wlan' + idx;
		let b = channel_band_from_uci(uci_devs[rid], dev);
		push(radios, { id: rid, device: dev, band: b.band, min: b.min, max: b.max });
	}
	return radios;
}

function channel_finalize_ap(cur, band) {
	if (!cur) return null;
	let ssid = cur.ssid;
	if (ssid == '') ssid = '已隐藏';
	let ch = cur.channel;
	if (ch == null) {
		if (cur.freq != null) ch = channel_freq_to_chan(cur.freq);
	}
	if (ch == null || ch < 1 || ch > 250) return null;
	return {
		signal: cur.signal != null ? cur.signal : -95,
		ssid: ssid,
		channel: ch,
		width: cur.width || '20 MHz',
		mode: cur.mode || 'Master',
		bssid: cur.bssid,
		band: band
	};
}

function channel_parse_scan(raw, band) {
	let lines = split(raw, '\n');
	let aps = [], cur = null;
	for (let i = 0; i < length(lines); i++) {
		let line = lines[i];
		let h = match(line, /Cell\s+\d+\s*-\s*Address:\s*([0-9A-Fa-f:]{17})/i);
		if (!h) h = match(line, /BSS\s+([0-9A-Fa-f:]{17})/i);
		if (h) {
			let done = channel_finalize_ap(cur, band);
			if (done) push(aps, done);
			cur = { bssid: lc(h[1]), ssid: '', signal: null, channel: null, freq: null, width: null, mode: 'Master' };
			if (length(aps) >= 64) break;
			continue;
		}
		if (!cur) continue;
		let m = match(line, /ESSID:\s*"([^"]*)"/);
		if (m) { cur.ssid = trim_str(m[1]); continue; }
		m = match(line, /\bSSID:\s*(.+)$/);
		if (m) { cur.ssid = trim_str(m[1]); continue; }
		m = match(line, /Signal:\s*(-?[0-9.]+)\s*dBm/i);
		if (m) { cur.signal = int(+m[1] + (+m[1] < 0 ? -0.5 : 0.5)); continue; }
		m = match(line, /\bsignal:\s*(-?[0-9.]+)\s*dBm/i);
		if (m) { cur.signal = int(+m[1] + (+m[1] < 0 ? -0.5 : 0.5)); continue; }
		m = match(line, /\bChannel:\s*(\d+)/i);
		if (m) { cur.channel = +m[1]; continue; }
		m = match(line, /DS Parameter set:\s*channel\s*(\d+)/i);
		if (m) { cur.channel = +m[1]; continue; }
		m = match(line, /primary channel:\s*(\d+)/i);
		if (m) { cur.channel = +m[1]; continue; }
		m = match(line, /\bfreq:\s*(\d+)/i);
		if (m) { cur.freq = +m[1]; continue; }
		m = match(line, /channel width:\s*\d+\s*\((\d+)\s*MHz\)/i);
		if (m) { cur.width = m[1] + ' MHz'; continue; }
		m = match(line, /\b(20|40|80|160|320)\s*MHz\b/i);
		if (m && !cur.width) { cur.width = m[1] + ' MHz'; continue; }
		m = match(line, /Mode:\s*([A-Za-z]+)/i);
		if (m) cur.mode = m[1];
	}
	let done = channel_finalize_ap(cur, band);
	if (done && length(aps) < 64) push(aps, done);
	return aps;
}

function collect_channel_analysis() {
	let cached = null;
	try { cached = json(trim_str(read_file(CHANNEL_CACHE) ?? '')); } catch (e) {}
	let radios = channel_radios();
	if (cached && type(cached) == 'object') {
		cached.radios = radios;
		return cached;
	}
	return { radios: radios, aps: {}, updated: 0, scanning: false };
}

function run_channel_rescan(radio_id) {
	let radios = channel_radios();
	let cached = null;
	try { cached = json(trim_str(read_file(CHANNEL_CACHE) ?? '')); } catch (e) {}
	let aps = (cached && type(cached.aps) == 'object') ? cached.aps : {};
	let target = null;
	for (let i = 0; i < length(radios); i++) {
		if (radio_id && radios[i].id == radio_id) { target = radios[i]; break; }
	}
	if (!target && length(radios) > 0) target = radios[0];
	if (target) {
		let raw = read_proc('iwinfo ' + target.device + ' scan 2>/dev/null');
		if (raw == '') raw = read_proc('iw dev ' + target.device + ' scan 2>/dev/null');
		aps[target.id] = channel_parse_scan(raw, target.band);
	}
	let out = { radios: radios, aps: aps, updated: time(), scanning: false, scanned: target ? target.id : null };
	try { fs.writefile(CHANNEL_CACHE, sprintf('%J', out)); } catch (e) {}
	return out;
}

function collect_dashboard_ports(snap) {
	let raw_ports = [];
	for (let p in (snap?.ports ?? []))
		push(raw_ports, p);
	for (let p in (snap?.usb_ports ?? []))
		push(raw_ports, p);
	let out = [];
	for (let p in raw_ports) {
		let item = {
			name: trim_str(p?.name ?? ''),
			label: trim_str(p?.label ?? p?.name ?? ''),
			role: trim_str(p?.role ?? ''),
			media: trim_str(p?.media ?? 'rj45'),
			up: !!p?.up,
			speed: +p?.speed || 0,
			duplex: p?.duplex ?? null,
			speed_text: trim_str(p?.speed_text ?? ''),
			usb_gen: trim_str(p?.usb_gen ?? '')
		};
		if (lc(item.label) == 'wwan' || match(lc(item.label), /^wwan[\s\-]/))
			item.label = 'WAN';
		if (item.up && !item.speed && item.speed_text == '' && item.media != 'usb' &&
		    match(item.name, /^[A-Za-z0-9_.-]{1,32}$/)) {
			let info = read_proc('iwinfo ' + item.name + ' info 2>/dev/null');
			let bm = match(info, /Bit Rate:\s*([0-9.]+)\s*Mbit\/s/i);
			if (bm)
				item.speed = int(+bm[1] + 0.5);
		}
		push(out, item);
	}
	return out;
}

function collect_nat_info(snap) {
	let nat = snap?.nat ?? null;
	if (!nat) {
		let raw = trim_str(read_file('/tmp/maofan-nat.json'));
		if (raw != '') {
			try {
				let j = json(raw);
				if (j && type(j) == 'object' && (j.type || j.public_ip))
					nat = j;
			} catch (e) {}
		}
	}
	let label = nat_label(trim_str(nat?.type ?? ''), !!nat?.public_ip);
	return {
		type: trim_str(nat?.type ?? ''),
		code: label[0],
		name: label[1],
		cls: label[2],
		note: trim_str(nat?.note ?? ''),
		device: trim_str(nat?.device ?? ''),
		public_ip: trim_str(nat?.public_ip ?? ''),
		public_port: +nat?.public_port || 0,
		time: +nat?.time || 0,
		error: trim_str(nat?.error ?? ''),
		running: !!snap?.nat_running
	};
}

function collect_dashboard() {
	let snap = call('maofan', 'snapshot', { history: true }) ?? {};
	let base = collect_snapshot({});
	let fmap = parse_feature_map();
	let ip_to_mac = build_ip_mac_map(snap, parse_proc_clients());
	let dns_items = parse_dns_queries(fmap, ip_to_mac);

	let app_records = [];
	for (let h in (base.history ?? [])) {
		if (h.app != '' || h.url != '')
			push(app_records, h);
	}
	for (let d in dns_items)
		push(app_records, d);

	let mac_names = {};
	for (let c in (snap?.clients ?? [])) {
		let m = norm_mac(c?.mac);
		if (m != '')
			mac_names[m] = trim_str(c?.name ?? c?.hostname ?? m);
	}
	for (let c in (base?.clients ?? [])) {
		let m = norm_mac(c?.mac);
		if (m != '' && !mac_names[m])
			mac_names[m] = trim_str(c?.nickname ?? c?.hostname ?? m);
	}

	let app_map = {};
	let class_map = {};
	let domain_map = {};
	let url_seen = {};
	let active_urls = [];
	let app_list = [];
	for (let r in app_records) {
		let app_name = trim_str(r?.app ?? '');
		let url = trim_str(r?.url ?? '');
		let cls = trim_str(r?.class ?? '');
		if (app_name == '' && url != '') {
			let hit = match_app_by_domain(url, fmap);
			if (hit) {
				app_name = hit.name;
				cls = hit.class;
			}
		}
		if (app_name == '' && url == '')
			continue;
		let key = lc(app_name != '' ? app_name : url);
		if (!app_map[key]) {
			app_map[key] = {
				app: app_name != '' ? app_name : url,
				domain: host_of_url(url),
				class: cls,
				app_id: +r?.app_id || 0,
				glyph: APP_GLYPHS[app_name] ?? '',
				count: 0,
				latest: 0
			};
		}
		if (app_map[key].domain == '' && host_of_url(url) != '')
			app_map[key].domain = host_of_url(url);
		app_map[key].count += 1;
		if (+r?.latest_time > app_map[key].latest)
			app_map[key].latest = +r.latest_time;
		let ckey = cls != '' ? cls : '其他';
		class_map[ckey] = (+class_map[ckey] || 0) + 1;
		if (url != '' && !url_seen[url]) {
			url_seen[url] = 1;
			push(active_urls, {
				url: url, app: app_name, mac: trim_str(r?.mac ?? ''),
				ip: trim_str(r?.ip ?? ''), ts: +r?.latest_time || 0
			});
		}
		let domain = host_of_url(url);
		if (domain != '') {
			let cnt = +r?.count || 1;
			if (!domain_map[domain]) {
				domain_map[domain] = {
					domain: domain,
					app: app_name,
					class: cls,
					app_id: +r?.app_id || 0,
					count: 0,
					mac: trim_str(r?.mac ?? ''),
					ip: trim_str(r?.ip ?? ''),
					client: mac_names[norm_mac(r?.mac)] ?? '',
					latest: 0
				};
			}
			domain_map[domain].count += cnt;
			if (+r?.latest_time > domain_map[domain].latest)
				domain_map[domain].latest = +r.latest_time;
			if (domain_map[domain].app == '' && app_name != '')
				domain_map[domain].app = app_name;
			if (domain_map[domain].class == '' && cls != '')
				domain_map[domain].class = cls;
			if (domain_map[domain].client == '' && mac_names[norm_mac(r?.mac)])
				domain_map[domain].client = mac_names[norm_mac(r?.mac)];
		}
	}
	// Attribute real per-client today traffic to identified apps by DNS/OAF hit share
	let client_hits = {}, client_total_hits = {}, app_down = {}, app_up = {};
	for (let r in app_records) {
		let mac = norm_mac(r?.mac);
		let app_name = trim_str(r?.app ?? '');
		if (mac == '' || app_name == '')
			continue;
		let ckey = mac + '|' + lc(app_name);
		client_hits[ckey] = (+client_hits[ckey] || 0) + 1;
		client_total_hits[mac] = (+client_total_hits[mac] || 0) + 1;
	}
	let attr_acct = snap?.accounting?.today ?? {};
	for (let ckey, hits in client_hits) {
		let p = split(ckey, '|');
		let mac = p[0], akey = p[1];
		let total_hits = +client_total_hits[mac] || 0;
		if (total_hits <= 0)
			continue;
		let acc = attr_acct[mac] ?? {};
		let down = fmt_bytes(acc?.rx), up = fmt_bytes(acc?.tx);
		if (down + up <= 0)
			continue;
		app_down[akey] = (+app_down[akey] || 0) + down * hits / total_hits;
		app_up[akey] = (+app_up[akey] || 0) + up * hits / total_hits;
	}
	for (let k in keys(app_map)) {
		app_map[k].down_bytes = int(app_down[k] ?? 0);
		app_map[k].up_bytes = int(app_up[k] ?? 0);
		app_map[k].total_bytes = app_map[k].down_bytes + app_map[k].up_bytes;
		push(app_list, app_map[k]);
	}
	app_list = sort(app_list, (a, b) => (b.count - a.count) || (b.latest - a.latest));
	let active_list = sort(app_list, (a, b) => (b.latest - a.latest) || (b.count - a.count));
	let app_traffic = slice(sort(app_list, (a, b) => (b.total_bytes - a.total_bytes) || (b.count - a.count)), 0, 20);

	let domain_list = [];
	for (let k in keys(domain_map))
		push(domain_list, domain_map[k]);
	domain_list = sort(domain_list, (a, b) => (b.count - a.count) || (b.latest - a.latest));

	let class_durations = [];
	for (let k in keys(class_map))
		push(class_durations, { name: k, count: class_map[k] });
	class_durations = sort(class_durations, (a, b) => b.count - a.count);

	let today_totals = snap?.accounting?.today ?? {};
	let client_rows = [];
	let client_latest = {};
	for (let r in app_records) {
		let mac = norm_mac(r?.mac);
		if (mac == '')
			continue;
		if (!client_latest[mac])
			client_latest[mac] = { app: trim_str(r?.app ?? ''), url: trim_str(r?.url ?? '') };
		else {
			if (trim_str(r?.app ?? '') != '')
				client_latest[mac].app = trim_str(r.app);
			if (trim_str(r?.url ?? '') != '')
				client_latest[mac].url = trim_str(r.url);
		}
	}
	for (let c in (snap?.clients ?? [])) {
		let mac = norm_mac(c?.mac);
		let acc = today_totals[mac] ?? {};
		let down = fmt_bytes(acc?.rx);
		let up = fmt_bytes(acc?.tx);
		let last = client_latest[mac] ?? {};
		push(client_rows, {
			name: trim_str(c?.name ?? mac),
			mac: mac,
			ip: trim_str(c?.ip ?? ''),
			up_bytes: up,
			down_bytes: down,
			total_bytes: up + down,
			conns: +c?.conns || 0,
			online: !!c?.online,
			access: trim_str(c?.access ?? ''),
			app: last.app ?? '',
			url: last.url ?? ''
		});
	}
	client_rows = sort(client_rows, (a, b) => b.total_bytes - a.total_bytes);

	// Per-3s WAN rate samples from MaoFan collector ring buffer (real-time waveform)
	let rate_samples = [];
	let raw_samples = snap?.history?.wan ?? [];
	let s0 = max(0, length(raw_samples) - 60);
	for (let i = s0; i < length(raw_samples); i++) {
		let pt = raw_samples[i];
		if (type(pt) == 'array' && length(pt) >= 3)
			push(rate_samples, [+pt[0] || 0, +pt[1] || 0, +pt[2] || 0]);
	}
	let ts = snap?.traffic_stats ?? {};
	let daily = ts?.daily ?? [];
	let today = daily[length(daily) - 1] ?? [0, 0];
	let hourly = ts?.hourly ?? [];
	let wan = snap?.wan ?? {};
	let proto = parse_conntrack_proto();
	if (proto.tcp + proto.udp + proto.other == 0) {
		for (let c in (base?.proc_conns ?? [])) {
			let p = lc(trim_str(c?.protocol));
			if (p == 'tcp') proto.tcp += 1;
			else if (p == 'udp') proto.udp += 1;
			else proto.other += 1;
		}
	}
	let wireless_bands = collect_wireless_bands(snap?.clients ?? [], snap?.radios ?? []);
	let wireless_clients = wireless_bands.wireless;
	let wired_clients = wireless_bands.wired;
	let wan_ident = collect_wan_ident(wan);
	let nat_info = collect_nat_info(snap);
	let egress = collect_egress_info(nat_info);
	let domestic = collect_domestic_egress(nat_info);
	let mem = snap?.memory ?? {};
	let stor = snap?.storage ?? {};
	let cpu = +snap?.cpu_percent || 0;
	let mem_total = +mem?.total || 0;
	let mem_avail = +mem?.available || +mem?.free || 0;
	let mem_used_pct = mem_total > 0 ? int((mem_total - mem_avail) * 100 / mem_total) : 0;
	let disk_total = (+stor?.btotal || 0) * (+stor?.frsize || 1024);
	let disk_avail = (+stor?.bavail || 0) * (+stor?.frsize || 1024);
	let disk_used_pct = disk_total > 0 ? int((disk_total - disk_avail) * 100 / disk_total) : 0;
	let uptime = +snap?.uptime || 0;
	let up_days = int(uptime / 86400);
	let up_hours = int((uptime % 86400) / 3600);
	let up_mins = int((uptime % 3600) / 60);
	let session_count = +(snap?.connections?.count ?? base?.counts?.proc_conns ?? 0);
	let wifi_temps = [];
	for (let wt in (snap?.temperatures?.wifi_details ?? [])) {
		if (length(wifi_temps) >= 2)
			break;
		let tv = +wt?.temp;
		if (tv > 0 && tv < 150)
			push(wifi_temps, { band: trim_str(wt?.band ?? ''), temp: tv });
	}
	let status = {
		cpu: cpu,
		cpu_cores: +snap?.cpu_cores || 0,
		cpu_freq_mhz: +snap?.cpu_freq_mhz || 0,
		npu: collect_npu_info(snap),
		memory: mem_used_pct,
		mem_used: mem_total - mem_avail,
		mem_total: mem_total,
		disk: disk_used_pct,
		disk_avail: disk_avail,
		disk_total: disk_total,
		temperature: snap?.temperatures?.cpu ?? null,
		wifi_temperature: snap?.temperatures?.wifi ?? null,
		wifi_temperatures: wifi_temps
	};

	return {
		available: true,
		updated: time(),
		kpi: {
			online: !!wan?.up,
			active_apps: length(app_list),
			online_users: length(client_rows),
			connections: session_count,
			today_bytes: fmt_bytes(today[0]) + fmt_bytes(today[1])
		},
		traffic: {
			hourly: hourly,
			current_hour: +ts?.current_hour || 0,
			latest_rate: snap?.latest_rate ?? {},
			samples: rate_samples
		},
		cloud: collect_cloud_status(),
		ssh: collect_ssh_status(),
		emmc: collect_emmc_health(),
		system: {
			hostname: trim_str(snap?.board?.hostname ?? ''),
			model: trim_str(snap?.board?.model ?? ''),
			model_short: short_model(snap?.board?.model ?? '', trim_str(snap?.board?.hostname ?? '')),
			target: collect_target_platform(snap),
			release: trim_str(snap?.board?.release ?? ''),
			kernel: trim_str(snap?.board?.kernel ?? '') || trim_str(read_file('/proc/sys/kernel/osrelease') ?? ''),
			cpu_arch: collect_cpu_arch(snap),
			has_wireless: collect_wireless_capability(),
			uptime_text: up_days + '天 ' + up_hours + '小时 ' + up_mins + '分'
		},
		status: status,
		status_history: collect_status_history(status, session_count),
		system_events: collect_system_events(),
		nat: nat_info,
		network: {
			lan_ip: trim_str(wan?.ip ?? ''),
			wan_ip: trim_str(wan?.ip ?? ''),
			gateway: trim_str(wan?.gateway ?? ''),
			dns: wan?.dns ?? [],
			bypass: !!wan?.bypass,
			proto: trim_str(wan?.proto ?? ''),
			device: trim_str(wan?.device ?? ''),
			latency_ms: +wan?.gateway_latency_ms || 0,
			latency_miss: +wan?.gateway_latency_miss || 0,
			public_ip: wan_ident.public_ip,
			intl_ip: egress.ip,
			intl_isp: egress.ip ? egress.isp : '',
			intl_isp_logo: egress.ip ? egress.isp_logo : 'ISP',
			intl_isp_code: egress.ip ? egress.isp_code : 'other',
			intl_ip_type: egress.ip ? egress.ip_type : '',
			intl_region: egress.region,
			intl_as: egress.as,
			intl_source: egress.source,
			domestic_ip: domestic.ip,
			domestic_isp: domestic.ip ? domestic.isp : '',
			domestic_isp_logo: domestic.ip ? domestic.isp_logo : 'ISP',
			domestic_isp_code: domestic.ip ? domestic.isp_code : 'other',
			domestic_ip_type: domestic.ip ? domestic.ip_type : '',
			domestic_region: domestic.ip ? (domestic.region ?? '') : '',
			domestic_source: domestic.source,
			egress_ip: egress.ip,
			egress_isp: egress.ip ? egress.isp : wan_ident.isp,
			egress_isp_logo: egress.ip ? egress.isp_logo : wan_ident.isp_logo,
			egress_isp_code: egress.ip ? egress.isp_code : wan_ident.isp_code,
			egress_region: egress.region,
			egress_as: egress.as,
			egress_source: egress.source,
			isp: egress.ip ? egress.isp : wan_ident.isp,
			isp_logo: egress.ip ? egress.isp_logo : wan_ident.isp_logo,
			isp_code: egress.ip ? egress.isp_code : wan_ident.isp_code,
			ports: collect_dashboard_ports(snap)
		},
		extras: {
			proto_counts: proto,
			wireless_clients: wireless_clients,
			wired_clients: wired_clients,
			wireless_bands: wireless_bands,
			offline_clients: length(snap?.offline_clients ?? []),
			wans: snap?.wans ?? [],
			radios: snap?.radios ?? [],
			features: snap?.features ?? {},
			dates: ts?.dates ?? [],
			daily: daily,
			connections_max: +(snap?.connections?.max ?? 0),
			counters: snap?.counters ?? {}
		},
		active_apps: slice(active_list, 0, 24),
		probes: collect_probes(),
		frequent_apps: slice(app_list, 0, 20),
		app_traffic: app_traffic,
		frequent_domains: slice(domain_list, 0, 30),
		class_durations: slice(class_durations, 0, 16),
		user_top: slice(client_rows, 0, 10),
		active_urls: slice(active_urls, 0, 30),
		source: {
			dns_records: length(dns_items),
			oaf_records: length(base.history ?? []),
			feature_rules: length(fmap.hosts),
			oaf_enabled: !!base.enabled
		}
	};
}

let req = null;
try {
	if (fs.stdin && !fs.stdin.isatty()) {
		let raw = fs.stdin.read(4096);
		if (raw != null && trim_str(raw) != '')
			req = json(raw);
	}
} catch (e) {}

let action = trim_str(req?.action) || 'snapshot';
let args = req?.args ?? req ?? {};
let response = {};

if (action == 'status')
	response = collect_status();
else if (action == 'visit_list')
	response = collect_visit_list(args);
else if (action == 'class_list')
	response = collect_class_list();
else if (action == 'dashboard')
	response = collect_dashboard();
else if (action == 'nat_test') {
	let p = fs.popen('sh -c "ps | grep -q \'[s]tun.uc\' || rmdir /tmp/maofan-nat.lock 2>/dev/null"', 'r');
	if (p) { p.read(256); p.close(); }
	let r = call('maofan', 'nat_start', {});
	response = {
		started: !!(r && r.started),
		reason: trim_str(r?.reason ?? ''),
		running: !!(r && r.started)
	};
}
else if (action == 'egress_refresh')
	response = query_egress_ip();
else if (action == 'net_probe')
	response = run_probes();
else if (action == 'emmc_refresh')
	response = run_emmc_refresh();
else if (action == 'channel_rescan')
	response = run_channel_rescan(args?.radio);
else
	response = collect_snapshot(args);

print(response, '\n');
