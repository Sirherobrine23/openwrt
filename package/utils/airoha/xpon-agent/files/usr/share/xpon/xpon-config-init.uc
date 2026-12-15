#!/usr/bin/env ucode
'use strict';

/*
 * Generate /etc/config/xpon from kernel-registered xPON devices.
 * Preserves existing /etc/config/xpon if it already defines pon-device sections.
 * Migrates legacy /etc/config/omci or old `config agent 'main'` into the first device.
 */

import * as fs from 'fs';
import * as xpon from 'xpon';
import { cursor } from 'uci';

const CONFIG_DIR = getenv('XPON_CONFIG_DIR') || '/etc/config';
const XPON_CONF = `${CONFIG_DIR}/xpon`;
const OMCI_CONF = `${CONFIG_DIR}/omci`;

function uci_ident(name, fallback) {
	let s = replace(`${name ?? ''}`, /[^A-Za-z0-9_]/g, '_');
	return length(s) ? s : fallback;
}

function uci_quote(val) {
	return "'" + replace(`${val ?? ''}`, /'/g, "'\\''") + "'";
}

function get_registered_devices() {
	let list = xpon.devices();
	if (!list || !length(list))
		return [];
	let out = [];
	let seen = {};
	for (let d in list) {
		let dev_id = d.dev_id ?? length(out);
		let name = uci_ident(d.name || d.netdev, `xpon${dev_id}`);
		if (seen[name])
			name = `xpon${dev_id}`;
		seen[name] = true;
		push(out, {
			name,
			dev_id,
			netdev: d.netdev || ''
		});
	}
	return out;
}

function has_pon_device_config() {
	let st = fs.stat(XPON_CONF);
	if (!st)
		return false;
	let raw = fs.readfile(XPON_CONF) || '';
	return match(raw, /(^|\n)[ \t]*config[ \t]+pon-device[ \t]/) != null;
}

function read_legacy_config() {
	let legacy = { main: null, services: null, links: [] };
	let c = cursor(CONFIG_DIR);
	if (fs.stat(XPON_CONF)) {
		let m = c.get_all('xpon', 'main');
		if (m && m['.type'] == 'agent') {
			legacy.main = m;
			legacy.services = c.get_all('xpon', 'services');
			c.foreach('xpon', 'link', (l) => {
				push(legacy.links, l);
			});
			return legacy;
		}
	}
	if (fs.stat(OMCI_CONF)) {
		let m = c.get_all('omci', 'main');
		if (m) {
			legacy.main = m;
			return legacy;
		}
	}
	return legacy;
}

function pick(src, key, legacy_key, defval) {
	if (src) {
		let v = src[key];
		if (v != null && `${v}` != '')
			return `${v}`;
		if (legacy_key) {
			let lv = src[legacy_key];
			if (lv != null && `${lv}` != '')
				return `${lv}`;
		}
	}
	return defval;
}

function render_device_block(dev, legacy_main, legacy_svc, legacy_links) {
	let name = dev.name;
	let m = legacy_main || {};
	let s = legacy_svc || {};
	let lines = [
		`config pon-device ${uci_quote(name)}`,
		`\toption device ${uci_quote(dev.dev_id)}`,
		`\toption netdev ${uci_quote(dev.netdev || '')}`,
		`\toption mode ${uci_quote(pick(m, 'mode', null, ''))}`,
		`\toption onu_type ${uci_quote(pick(m, 'onu_type', null, ''))}`,
		`\toption serial ${uci_quote(pick(m, 'serial', null, ''))}`,
		`\toption vendor_id ${uci_quote(pick(m, 'vendor_id', null, ''))}`,
		`\toption password ${uci_quote(pick(m, 'password', null, ''))}`,
		`\toption xgs_registration_id ${uci_quote(pick(m, 'xgs_registration_id', 'reg_id', ''))}`,
		`\toption loid ${uci_quote(pick(m, 'loid', null, ''))}`,
		`\toption loid_password ${uci_quote(pick(m, 'loid_password', null, ''))}`,
		`\toption equipment_id ${uci_quote(pick(m, 'equipment_id', null, ''))}`,
		`\toption hw_version ${uci_quote(pick(m, 'hw_version', 'hardware_version', ''))}`,
		`\toption sw_version_0 ${uci_quote(pick(m, 'sw_version_0', 'software_version_0', ''))}`,
		`\toption sw_version_1 ${uci_quote(pick(m, 'sw_version_1', 'software_version_1', ''))}`,
		`\toption omcc_version ${uci_quote(pick(m, 'omcc_version', null, ''))}`,
		`\toption olt_profile ${uci_quote(pick(m, 'olt_profile', null, 'auto'))}`,
		`\toption olt_profile_force ${uci_quote(pick(m, 'olt_profile_force', null, 'unspecified'))}`,
		`\toption veip_slot ${uci_quote(pick(m, 'veip_slot', null, 'auto'))}`,
		`\toption omci_permissive ${uci_quote(pick(m, 'omci_permissive', 'permissive', '1'))}`,
		`\toption omci_fake ${uci_quote(pick(m, 'omci_fake', 'fake_omci', '0'))}`,
		`\toption dying_gasp ${uci_quote(pick(m, 'dying_gasp', null, '1'))}`,
		`\toption olt_reboot ${uci_quote(pick(m, 'olt_reboot', 'reboot', '0'))}`,
		`\toption ctc_extension ${uci_quote(pick(m, 'ctc_extension', null, '0'))}`,
		`\toption reset_mib ${uci_quote(pick(m, 'reset_mib', null, '0'))}`,
		`\toption diag_boot ${uci_quote(pick(m, 'diag_boot', null, '0'))}`,
		`\toption diag_boot_monitor ${uci_quote(pick(m, 'diag_boot_monitor', null, '0'))}`,
		`\toption diag_boot_buf_kb ${uci_quote(pick(m, 'diag_boot_buf_kb', null, '256'))}`,
		'',
		`config services ${uci_quote(name + '_services')}`,
		`\toption device ${uci_quote(name)}`,
		`\toption sync_ip_host ${uci_quote(pick(s, 'sync_ip_host', null, '0'))}`,
		`\toption sync_iptv ${uci_quote(pick(s, 'sync_iptv', null, '0'))}`,
		`\toption sync_tr069 ${uci_quote(pick(s, 'sync_tr069', null, '0'))}`,
		''
	];

	if (legacy_links && length(legacy_links)) {
		for (let l in legacy_links) {
			push(lines,
				'config epon-link',
				`\toption device ${uci_quote(name)}`,
				`\toption id ${uci_quote(l.id ?? '1')}`,
				`\toption enabled ${uci_quote(l.enabled ?? '1')}`,
				''
			);
		}
	}

	return join('\n', lines);
}

if (has_pon_device_config())
	exit(0);

let devices = get_registered_devices();
if (!length(devices))
	exit(0);

let legacy = read_legacy_config();

fs.mkdir(CONFIG_DIR, 0o755);

let blocks = [];
for (let i = 0; i < length(devices); i++) {
	let is_first = (i == 0);
	push(blocks, render_device_block(
		devices[i],
		is_first ? legacy.main : null,
		is_first ? legacy.services : null,
		is_first ? legacy.links : null
	));
}

let pid = fs.readlink('/proc/self') || time();
let tmp = `${CONFIG_DIR}/.xpon.${pid}`;
let fd = fs.open(tmp, 'w', 0o600);
if (!fd)
	exit(1);
fd.write(join('\n', blocks));
fd.close();
fs.chmod(tmp, 0o600);
if (!fs.rename(tmp, XPON_CONF)) {
	fs.unlink(tmp);
	exit(1);
}
exit(0);
