'use strict';
'require view';
'require form';
'require uci';
'require ui';
'require dom';
'require xpon.rpc as xpon';

/** @typedef {object} device
 * @property {number} dev_id
 * @property {number} ifindex
 * @property {string} netdev
 * @property {string} name
 * @property {number} tech
 * @property {number} rx_rate_mbps
 * @property {number} tx_rate_mbps
 * @property {number} mode_flags
 * @property {number} capabilities
 * @property {number} max_tconts
 * @property {number} max_gems
 * @property {number} max_links
 * @property {number} max_endpoints
 * @property {number} max_queues
 * @property {number} max_report_sets
 * @property {number} uni_count
 * @property {number} onu_type
 * @property {object[]} available_modes
 * @property {number} available_modes.tech
 * @property {number} available_modes.rx_rate_mbps
 * @property {number} available_modes.tx_rate_mbps
 * @property {number} available_modes.flags
 * @property {"unspec"|"gpon"|"epon"|"xgpon"|"xgspon"|"xepon"|"ngpon2"|"25gspon"|"50gpon"|"25gepon"|"50gepon"|null} available_modes.tech_name
 * @property {"Unspecified"|"GPON"|"EPON"|"XG-PON"|"XGS-PON"|"10G-EPON"|"NG-PON2"|"25GS-PON"|"50G-PON"|"25G-EPON"|"50G-EPON"|null} available_modes.tech_label
 * @property {boolean} available_modes.is_ieee
 * @property {string} available_modes.label
 * @property {"unspec"|"gpon"|"epon"|"xgpon"|"xgspon"|"xepon"|"ngpon2"|"25gspon"|"50gpon"|"25gepon"|"50gepon"|null} tech_name
 * @property {"Unspecified"|"GPON"|"EPON"|"XG-PON"|"XGS-PON"|"10G-EPON"|"NG-PON2"|"25GS-PON"|"50G-PON"|"25G-EPON"|"50G-EPON"|null} tech_label
 * @property {boolean} is_ieee
 * @property {string} label
 * @property {string} onu_type_name
 */

function txt(v, fb) {
	return (v == null || v === '') ? (fb != null ? fb : '-') : String(v);
}

function hex(v, w) {
	if (v == null)
		return '-';
	return '0x' + Number(v).toString(16).padStart(w || 4, '0');
}

function yesno(v) {
	return v ? _('Yes') : _('No');
}

function fmtFixed(v, decimals, unit) {
	if (v == null || !Number.isFinite(Number(v)))
		return '-';
	var s = Number(v).toFixed(decimals != null ? decimals : 2);
	return unit ? s + ' ' + unit : s;
}

function parseUint(value, max) {
	value = String(value || '').trim();
	if (!/^(?:0[xX][0-9a-fA-F]+|[0-9]+)$/.test(value))
		return null;
	var n = Number(value);
	if (!Number.isInteger(n) || n < 0 || n > max)
		return null;
	return n;
}

function normalizeHex(value, maxBytes) {
	value = String(value || '').trim().replace(/\s+/g, '');
	if (/^0[xX]/.test(value))
		value = value.substring(2);
	if (!/^(?:[0-9a-fA-F]{2})*$/.test(value))
		return null;
	if (maxBytes && (value.length / 2) > maxBytes)
		return null;
	return value.toLowerCase();
}

function mibCategory(classId) {
	classId = Number(classId);
	if (classId === 2 || classId === 5 || classId === 6 || classId === 7 ||
	    classId === 131 || classId === 133 || classId === 134 || classId === 136 ||
	    classId === 137 || classId === 148 || classId === 157 || classId === 158 ||
	    classId === 159 || classId === 160 || classId === 256 || classId === 257 ||
	    classId === 264 || classId === 273 || classId === 274 || classId === 279 ||
	    classId === 287 || classId === 288 || classId === 289 || classId === 297 ||
	    classId === 307 || classId === 308 || classId === 318 || classId === 330 ||
	    classId === 331 || classId === 332 || classId === 335 || classId === 336 ||
	    classId === 340 || classId === 426 || classId === 440)
		return 'equipment';
	if (classId === 262 || classId === 263 || classId === 266 ||
	    classId === 268 || classId === 272 || classId === 277 ||
	    classId === 278 || classId === 280 || classId === 281)
		return 'gpon';
	if (classId === 11 || classId === 45 || classId === 46 || classId === 47 ||
	    classId === 48 || classId === 49 || classId === 50 || classId === 78 ||
	    classId === 79 || classId === 84 || classId === 130 || classId === 171 ||
	    classId === 298 || classId === 299 || classId === 300 || classId === 309 ||
	    classId === 310 || classId === 311 || classId === 329 || classId === 348)
		return 'bridge';
	if (classId === 24 || classId === 51 || classId === 52 || classId === 89 ||
	    classId === 135 || classId === 140 || classId === 144 || classId === 151 ||
	    classId === 152 || classId === 267 || classId === 276 || classId === 296 ||
	    classId === 312 || classId === 321 || classId === 322 || classId === 334 ||
	    classId === 341 || classId === 342 || classId === 343 || classId === 344 ||
	    classId === 425 || classId === 453 || classId === 454)
		return 'pm';
	if (classId === 53 || classId === 58 || classId === 138 || classId === 139 ||
	    classId === 141 || classId === 142 || classId === 143 || classId === 145 ||
	    classId === 146 || classId === 150 || classId === 153 || classId === 155)
		return 'voip';
	return 'vendor';
}

function fieldRow(label, node, desc) {
	return E('div', { 'class': 'cbi-value' }, [
		E('label', { 'class': 'cbi-value-title' }, label),
		E('div', { 'class': 'cbi-value-field' }, [
			node,
			desc ? E('div', { 'class': 'cbi-value-description' }, desc) : ''
		])
	]);
}

function notifyErr(op, err) {
	ui.addNotification(null, E('p', {}, _('%s failed: %s').format(op, err?.message || err)), 'error');
}

function injectStyle() {
	if (document.getElementById('xpon-net-style'))
		return;
	document.head.appendChild(E('style', { id: 'xpon-net-style' }, [
		'.xpon-toolbar{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:10px;margin:0 0 12px}',
		'.xpon-filters{display:flex;flex-wrap:wrap;align-items:center;gap:8px}',
		'.xpon-mono{font-family:monospace;font-size:12px;overflow-wrap:anywhere}',
		'.xpon-stat-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:12px;margin:0 0 14px}',
		'.xpon-box{border:1px solid var(--border-color-medium,#d4d4d4);border-radius:6px;padding:12px 14px;background:var(--background-color-high,#fff)}',
		'.xpon-box h3,.xpon-box h4{margin:0 0 8px}',
		'.xpon-report-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:8px;margin:8px 0 10px}',
		'.xpon-report-grid label{display:block;font-size:12px;opacity:.78;margin-bottom:3px}',
		'.xpon-diag-console{width:100%;font-family:monospace;font-size:12px;line-height:1.4;white-space:pre}'
	].join('')));
}

function kvTable(rows) {
	return E('table', { 'class': 'table' }, rows.map(function(r) {
		var val = (r[1] instanceof Node || Array.isArray(r[1])) ? r[1] : txt(r[1]);
		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td left', 'width': '33%' }, r[0]),
			E('td', { 'class': 'td left' }, val)
		]);
	}));
}

function devLabel(d) {
	if (!d)
		return 'xpon0';
	var name = d.name || ('xpon' + d.dev_id);
	return d.netdev ? '%s (%s)'.format(name, d.netdev) : name;
}

function matchDeviceForSection(sectionId, devices) {
	for (var i = 0; i < devices.length; i++) {
		var d = devices[i];
		if (d.name === sectionId || d.netdev === sectionId || ('xpon' + d.dev_id) === sectionId)
			return d;
	}
	return devices[0] || { dev_id: -1, netdev: '', name: sectionId };
}

return view.extend({
	configMap: null,
	eponMap: null,

	load: function() {
		return Promise.all([
			uci.load('xpon'),
			xpon.devices().catch(function() { return []; })
		]).then(function(res) {
			var devs = Array.isArray(res[1]) ? res[1] : [];
			var first = devs[0];
			return Promise.all([
				Promise.resolve(devs),
				first ? xpon.overview(first.dev_id, first.netdev || '').catch(function() { return {}; }) : Promise.resolve({}),
				first ? xpon.omciMibList(first.dev_id, first.netdev || '').catch(function() { return []; }) : Promise.resolve([])
			]);
		});
	},

	/**
	 * @param {device[]} devices 
	 * @returns any
	 */
	buildConfigMap: function(devices) {
		var m = new form.Map('xpon', null,
			_('Persistent settings applied automatically to the unified Linux xPON kernel stack on Save & Apply. Empty identity fields keep the kernel, Device Tree, or NVMEM defaults.'));

		var s = m.section(form.GridSection, 'pon-device', _('PON Devices'));
		s.anonymous = false;
		s.addremove = false;
		s.nodescriptions = true;
		s.modaltitle = function(section_id) {
			var d = matchDeviceForSection(section_id, devices);
			return _('PON Device — %s').format(devLabel(d));
		};

		s.tab('general', _('General'));
		s.tab('identity', _('ONU Identity'));
		s.tab('interop', _('Interoperability & Control'));

		var o;

		/* Summary column: Interface / Active kernel mode */
		o = s.option(form.DummyValue, '_iface', _('Interface'));
		o.modalonly = false;
		o.textvalue = function(section_id) {
			var d = matchDeviceForSection(section_id, devices);
			return d.netdev ? '%s (%s)'.format(d.netdev, d.label || d.tech_label || '-') : txt(d.label || d.tech_label);
		};

		/* Tab: General */
		o = s.taboption('general', form.ListValue, 'mode', _('PON mode'));
		o.value('', _('Keep kernel default'));
		var seenModes = {};
		devices.forEach(function(d) {
			(d.available_modes || []).forEach(function(am) {
				var key = am.tech_name;
				if (am.rx_rate_mbps && am.tx_rate_mbps)
					key = am.tech_name.toUpperCase() + ':' + am.rx_rate_mbps + '/' + am.tx_rate_mbps;
				if (!seenModes[key]) {
					seenModes[key] = true;
					o.value(am.tech_name, am.label || key);
				}
			});
		});
		if (!Object.keys(seenModes).length) {
			[ ['gpon', 'GPON (2488/1244 Mbps)'], ['xgspon', 'XGS-PON (9953/9953 Mbps)'],
			  ['xgpon', 'XG-PON (9953/2488 Mbps)'], ['epon', 'EPON (1250/1250 Mbps)'],
			  ['xepon', '10G-EPON (10312/10312 Mbps)'] ].forEach(function(v) {
				o.value(v[0], v[1]);
			});
		}
		o.description = _('Switching PON mode restarts the PHY, optical frontend, and MAC.');

		const types_omci = ['Other', 'SFU', 'HGU', 'MDU', 'SBU', 'MTU', 'CBU'];
		o = s.taboption('general', form.ListValue, 'onu_type', _('ONU type'));
		o.value('', _('Keep kernel value'));
		types_omci.forEach(function(name, idx) {
			o.value(String(idx), name);
		});
		o.validate = (section_id, value) => {
			for (const i in types_omci.concat("")) {
				if (value == String(i) || (types_omci[i]||"").toLowerCase() == (typeof value === "string" ? value.toLowerCase() : String(value))) {
					return true;
				}
			}
			return false;
		}

		/* Tab: ONU Identity */
		o = s.taboption('identity', form.Value, 'serial', _('Serial number'));
		o.datatype = 'maxlength(16)';
		o.placeholder = 'MTKT12345678';
		o.description = _('4 ASCII vendor characters + 8 hex digits (12 chars) or 16 hex digits.');

		o = s.taboption('identity', form.Value, 'vendor_id', _('Vendor ID'));
		o.modalonly = true;
		o.datatype = 'maxlength(4)';
		o.placeholder = 'MTKT';

		o = s.taboption('identity', form.Value, 'password', _('PLOAM password / SLID'));
		o.modalonly = true;
		o.password = true;
		o.datatype = 'maxlength(20)';

		o = s.taboption('identity', form.Value, 'xgs_registration_id', _('XGS-PON Registration ID'));
		o.modalonly = true;
		o.password = true;
		o.datatype = 'maxlength(36)';

		o = s.taboption('identity', form.Value, 'loid', _('LOID'));
		o.modalonly = true;
		o.datatype = 'maxlength(24)';

		o = s.taboption('identity', form.Value, 'loid_password', _('LOID password'));
		o.modalonly = true;
		o.password = true;
		o.datatype = 'maxlength(12)';

		o = s.taboption('identity', form.Value, 'equipment_id', _('Equipment ID'));
		o.modalonly = true;
		o.datatype = 'maxlength(20)';

		o = s.taboption('identity', form.Value, 'hw_version', _('Hardware version'));
		o.modalonly = true;
		o.datatype = 'maxlength(14)';

		o = s.taboption('identity', form.Value, 'sw_version_0', _('Software image 0 version'));
		o.modalonly = true;
		o.datatype = 'maxlength(14)';

		o = s.taboption('identity', form.Value, 'sw_version_1', _('Software image 1 version'));
		o.modalonly = true;
		o.datatype = 'maxlength(14)';

		o = s.taboption('identity', form.Value, 'omcc_version', _('OMCC version'));
		o.modalonly = true;
		o.placeholder = '0xA0';
		o.description = _('Decimal or hexadecimal byte value (e.g. 0x80, 0xA0, 0xA1).');

		/* Tab: Interoperability & Control */
		o = s.taboption('interop', form.ListValue, 'olt_profile', _('OLT profile'));
		[ ['auto', _('Auto detect from OLT-G')],
			['generic', _('Generic ITU-T G.988')],
			['nokia-alcl', _('Nokia / Alcatel-Lucent')],
			['dasan', _('DASAN')],
			['huawei', _('Huawei')],
			['fiberhome', _('FiberHome')],
			['zte', _('ZTE')],
			['adtran', _('Adtran')],
			['bt_pon', _('BT_PON')],
			['genexis', _('Genexis')],
			['tplink', _('TP-Link')],
			['zyxel', _('Zyxel')],
			['unspecified', _('Unspecified')]
		].forEach(function(v) { o.value(v[0], v[1]); });
		o.default = 'auto';

		o = s.taboption('interop', form.ListValue, 'olt_profile_force', _('Force OLT profile'));
		o.modalonly = true;
		[ ['unspecified', _('Do not force')],
			['generic', _('Generic')],
			['nokia-alcl', _('Nokia / Alcatel-Lucent')],
			['dasan', _('DASAN')],
			['huawei', _('Huawei')],
			['fiberhome', _('FiberHome')],
			['zte', _('ZTE')],
			['adtran', _('Adtran')],
			['bt_pon', _('BT_PON')],
			['genexis', _('Genexis')],
			['tplink', _('TP-Link')],
			['zyxel', _('Zyxel')]
		].forEach(function(v) { o.value(v[0], v[1]); });
		o.default = 'unspecified';

		o = s.taboption('interop', form.Value, 'veip_slot', _('VEIP slot'));
		o.modalonly = true;
		o.placeholder = 'auto';
		o.default = 'auto';
		o.rmempty = false;
		o.description = _('HGU Virtual Ethernet Interface Point slot: auto, slot byte (0x00..0x7f), port ID (0x0a01), or Cardholder ID (0x010a).');
		o.validate = function(section_id, value) {
			var v = String(value || '').trim().toLowerCase();
			if (!v || v === 'auto')
				return true;
			var n = parseUint(v, 0xffff);
			if (n == null)
				return _('Use auto, a slot byte (0x00..0x7f), port ID (0x0101..0x7f01), or Cardholder ID (0x0102..0x017f).');
			if (n === 0xff || n <= 0x7f ||
			    ((n & 0xff) === 0x01 && (n >> 8) <= 0x7f) ||
			    ((n >> 8) === 0x01 && (n & 0xff) >= 0x02 && (n & 0xff) <= 0x7f))
				return true;
			return _('Slot out of range (valid slots: 0x00..0x7f, or auto).');
		};

		o = s.taboption('interop', form.DummyValue, '_veip_scan', _('VEIP MIB scan'));
		o.modalonly = true;
		o.rawhtml = false;
		o.cfgvalue = function() { return ''; };
		o.renderWidget = function(section_id) {
			var d = matchDeviceForSection(section_id, devices);
			var statusEl = E('div', { 'class': 'cbi-value-description', 'style': 'margin-top:6px' },
				_('Scan live OMCI MIB MEs (47, 78, 130, 171, 5, 6, 329) to detect the OLT VEIP slot.'));

			var runScan = function(doApply, ev) {
				var btn = ev.currentTarget;
				btn.disabled = true;
				statusEl.textContent = doApply ? _('Scanning MIB and applying VEIP slot...') : _('Scanning live OMCI MIB...');
				return xpon.veipScan(d.dev_id, d.netdev || '', doApply).then(function(res) {
					if (res && res.disabled) {
						statusEl.textContent = res.reason || _('VEIP is only used in HGU mode.');
						return;
					}
					if (!res || !res.detected) {
						statusEl.textContent = _('No VEIP references found in live MIB (%d objects scanned).').format(res ? (res.mib_count || 0) : 0);
						return;
					}
					var srcText = (res.sources && res.sources.length) ? res.sources.slice(0, 3).join('; ') : res.confidence;
					var input = document.getElementById('widget.cbid.xpon.' + section_id + '.veip_slot');
					if (input)
						input.value = res.slot_hex;
					if (doApply && res.applied) {
						statusEl.textContent = _('Applied %s (port %s) from %s [%s].').format(res.slot_hex, res.port_hex, res.confidence, srcText);
						ui.addNotification(null, E('p', {}, _('VEIP slot %s (port %s) detected and applied.').format(res.slot_hex, res.port_hex)), 'info');
					} else {
						statusEl.textContent = _('Detected %s (port %s) via %s: %s').format(res.slot_hex, res.port_hex, res.confidence, srcText);
					}
				}).catch(function(err) {
					statusEl.textContent = _('VEIP scan failed: %s').format(err?.message || err);
					notifyErr(_('VEIP MIB scan'), err);
				}).finally(function() {
					btn.disabled = false;
				});
			};

			return E('div', {}, [
				E('div', { 'style': 'display:flex;flex-wrap:wrap;gap:6px;align-items:center' }, [
					E('button', {
						'type': 'button',
						'class': 'cbi-button cbi-button-action',
						'click': function(ev) { return runScan(false, ev); }
					}, _('Scan MIB')),
					E('button', {
						'type': 'button',
						'class': 'cbi-button cbi-button-apply',
						'click': function(ev) { return runScan(true, ev); }
					}, _('Scan & Apply'))
				]),
				statusEl
			]);
		};

		o = s.taboption('interop', form.Flag, 'omci_permissive', _('OMCI permissive mode'));
		o.modalonly = true;
		o.default = o.enabled;
		o.rmempty = false;
		o.description = _('Allow non-datapath interoperability fallbacks for OLT quirks.');

		o = s.taboption('interop', form.Flag, 'omci_fake', _('Fake unsupported OMCI responses'));
		o.modalonly = true;
		o.default = o.disabled;
		o.rmempty = false;
		o.description = _('Return OK with a kernel warning for unsupported non-datapath MEs. Datapath and core MEs are never faked.');

		o = s.taboption('interop', form.Flag, 'dying_gasp', _('Dying gasp'));
		o.modalonly = true;
		o.default = o.enabled;
		o.rmempty = false;

		o = s.taboption('interop', form.Flag, 'olt_reboot', _('Allow OLT-requested reboot'));
		o.modalonly = true;
		o.default = o.disabled;
		o.rmempty = false;

		o = s.taboption('interop', form.Flag, 'ctc_extension', _('CTC extensions'));
		o.modalonly = true;
		o.default = o.disabled;
		o.rmempty = false;
		o.description = _('Enable China Telecom (CTC) vendor extension MEs and OAM behavior.');

		/* Per-device OMCI Service Sync table */
		var svcSec = m.section(form.TableSection, 'services', _('OMCI Service Sync (Opt-in)'),
			_('Optionally synchronize OLT-provisioned OMCI services (IP Host WAN, IPTV Multicast, TR-069 CWMP) into OpenWrt UCI configs.'));
		svcSec.anonymous = true;
		svcSec.addremove = false;

		o = svcSec.option(form.DummyValue, 'device', _('PON Device'));
		o.cfgvalue = function(section_id) {
			return uci.get('xpon', section_id, 'device') || section_id;
		};

		o = svcSec.option(form.Flag, 'sync_ip_host', _('IP Host WAN (ME 134)'));
		o.default = o.disabled;
		o.rmempty = false;

		o = svcSec.option(form.Flag, 'sync_iptv', _('IPTV / Multicast (ME 309 / 310)'));
		o.default = o.disabled;
		o.rmempty = false;

		o = svcSec.option(form.Flag, 'sync_tr069', _('TR-069 / CWMP (ME 340)'));
		o.default = o.disabled;
		o.rmempty = false;

		return m;
	},

	/**
	 * @param {device[]} devices 
	 * @returns any
	 */
	buildEponMap: function(devices) {
		var m = new form.Map('xpon', null,
			_('Configure EPON local registration links. The OLT assigns wire LLIDs; MPCP and OAM processing run in the kernel.'));
		var s = m.section(form.TableSection, 'epon-link', _('Configured Local Links'));
		s.anonymous = true;
		s.addremove = true;

		var o = s.option(form.ListValue, 'device', _('PON Device'));
		devices.forEach(function(d) {
			var name = d.name || ('xpon' + d.dev_id);
			o.value(name, devLabel(d));
		});
		if (!devices.length)
			o.value('xpon0', 'xpon0');
		o.rmempty = false;

		o = s.option(form.Value, 'id', _('Local link ID'));
		o.datatype = 'min(1)';
		o.rmempty = false;

		o = s.option(form.Flag, 'enabled', _('Enable registration'));
		o.default = '1';
		o.rmempty = false;

		return m;
	},

	/**
	 * @param {device[]} devices 
	 * @returns any
	 */
	renderOmciTab: function(devices, initialOverview, initialMib) {
		var omciRuntimeBox = E('div');
		var mibTableBox = E('div');
		var mibCountEl = E('span', { 'style': 'opacity:.75;font-size:12px;margin-left:8px' });

		var selectedDev = devices[0] || { dev_id: -1, netdev: '', name: 'xpon0' };
		var devSelect = E('select', { 'class': 'cbi-input-select', 'style': devices.length > 1 ? 'margin-right:8px' : 'display:none' },
			devices.map(function(d) {
				return E('option', { 'value': String(d.dev_id) }, devLabel(d));
			}));

		var catFilter = E('select', { 'class': 'cbi-input-select', 'style': 'margin-right:6px' }, [
			E('option', { 'value': 'all' }, _('All categories')),
			E('option', { 'value': 'equipment' }, _('Equipment & Management')),
			E('option', { 'value': 'gpon' }, _('GPON / ANI')),
			E('option', { 'value': 'bridge' }, _('Bridge, VLAN, Multicast & UNI')),
			E('option', { 'value': 'pm' }, _('Performance Monitoring')),
			E('option', { 'value': 'voip' }, _('VoIP & POTS')),
			E('option', { 'value': 'vendor' }, _('Vendor & Other'))
		]);
		var searchInput = E('input', {
			'class': 'cbi-input-text',
			'type': 'text',
			'placeholder': _('Filter class, entity, name or hex...')
		});

		var currentOverview = initialOverview || {};
		var currentMib = initialMib || [];

		function reloadOmci() {
			return Promise.all([
				xpon.overview(selectedDev.dev_id, selectedDev.netdev || '').catch(function() { return currentOverview; }),
				xpon.omciMibList(selectedDev.dev_id, selectedDev.netdev || '').catch(function() { return currentMib; })
			]).then(function(res) {
				currentOverview = res[0] || {};
				currentMib = res[1] || [];
				paintRuntime();
				paintMib();
			});
		}

		devSelect.addEventListener('change', function() {
			var id = Number(devSelect.value);
			for (var i = 0; i < devices.length; i++) {
				if (devices[i].dev_id === id) {
					selectedDev = devices[i];
					break;
				}
			}
			reloadOmci();
		});

		function showMibEditor(obj) {
			var creating = !obj;
			var classNode = E('input', {
				'class': 'cbi-input-text', 'type': 'text',
				'value': creating ? '' : String(obj.class_id),
				'placeholder': '131', 'readonly': creating ? null : 'readonly'
			});
			var entityNode = E('input', {
				'class': 'cbi-input-text', 'type': 'text',
				'value': creating ? '' : hex(obj.entity_id, 4),
				'placeholder': '0x0000', 'readonly': creating ? null : 'readonly'
			});
			var maskNode = E('input', {
				'class': 'cbi-input-text', 'type': 'text',
				'value': creating ? '0x8000' : hex(obj.attr_mask || 0, 4),
				'placeholder': '0x8000'
			});
			var dataNode = E('textarea', {
				'class': 'cbi-input-text', 'rows': 5, 'style': 'width:100%;font-family:monospace',
				'placeholder': _('Hexadecimal attribute bytes (up to 256 bytes)')
			}, creating ? '' : (obj.data || ''));

			ui.showModal(creating ? _('Create OMCI MIB Object') : _('Edit OMCI MIB Object — %s').format(obj.name || ('ME ' + obj.class_id)), [
				fieldRow(_('Class ID'), classNode, _('G.988 Managed Entity class ID (0–65535).')),
				fieldRow(_('Entity ID'), entityNode, _('Decimal or 0x hex instance ID.')),
				fieldRow(_('Attribute mask'), maskNode, _('16-bit OMCI attribute bitmask.')),
				fieldRow(_('Attribute data'), dataNode, _('Packed hexadecimal bytes corresponding to the set mask bits.')),
				E('div', { 'class': 'right', 'style': 'margin-top:12px' }, [
					E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')),
					' ',
					E('button', {
						'class': 'btn cbi-button-positive important',
						'click': function() {
							var cid = parseUint(classNode.value, 0xffff);
							var eid = parseUint(entityNode.value, 0xffff);
							var mask = parseUint(maskNode.value, 0xffff);
							var raw = normalizeHex(dataNode.value, 256);
							if (cid == null || eid == null || mask == null || raw == null) {
								ui.addNotification(null, E('p', {}, _('Invalid class, entity, mask, or hex data.')), 'error');
								return;
							}
							return xpon.omciMibSet(selectedDev.dev_id, selectedDev.netdev || '', cid, eid, mask, raw).then(function() {
								ui.hideModal();
								ui.addNotification(null, E('p', {}, _('MIB object saved.')));
								return reloadOmci();
							}).catch(function(e) { notifyErr(_('MIB write'), e); });
						}
					}, creating ? _('Create') : _('Save'))
				])
			]);
		}

		function showMibDelete(obj) {
			ui.showModal(_('Delete MIB Object'), [
				E('p', {}, _('Delete class %d (%s), entity %s from the live kernel MIB?').format(
					obj.class_id, txt(obj.name), hex(obj.entity_id, 4))),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')),
					' ',
					E('button', {
						'class': 'btn cbi-button-negative important',
						'click': function() {
							return xpon.omciMibDelete(selectedDev.dev_id, selectedDev.netdev || '', obj.class_id, obj.entity_id).then(function() {
								ui.hideModal();
								ui.addNotification(null, E('p', {}, _('MIB object deleted.')));
								return reloadOmci();
							}).catch(function(e) { notifyErr(_('MIB delete'), e); });
						}
					}, _('Delete'))
				])
			]);
		}

		function showRawOmciModal() {
			var portNode = E('input', { 'class': 'cbi-input-text', 'type': 'text', 'value': '0', 'placeholder': '0 (OMCC)' });
			var pduNode = E('textarea', {
				'class': 'cbi-input-text', 'rows': 4, 'style': 'width:100%;font-family:monospace',
				'placeholder': _('Raw OMCI PDU in hex (44 bytes baseline or extended)')
			});
			ui.showModal(_('Transmit Raw OMCI PDU'), [
				fieldRow(_('GEM Port-ID'), portNode, _('0 uses the active OMCC GEM port.')),
				fieldRow(_('OMCI PDU (hex)'), pduNode),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')),
					' ',
					E('button', {
						'class': 'btn cbi-button-action important',
						'click': function() {
							var port = parseUint(portNode.value, 0xffff);
							var raw = normalizeHex(pduNode.value, 1980);
							if (port == null || !raw) {
								ui.addNotification(null, E('p', {}, _('Invalid port or hex PDU.')), 'error');
								return;
							}
							return xpon.omciRawTx(selectedDev.dev_id, selectedDev.netdev || '', raw, port).then(function() {
								ui.hideModal();
								ui.addNotification(null, E('p', {}, _('OMCI PDU transmitted.')));
							}).catch(function(e) { notifyErr(_('OMCI TX'), e); });
						}
					}, _('Transmit'))
				])
			]);
		}

		function paintRuntime() {
			var dev = currentOverview.device || {};
			var omci = currentOverview.omci || {};
			var tconts = currentOverview.tconts || [];
			var rules = currentOverview.rules || [];

			if (dev.is_ieee) {
				dom.content(omciRuntimeBox, E('div', { 'class': 'alert-message notice' },
					_('Current PON mode is %s (IEEE). OMCI applies only to ITU-T GPON / XG-PON / XGS-PON modes.').format(txt(dev.tech_label))));
				return;
			}

			var tcontRows = [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, _('Alloc-ID')),
					E('th', { 'class': 'th' }, _('ME ID')),
					E('th', { 'class': 'th' }, _('HW Slot')),
					E('th', { 'class': 'th' }, _('Policy')),
					E('th', { 'class': 'th' }, _('HW Active')),
					E('th', { 'class': 'th' }, _('GEM Count'))
				])
			];
			tconts.forEach(function(tc) {
				tcontRows.push(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, txt(tc.alloc_id)),
					E('td', { 'class': 'td' }, hex(tc.me_id, 4)),
					E('td', { 'class': 'td' }, txt(tc.hw_slot)),
					E('td', { 'class': 'td' }, txt(tc.policy)),
					E('td', { 'class': 'td' }, yesno(tc.hw_active)),
					E('td', { 'class': 'td' }, txt(tc.gem_count, '0'))
				]));
			});
			if (tcontRows.length === 1)
				tcontRows.push(E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', colspan: 6 }, _('No T-CONTs provisioned.')) ]));

			var ruleRows = [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, _('Rule ID')),
					E('th', { 'class': 'th' }, _('Origin')),
					E('th', { 'class': 'th' }, _('Dir')),
					E('th', { 'class': 'th' }, _('GEM')),
					E('th', { 'class': 'th' }, _('Alloc-ID')),
					E('th', { 'class': 'th' }, _('Match VID')),
					E('th', { 'class': 'th' }, _('Action')),
					E('th', { 'class': 'th' }, _('Offloaded'))
				])
			];
			rules.forEach(function(r) {
				ruleRows.push(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, hex(r.id, 8)),
					E('td', { 'class': 'td' }, txt(r.origin_name)),
					E('td', { 'class': 'td' }, txt(r.dir_name)),
					E('td', { 'class': 'td' }, txt(r.wire_id)),
					E('td', { 'class': 'td' }, txt(r.alloc_id)),
					E('td', { 'class': 'td' }, r.match_vid != null ? String(r.match_vid) : _('Any')),
					E('td', { 'class': 'td' }, txt(r.action_summary)),
					E('td', { 'class': 'td' }, yesno(r.offloaded))
				]));
			});
			if (ruleRows.length === 1)
				ruleRows.push(E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', colspan: 8 }, _('No datapath offload rules installed.')) ]));

			dom.content(omciRuntimeBox, E('div', {}, [
				E('div', { 'class': 'cbi-section' }, [
					E('h3', {}, _('OMCI Runtime Engine')),
					E('div', { 'class': 'right', 'style': 'margin-bottom:8px' }, [
						E('button', { 'type': 'button', 'class': 'btn', 'click': reloadOmci }, _('Refresh')),
						' ',
						E('button', { 'type': 'button', 'class': 'btn cbi-button-action', 'click': showRawOmciModal }, _('Send Raw PDU')),
						' ',
						E('button', {
							'type': 'button', 'class': 'btn cbi-button-negative',
							'click': function() {
								ui.showModal(_('Reset OMCI MIB'), [
									E('p', {}, _('Reset the live OMCI MIB to baseline? The OLT will re-provision services.')),
									E('div', { 'class': 'right' }, [
										E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')),
										' ',
										E('button', {
											'class': 'btn cbi-button-negative important',
											'click': function() {
												ui.hideModal();
												return xpon.omciMibReset(selectedDev.dev_id, selectedDev.netdev || '').then(function() {
													ui.addNotification(null, E('p', {}, _('OMCI MIB reset completed.')));
													return reloadOmci();
												}).catch(function(e) { notifyErr(_('MIB reset'), e); });
											}
										}, _('Reset MIB'))
									])
								]);
							}
						}, _('Reset MIB'))
					]),
					kvTable([
						[ _('Control Owner'), txt(omci.owner_name) ],
						[ _('Channel Up / Operational'), '%s / %s'.format(yesno(omci.channel_up), yesno(omci.operational)) ],
						[ _('ONU-ID / OMCC GEM'), '%s / %s'.format(txt(omci.onu_id), txt(omci.omcc_gem_port)) ],
						[ _('Effective OLT Profile'), txt(omci.olt_profile_name) ],
						[ _('Active Quirks'), (omci.olt_quirk_names || []).join(', ') || _('None') ],
						[ _('OLT Vendor / Equip / Ver'), '%s / %s / %s'.format(txt(omci.olt_vendor_label || omci.olt_vendor), txt(omci.olt_equip_id), txt(omci.olt_version)) ],
						[ _('MIB Sync / Objects'), '%s / %s'.format(txt(omci.mib_sync, '0'), txt(omci.mib_objects, '0')) ],
						[ _('RX / TX Packets'), '%s / %s'.format(txt(omci.rx_packets, '0'), txt(omci.tx_packets, '0')) ],
						[ _('RX Dropped / TX Errors'), '%s / %s'.format(txt(omci.rx_dropped, '0'), txt(omci.tx_errors, '0')) ],
						[ _('Unsupported / Fake OK'), '%s / %s'.format(txt(omci.unsupported, '0'), txt(omci.fake_responses, '0')) ]
					])
				]),
				E('div', { 'class': 'cbi-section' }, [
					E('h3', {}, _('T-CONTs')),
					E('table', { 'class': 'table' }, tcontRows)
				]),
				E('div', { 'class': 'cbi-section' }, [
					E('h3', {}, _('Offload Rules')),
					E('table', { 'class': 'table' }, ruleRows)
				])
			]));
		}

		function paintMib() {
			var cat = catFilter.value;
			var q = String(searchInput.value || '').trim().toLowerCase();
			var filtered = currentMib.filter(function(o) {
				if (cat !== 'all' && mibCategory(o.class_id) !== cat)
					return false;
				if (q) {
					var hay = [
						String(o.class_id),
						hex(o.entity_id, 4),
						String(o.name || ''),
						String(o.data || '')
					].join(' ').toLowerCase();
					if (hay.indexOf(q) < 0)
						return false;
				}
				return true;
			}).sort(function(a, b) {
				return (Number(a.class_id) - Number(b.class_id)) ||
				       (Number(a.entity_id) - Number(b.entity_id));
			});

			mibCountEl.textContent = _('%d of %d object(s)').format(filtered.length, currentMib.length);

			var rows = [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, _('Class')),
					E('th', { 'class': 'th' }, _('Entity')),
					E('th', { 'class': 'th' }, _('Managed Entity')),
					E('th', { 'class': 'th' }, _('Mask')),
					E('th', { 'class': 'th' }, _('Attribute Data')),
					E('th', { 'class': 'th right' }, _('Actions'))
				])
			];
			filtered.forEach(function(o) {
				rows.push(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, String(o.class_id)),
					E('td', { 'class': 'td', 'style': 'font-family:monospace' }, hex(o.entity_id, 4)),
					E('td', { 'class': 'td' }, txt(o.name)),
					E('td', { 'class': 'td', 'style': 'font-family:monospace' }, hex(o.attr_mask || 0, 4)),
					E('td', { 'class': 'td', 'style': 'font-family:monospace;word-break:break-all' }, o.data || '-'),
					E('td', { 'class': 'td right nowrap' }, [
						E('button', { 'type': 'button', 'class': 'btn cbi-button-action', 'click': function() { showMibEditor(o); } }, _('Edit')),
						' ',
						E('button', { 'type': 'button', 'class': 'btn cbi-button-negative', 'click': function() { showMibDelete(o); } }, _('Delete'))
					])
				]));
			});
			if (rows.length === 1)
				rows.push(E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', colspan: 6 }, _('No MIB objects match the current filter.')) ]));

			dom.content(mibTableBox, E('table', { 'class': 'table' }, rows));
		}

		catFilter.addEventListener('change', paintMib);
		searchInput.addEventListener('input', paintMib);
		paintRuntime();
		paintMib();

		return {
			node: E('div', {}, [
				devices.length > 1 ? E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('PON Device')),
					E('div', { 'class': 'cbi-value-field' }, [ devSelect ])
				]) : '',
				omciRuntimeBox,
				E('div', { 'class': 'cbi-section' }, [
					E('h3', {}, _('OMCI MIB Inspector')),
					E('div', { 'style': 'margin-bottom:8px;display:flex;flex-wrap:wrap;gap:6px;align-items:center' }, [
						catFilter,
						searchInput,
						mibCountEl,
						E('button', { 'type': 'button', 'class': 'btn cbi-button-add', 'style': 'margin-left:auto', 'click': function() { showMibEditor(null); } }, _('Create MIB Object'))
					]),
					mibTableBox
				])
			]),
			refresh: reloadOmci
		};
	},

	renderEponTab: function(devices, initialOverview, eponFormNode) {
		var runtimeBox = E('div');
		var reportResult = E('div', { 'style': 'font-family:monospace;margin-top:6px' });
		var currentOverview = initialOverview || {};
		var selectedDev = devices[0] || { dev_id: -1, netdev: '', name: 'xpon0' };

		var devSelect = E('select', { 'class': 'cbi-input-select', 'style': devices.length > 1 ? '' : 'display:none' },
			devices.map(function(d) {
				return E('option', { 'value': String(d.dev_id) }, devLabel(d));
			}));

		function reloadEpon() {
			return xpon.overview(selectedDev.dev_id, selectedDev.netdev || '').then(function(ov) {
				currentOverview = ov || {};
				paint();
			}).catch(function() {});
		}

		devSelect.addEventListener('change', function() {
			var id = Number(devSelect.value);
			for (var i = 0; i < devices.length; i++) {
				if (devices[i].dev_id === id) {
					selectedDev = devices[i];
					break;
				}
			}
			reloadEpon();
		});

		function showRawOamModal() {
			var linkNode = E('input', { 'class': 'cbi-input-text', 'type': 'text', 'value': '1' });
			var frameNode = E('textarea', {
				'class': 'cbi-input-text', 'rows': 4, 'style': 'width:100%;font-family:monospace',
				'placeholder': _('Raw IEEE 802.3ah OAM frame in hex')
			});
			ui.showModal(_('Transmit Raw OAM Frame'), [
				fieldRow(_('Local Link ID'), linkNode),
				fieldRow(_('OAM Frame (hex)'), frameNode),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')),
					' ',
					E('button', {
						'class': 'btn cbi-button-action important',
						'click': function() {
							var lid = parseUint(linkNode.value, 0xffffffff);
							var raw = normalizeHex(frameNode.value, 1514);
							if (lid == null || !raw) {
								ui.addNotification(null, E('p', {}, _('Invalid link ID or hex frame.')), 'error');
								return;
							}
							return xpon.oamRawTx(selectedDev.dev_id, selectedDev.netdev || '', raw, lid).then(function() {
								ui.hideModal();
								ui.addNotification(null, E('p', {}, _('OAM frame transmitted.')));
							}).catch(function(e) { notifyErr(_('OAM TX'), e); });
						}
					}, _('Transmit'))
				])
			]);
		}

		function paint() {
			var dev = currentOverview.device || {};
			var oam = currentOverview.oam || {};
			var links = currentOverview.links || [];

			if (!dev.is_ieee) {
				dom.content(runtimeBox, E('div', { 'class': 'alert-message notice' },
					_('Current PON mode is %s (ITU-T). Switch PON mode to EPON or 10G-EPON in Configuration to activate EPON/OAM runtime links.').format(txt(dev.tech_label))));
				return;
			}

			var lrows = [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, _('Link ID')),
					E('th', { 'class': 'th' }, _('Assigned LLID')),
					E('th', { 'class': 'th' }, _('MAC Address')),
					E('th', { 'class': 'th' }, _('MPCP State')),
					E('th', { 'class': 'th' }, _('Admin')),
					E('th', { 'class': 'th' }, _('RTT / Drift')),
					E('th', { 'class': 'th' }, _('Crypto')),
					E('th', { 'class': 'th right' }, _('Action'))
				])
			];
			links.forEach(function(l) {
				lrows.push(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, txt(l.id)),
					E('td', { 'class': 'td' }, l.link_state === 3 ? hex(l.wire_id, 4) : '-'),
					E('td', { 'class': 'td' }, txt(l.mac_addr)),
					E('td', { 'class': 'td' }, txt(l.link_state_name)),
					E('td', { 'class': 'td' }, l.enabled ? _('Enabled') : _('Disabled')),
					E('td', { 'class': 'td' }, '%s / %s'.format(txt(l.rtt_tq, '0'), txt(l.time_drift, '0'))),
					E('td', { 'class': 'td' }, txt(l.crypto_state_name, 'off')),
					E('td', { 'class': 'td right' }, [
						E('button', {
							'type': 'button',
							'class': 'btn ' + (l.enabled ? 'cbi-button-negative' : 'cbi-button-positive'),
							'click': function() {
								return xpon.linkSet(selectedDev.dev_id, selectedDev.netdev || '', l.id, l.enabled ? 0 : 1).then(reloadEpon)
									.catch(function(e) { notifyErr(_('Link toggle'), e); });
							}
						}, l.enabled ? _('Disable') : _('Enable'))
					])
				]));
			});
			if (lrows.length === 1)
				lrows.push(E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', colspan: 8 }, _('No EPON links reported.')) ]));

			dom.content(runtimeBox, E('div', {}, [
				E('div', { 'class': 'cbi-section' }, [
					E('h3', {}, _('EPON / OAM Runtime')),
					E('div', { 'class': 'right', 'style': 'margin-bottom:8px' }, [
						E('button', { 'type': 'button', 'class': 'btn', 'click': reloadEpon }, _('Refresh')),
						' ',
						E('button', { 'type': 'button', 'class': 'btn cbi-button-action', 'click': showRawOamModal }, _('Send Raw OAM'))
					]),
					kvTable([
						[ _('Control Owner'), txt(oam.owner_name) ],
						[ _('Active / Discovery State'), '%s / %s'.format(yesno(oam.active), txt(oam.oam_state_name)) ],
						[ _('Remote OUI / Extension'), '%s / %s'.format(txt(oam.remote_oui), txt(oam.ext_name, 'none')) ],
						[ _('OAM RX / TX / Dropped / Err'), '%s / %s / %s / %s'.format(
							txt(oam.rx_packets, '0'), txt(oam.tx_packets, '0'),
							txt(oam.rx_dropped, '0'), txt(oam.tx_errors, '0')) ]
					])
				]),
				E('div', { 'class': 'cbi-section' }, [
					E('h3', {}, _('Local Links (LLIDs)')),
					E('table', { 'class': 'table' }, lrows)
				])
			]));
		}

		var rLink = E('input', { 'class': 'cbi-input-text', 'type': 'number', 'value': '1', 'min': '1', 'style': 'width:80px' });
		var rQueue = E('input', { 'class': 'cbi-input-text', 'type': 'number', 'value': '0', 'min': '0', 'max': '7', 'style': 'width:80px' });
		var rSet = E('input', { 'class': 'cbi-input-text', 'type': 'number', 'value': '0', 'min': '0', 'max': '7', 'style': 'width:80px' });
		var rSets = E('input', { 'class': 'cbi-input-text', 'type': 'number', 'value': '1', 'min': '1', 'max': '8', 'style': 'width:80px' });
		var rThresh = E('input', { 'class': 'cbi-input-text', 'type': 'number', 'value': '0', 'min': '0', 'style': 'width:110px' });

		var reportBox = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('MPCP REPORT Thresholds')),
			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, _('Link ID')),
					E('th', { 'class': 'th' }, _('Queue')),
					E('th', { 'class': 'th' }, _('Report Set')),
					E('th', { 'class': 'th' }, _('Total Sets')),
					E('th', { 'class': 'th' }, _('Threshold (TQ)')),
					E('th', { 'class': 'th right' }, _('Actions'))
				]),
				E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, rLink),
					E('td', { 'class': 'td' }, rQueue),
					E('td', { 'class': 'td' }, rSet),
					E('td', { 'class': 'td' }, rSets),
					E('td', { 'class': 'td' }, rThresh),
					E('td', { 'class': 'td right nowrap' }, [
						E('button', {
							'type': 'button', 'class': 'btn',
							'click': function() {
								var id = parseUint(rLink.value, 0xffffffff);
								var q = parseUint(rQueue.value, 255);
								var st = parseUint(rSet.value, 255);
								if (id == null || q == null || st == null) return;
								return xpon.reportGet(selectedDev.dev_id, selectedDev.netdev || '', id, q, st).then(function(rep) {
									rSets.value = String(rep.sets || 1);
									rThresh.value = String(rep.threshold_tq || 0);
									reportResult.textContent = _('Read Link %d Queue %d Set %d/%d -> threshold=%d TQ').format(
										rep.id, rep.queue, rep.set, rep.sets, rep.threshold_tq);
								}).catch(function(e) { notifyErr(_('REPORT get'), e); });
							}
						}, _('Query')),
						' ',
						E('button', {
							'type': 'button', 'class': 'btn cbi-button-action',
							'click': function() {
								var id = parseUint(rLink.value, 0xffffffff);
								var q = parseUint(rQueue.value, 255);
								var st = parseUint(rSet.value, 255);
								var sts = parseUint(rSets.value, 255);
								var th = parseUint(rThresh.value, 0xffffffff);
								if (id == null || q == null || st == null || sts == null || th == null) return;
								return xpon.reportSet(selectedDev.dev_id, selectedDev.netdev || '', id, q, st, sts, th).then(function() {
									reportResult.textContent = _('Updated Link %d Queue %d Set %d/%d -> threshold=%d TQ').format(
										id, q, st, sts, th);
								}).catch(function(e) { notifyErr(_('REPORT set'), e); });
							}
						}, _('Apply'))
					])
				])
			]),
			reportResult
		]);

		paint();

		return {
			node: E('div', {}, [
				devices.length > 1 ? E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('PON Device')),
					E('div', { 'class': 'cbi-value-field' }, [ devSelect ])
				]) : '',
				runtimeBox,
				eponFormNode,
				reportBox
			]),
			refresh: reloadEpon
		};
	},

	renderDiagTab: function(initialOverview) {
		injectStyle();
		var summaryWrap = E('div', {});
		var gemsWrap = E('div', { 'style': 'margin-top:10px' });
		var statusTableWrap = E('div', {});
		var currentRawText = '';
		var currentCmd = 'xpon-report --compact';
		var cmdHistory = [];
		var histIdx = -1;

		var pOmciDump = E('input', { 'type': 'checkbox', 'class': 'cbi-input-checkbox', 'checked': true });
		var pDmesgLog = E('input', { 'type': 'checkbox', 'class': 'cbi-input-checkbox' });
		var pMask = E('input', { 'type': 'checkbox', 'class': 'cbi-input-checkbox', 'checked': true });
		var pMonitor = E('input', { 'type': 'checkbox', 'class': 'cbi-input-checkbox' });
		var pPloamLog = E('input', { 'class': 'cbi-input-text', 'type': 'number', 'min': '0', 'max': '100000', 'value': '0', 'style': 'width:90px' });
		var pOmciLog = E('input', { 'class': 'cbi-input-text', 'type': 'number', 'min': '0', 'max': '100000', 'value': '0', 'style': 'width:90px' });

		var cliInput = E('input', {
			'type': 'text',
			'class': 'cbi-input-text',
			'value': 'xpon-report --compact',
			'placeholder': 'xpon-report --compact | xponctl overview | xpon-diag trace | dmesg --xpon',
			'style': 'flex:1;min-width:260px;font-family:monospace'
		});
		var filterInput = E('input', {
			'type': 'text',
			'class': 'cbi-input-text',
			'placeholder': _('Filter output lines...'),
			'style': 'width:220px'
		});
		var consoleMeta = E('span', { 'class': 'xpon-mono', 'style': 'opacity:.78' }, '');
		var consoleArea = E('textarea', {
			'id': 'xpon-diag-console',
			'class': 'xpon-diag-console',
			'readonly': 'readonly',
			'wrap': 'off',
			'rows': '26'
		}, [ _('Loading diagnostics...') ]);

		function triggerDownload(filename, mime, content) {
			var blob = new Blob([ content ], { type: mime });
			var url = URL.createObjectURL(blob);
			var a = document.createElement('a');
			a.href = url;
			a.download = filename;
			document.body.appendChild(a);
			a.click();
			document.body.removeChild(a);
			setTimeout(function() { URL.revokeObjectURL(url); }, 1000);
		}

		function tsSlug() {
			return new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19);
		}

		var safePduClasses = [
			'002d', '002f', '0054', '0082', '00ab', '0106', '010a',
			'010c', '0115', '0116', '0119', '0135', '0136'
		];

		function redactSecrets(val) {
			var secretKeys = {
				serial: true, password: true, reg_id: true, loid: true,
				loid_password: true, pppoe_pass: true, key: true
			};
			if (Array.isArray(val))
				return val.map(redactSecrets);
			if (val && typeof val === 'object') {
				var out = {};
				Object.keys(val).forEach(function(k) {
					if (secretKeys[k] && val[k] != null && val[k] !== '' && val[k] !== '-')
						out[k] = '<REDACTED>';
					else
						out[k] = redactSecrets(val[k]);
				});
				return out;
			}
			/* OMCI PDUs carry the serial and provisioned credentials in
			 * clear; same rule as mask_diag_text() in xpon.agent. */
			if (typeof val === 'string')
				return val.replace(/(pdu=[0-9a-f]{8})([0-9a-f]{4})([0-9a-f]{4})([0-9a-f]+)/gi, function(all, head, cls, inst) {
					return safePduClasses.indexOf(cls.toLowerCase()) >= 0 ? all : head + cls + inst + '<REDACTED>';
				});
			return val;
		}

		function b64ToBytes(b64) {
			var bin = atob(b64 || '');
			var arr = new Uint8Array(bin.length);
			for (var i = 0; i < bin.length; i++)
				arr[i] = bin.charCodeAt(i);
			return arr;
		}

		function readParamArgs() {
			return [
				parseUint(pPloamLog.value, 100000) ?? 0,
				parseUint(pOmciLog.value, 100000) ?? 0,
				pOmciDump.checked ? 1 : 0,
				pDmesgLog.checked ? 1 : 0,
				pMask.checked ? 1 : 0,
				pMonitor.checked ? 1 : 0
			];
		}

		function paintSummary(ov) {
			ov = ov || {};
			var dev = ov.device || {};
			var st = ov.state || {};
			var hw = ov.hw || {};
			var ploam = ov.ploam || {};
			var telem = ov.telemetry || {};
			var crypto = ov.crypto || {};
			var omci = ov.omci || {};
			var tconts = ov.tconts || [];
			var gems = ov.gems || [];

			var techLabel = txt(dev.label || dev.tech_label);
			var onuType = txt(dev.onu_type_name);
			var ploamState = dev.is_ieee
				? _('Registration %s').format(txt(st.registration))
				: txt(ploam.state_label || (ploam.state ? 'O' + ploam.state : 'O1'));

			var rows = [
				[ _('Interface / Mode'), '%s (%s, %s)'.format(txt(dev.netdev), techLabel, onuType) ],
				[ _('Link / PLOAM / ONU-ID / EqD'), '%s / %s / %s / %s'.format(
					st.carrier ? _('Up') : (st.los ? _('LOS') : _('Down')),
					ploamState,
					txt(ploam.onu_id != null ? ploam.onu_id : hw.onu_id),
					txt(ploam.eqd != null ? ploam.eqd : hw.eqd)) ],
				[ _('Optical RX / TX Power'), '%s / %s'.format(fmtFixed(telem.rx_dbm, 2, 'dBm'), fmtFixed(telem.tx_dbm, 2, 'dBm')) ],
				[ _('Transceiver (BoB / Die / V / Bias)'), '%s / %s / %s / %s'.format(
					fmtFixed(telem.bosa_temp_c, 1, '°C'),
					fmtFixed(telem.temp_c, 1, '°C'),
					fmtFixed(telem.voltage_v, 3, 'V'),
					fmtFixed(telem.bias_ma, 2, 'mA')) ],
				[ _('FEC (DS/US) & Errors (BIP/CRC/HEC/LOF)'), '%s/%s (%s/%s corr/uncorr) — %s/%s/%s/%s'.format(
					hw.fec_ds ? _('On') : _('Off'),
					hw.fec_us ? _('On') : _('Off'),
					txt(hw.fec_corr_cw, '0'),
					txt(hw.fec_uncorr_cw, '0'),
					txt(hw.bip_errors, '0'),
					txt(hw.rx_crc_errors, '0'),
					txt(hw.rx_hec_errors, '0'),
					txt(hw.rx_lof, '0')) ],
				[ _('Encryption'), '%s (key %s, exchanges %s)'.format(
					txt(crypto.mode_name), txt(crypto.key_index, '0'), txt(crypto.exchanges, '0')) ],
				[ _('OMCI Channel / OLT / MIB'), '%s — %s (%s) — %s RX / %s TX / %s fake / %s MEs'.format(
					omci.channel_up ? (omci.operational ? _('Operational') : _('Channel Up')) : _('Down'),
					txt(omci.olt_vendor_label),
					txt(omci.olt_profile_name),
					txt(omci.rx_packets, '0'),
					txt(omci.tx_packets, '0'),
					txt(omci.fake_responses, '0'),
					txt(omci.mib_objects, '0')) ]
			];
			if (dev.onu_type === 2) {
				rows.push([ _('HGU VEIP Slot / Port'), '%s / %s'.format(
					txt(omci.veip_slot_hex), txt(omci.veip_port_hex)) ]);
			}
			dom.content(summaryWrap, kvTable(rows));

			var gemRows = [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, _('GEM Port')),
					E('th', { 'class': 'th' }, _('Alloc-ID')),
					E('th', { 'class': 'th' }, _('ME ID')),
					E('th', { 'class': 'th' }, _('Direction')),
					E('th', { 'class': 'th' }, _('Encryption')),
					E('th', { 'class': 'th' }, _('HW Active')),
					E('th', { 'class': 'th' }, _('RX / TX Packets'))
				])
			];
			gems.forEach(function(g) {
				gemRows.push(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, txt(g.gem_port_id)),
					E('td', { 'class': 'td' }, txt(g.alloc_id)),
					E('td', { 'class': 'td xpon-mono' }, hex(g.me_id, 4)),
					E('td', { 'class': 'td' }, txt(g.direction_name)),
					E('td', { 'class': 'td' }, '%s (%s)'.format(txt(g.crypto_mode_name), txt(g.crypto_state_name))),
					E('td', { 'class': 'td' }, yesno(g.hw_active)),
					E('td', { 'class': 'td xpon-mono' }, '%s / %s'.format(txt(g.rx_packets, '0'), txt(g.tx_packets, '0')))
				]));
			});
			if (gemRows.length === 1) {
				gemRows.push(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td', colspan: 7 },
						tconts.length ? _('No GEM ports allocated (%d T-CONT(s)).').format(tconts.length) : _('No T-CONTs or GEM ports allocated.'))
				]));
			}
			dom.content(gemsWrap, E('table', { 'class': 'table' }, gemRows));
		}

		function applyConsoleFilter() {
			var needle = (filterInput.value || '').trim().toLowerCase();
			var lines = currentRawText ? currentRawText.split('\n') : [];
			var out = needle ? lines.filter(function(l) {
				return l.toLowerCase().indexOf(needle) !== -1;
			}) : lines;
			consoleArea.value = out.join('\n');
			consoleArea.rows = Math.max(18, Math.min(40, out.length + 1));
			consoleMeta.textContent = needle ?
				_('%s — showing %d / %d lines').format(currentCmd, out.length, lines.length) :
				_('%s — %d lines').format(currentCmd, lines.length);
		}

		function setConsoleOutput(cmdLabel, bodyText) {
			currentCmd = cmdLabel;
			currentRawText = '# ' + cmdLabel + '\n' + (bodyText || '');
			applyConsoleFilter();
		}

		function runCli(cmdStr) {
			var cmd = String(cmdStr || cliInput.value || '').trim();
			if (!cmd)
				return Promise.resolve();
			cliInput.value = cmd;
			if (cmdHistory[cmdHistory.length - 1] !== cmd)
				cmdHistory.push(cmd);
			histIdx = cmdHistory.length;
			consoleArea.value = '# ' + cmd + '\n' + _('Running...');
			return xpon.diagCli(cmd).then(function(res) {
				setConsoleOutput(cmd, (res && res.output != null) ? res.output : '');
				if (cmd.indexOf('xpon-diag') === 0)
					return refreshStatus();
			}).catch(function(e) {
				setConsoleOutput(cmd, _('Error: %s').format(e?.message || e));
			});
		}

		function paintStatus(st) {
			st = st || {};
			var loaded = !!st.loaded;
			var avail = !!st.available;
			var prm = st.params || {};
			var stats = st.stats || {};
			var monIfs = st.monitor_ifaces || [];

			if (loaded) {
				if (prm.omci_dump != null) pOmciDump.checked = !!prm.omci_dump;
				if (prm.dmesg_log != null) pDmesgLog.checked = !!prm.dmesg_log;
				if (prm.mask != null) pMask.checked = !!prm.mask;
				if (prm.monitor != null) pMonitor.checked = !!prm.monitor;
				if (prm.ploam_log != null) pPloamLog.value = String(prm.ploam_log);
				if (prm.omci_log != null) pOmciLog.value = String(prm.omci_log);
			}

			var rows = [
				[ _('Kernel Tracer (xpon-diag.ko)'),
				  loaded ? _('Loaded (%s / %s B trace buffer)').format(txt(stats.trace_bytes, '0'), txt(stats.ring_size, '262144'))
				         : (avail ? _('Unloaded (idle, zero runtime overhead)') : _('Module missing (install kmod-xpon-diag)')) ]
			];
			if (loaded) {
				rows.push([ _('PLOAM RX / TX'), '%s / %s'.format(txt(stats.ploam_rx, '0'), txt(stats.ploam_tx, '0')) ]);
				rows.push([ _('OMCI RX / TX / Faked / Errors'), '%s / %s / %s / %s'.format(txt(stats.omci_rx, '0'), txt(stats.omci_tx, '0'), txt(stats.omci_fake, '0'), txt(stats.omci_err, '0')) ]);
				if (stats.omci_rtt_samples) {
					rows.push([ _('OMCI RTT (avg / max / samples)'), '%s us / %s us (%s)'.format(
						txt(stats.omci_rtt_avg_us, '0'), txt(stats.omci_rtt_max_us, '0'), txt(stats.omci_rtt_samples, '0')) ]);
				}
				rows.push([ _('T-CONT / GEM Events'), '%s / %s'.format(txt(stats.tcont, '0'), txt(stats.gem, '0')) ]);
				if (prm.monitor || monIfs.length) {
					var ifList = monIfs.length
						? monIfs.map(function(i) { return '%s (%s)'.format(i.name, i.up ? _('up') : _('down')); }).join(', ')
						: 'xponmon0';
					rows.push([ _('Capture Interface'), E('div', {}, [
						E('div', { 'class': 'xpon-mono' }, ifList),
						E('div', { 'class': 'cbi-value-description' },
							_('EtherType 0x88b5 capture: run tcpdump -i xponmon0 -w - or Wireshark sshdump with xpon_diag.lua.'))
					]) ]);
				}
			}
			rows.push([ _('Controls'), E('div', { 'class': 'xpon-filters' }, [
				E('button', {
					'type': 'button',
					'class': 'cbi-button cbi-button-apply',
					'disabled': loaded || !avail,
					'click': function() {
						var args = readParamArgs();
						return xpon.diagControl('load', args[0], args[1], args[2], args[3], args[4], args[5])
							.then(function(next) { paintStatus(next); return runCli('xpon-diag trace'); })
							.catch(function(e) { notifyErr(_('Load xpon-diag'), e); });
					}
				}, _('Load Module')),
				E('button', {
					'type': 'button',
					'class': 'cbi-button cbi-button-reset',
					'disabled': !loaded,
					'click': function() {
						return xpon.diagControl('unload', -1, -1, -1, -1, -1, -1)
							.then(function(next) { paintStatus(next); })
							.catch(function(e) { notifyErr(_('Unload xpon-diag'), e); });
					}
				}, _('Unload Module')),
				E('button', {
					'type': 'button',
					'class': 'cbi-button cbi-button-negative',
					'disabled': !loaded,
					'click': function() {
						return xpon.diagControl('clear', -1, -1, -1, -1, -1, -1)
							.then(function(next) { paintStatus(next); return runCli('xpon-diag trace'); })
							.catch(function(e) { notifyErr(_('Clear ring'), e); });
					}
				}, _('Clear Ring')),
				E('button', {
					'type': 'button',
					'class': 'cbi-button cbi-button-neutral',
					'click': refreshStatus
				}, _('Refresh'))
			]) ]);

			dom.content(statusTableWrap, kvTable(rows));
		}

		function refreshSummary() {
			return xpon.overview(-1, '').then(paintSummary).catch(function() {});
		}

		function refreshStatus() {
			return xpon.diagStatus().then(paintStatus).catch(function(e) { notifyErr(_('Diagnostics status'), e); });
		}

		function refreshAll() {
			return Promise.all([
				refreshSummary(),
				refreshStatus(),
				runCli(currentCmd || 'xpon-report --compact')
			]);
		}

		cliInput.addEventListener('keydown', function(ev) {
			if (ev.key === 'Enter') {
				ev.preventDefault();
				runCli(cliInput.value);
			} else if (ev.key === 'ArrowUp' && cmdHistory.length) {
				ev.preventDefault();
				histIdx = Math.max(0, histIdx - 1);
				cliInput.value = cmdHistory[histIdx] || '';
			} else if (ev.key === 'ArrowDown' && cmdHistory.length) {
				ev.preventDefault();
				histIdx = Math.min(cmdHistory.length, histIdx + 1);
				cliInput.value = cmdHistory[histIdx] || '';
			}
		});
		filterInput.addEventListener('input', applyConsoleFilter);

		var presets = [
			[ _('Full Details (xpon-report)'), 'xpon-report --full' ],
			[ _('Compact OLT Report'), 'xpon-report --compact' ],
			[ _('xpon-diag trace'), 'xpon-diag trace' ],
			[ _('xpon-diag snapshot'), 'xpon-diag snapshot' ],
			[ _('xponctl overview'), 'xponctl overview' ],
			[ _('xponctl ploam'), 'xponctl ploam' ],
			[ _('xponctl omci status'), 'xponctl omci status' ],
			[ _('xponctl tconts'), 'xponctl tconts' ],
			[ _('xponctl gems'), 'xponctl gems' ],
			[ _('xponctl rules'), 'xponctl rules' ],
			[ _('dmesg (xPON)'), 'dmesg --xpon' ],
			[ _('help'), 'help' ]
		];

		var summarySection = E('div', { 'class': 'cbi-section' }, [
			E('div', { 'class': 'xpon-toolbar' }, [
				E('h3', { 'style': 'margin:0' }, _('Live Link & Hardware Diagnostics')),
				E('button', {
					'type': 'button',
					'class': 'cbi-button cbi-button-neutral',
					'click': refreshSummary
				}, _('Refresh'))
			]),
			summaryWrap,
			gemsWrap
		]);

		paintSummary(initialOverview);

		var tracerSection = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('xpon-diag Kernel Tracer')),
			E('div', { 'class': 'cbi-section-descr' },
				_('Optional loadable tracer capturing PLOAM, O-state, OMCI RX/TX, T-CONT and GEM events into an in-memory debugfs ring buffer.')),
			statusTableWrap,
			E('div', { 'class': 'cbi-section-node', 'style': 'margin-top:10px' }, [
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Tracer options')),
					E('div', { 'class': 'cbi-value-field' }, [
						E('div', { 'class': 'xpon-filters', 'style': 'gap:14px;margin-bottom:6px' }, [
							E('label', {}, [ pMonitor, ' ', _('Packet capture interface (xponmon0)') ]),
							E('label', {}, [ pOmciDump, ' ', _('Dump full OMCI hex PDUs') ]),
							E('label', {}, [ pDmesgLog, ' ', _('Mirror to dmesg') ]),
							E('label', {}, [ pMask, ' ', _('Mask secrets') ])
						]),
						E('div', { 'class': 'xpon-filters' }, [
							E('label', {}, [ _('PLOAM budget (0=unlimited):'), ' ', pPloamLog ]),
							E('label', {}, [ _('OMCI budget (0=unlimited):'), ' ', pOmciLog ]),
							E('button', {
								'type': 'button',
								'class': 'cbi-button cbi-button-action',
								'click': function() {
									var args = readParamArgs();
									return xpon.diagControl('set', args[0], args[1], args[2], args[3], args[4], args[5], -1, -1)
										.then(function(st) {
											paintStatus(st);
											ui.addNotification(null, E('p', {}, _('Updated xpon-diag parameters.')), 'info');
										})
										.catch(function(e) { notifyErr(_('Apply tracer options'), e); });
								}
							}, _('Apply Options'))
						])
					])
				])
			])
		]);

		var cliSection = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Diagnostics Console & Full Details')),
			E('div', { 'class': 'cbi-section-descr' },
				_('Run read-only xponctl, xpon-diag, xpon-report, dmesg, and ip commands directly from this tab.')),
			E('div', { 'class': 'xpon-filters', 'style': 'margin-bottom:8px' }, [
				E('span', { 'class': 'xpon-mono', 'style': 'font-weight:700' }, '#'),
				cliInput,
				E('button', {
					'type': 'button',
					'class': 'cbi-button cbi-button-action',
					'click': function() { return runCli(cliInput.value); }
				}, _('Run')),
				E('button', {
					'type': 'button',
					'class': 'cbi-button cbi-button-neutral',
					'click': refreshAll
				}, _('Refresh'))
			]),
			E('div', { 'class': 'xpon-filters', 'style': 'margin-bottom:10px' }, presets.map(function(p) {
				return E('button', {
					'type': 'button',
					'class': 'cbi-button cbi-button-neutral',
					'click': function() { return runCli(p[1]); }
				}, p[0]);
			})),
			E('div', { 'class': 'xpon-toolbar', 'style': 'margin-bottom:6px' }, [
				E('div', { 'class': 'xpon-filters' }, [
					E('label', {}, [ _('Filter:'), ' ', filterInput ]),
					E('button', {
						'type': 'button',
						'class': 'cbi-button cbi-button-neutral',
						'click': function() { consoleArea.scrollTop = consoleArea.scrollHeight; }
					}, _('Scroll to tail')),
					E('button', {
						'type': 'button',
						'class': 'cbi-button cbi-button-neutral',
						'click': function() { consoleArea.scrollTop = 0; }
					}, _('Scroll to head')),
					E('button', {
						'type': 'button',
						'class': 'cbi-button cbi-button-neutral',
						'click': function() { filterInput.value = ''; applyConsoleFilter(); }
					}, _('Reset Filter'))
				]),
				consoleMeta
			]),
			consoleArea
		]);

		var downloadSection = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Download Reports & Logs')),
			E('div', { 'class': 'cbi-section-descr' },
				_('Export diagnostic bundles, kernel protocol traces, current console output, or full runtime state snapshots.')),
			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td left', 'width': '44%', 'style': 'font-weight:600' }, _('Full Diagnostics Report (Masked)')),
					E('td', { 'class': 'td left' }, [
						E('button', {
							'type': 'button',
							'class': 'cbi-button cbi-button-action',
							'click': function() {
								return xpon.diagReport(false, true).then(function(r) {
									triggerDownload('xpon-full-report-' + tsSlug() + '.txt', 'text/plain;charset=utf-8', r.content || '');
								}).catch(function(e) { notifyErr(_('Full report'), e); });
							}
						}, _('Download xpon-full-report.txt'))
					])
				]),
				E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td left', 'style': 'font-weight:600' }, _('Compact OLT Report (Masked)')),
					E('td', { 'class': 'td left' }, [
						E('button', {
							'type': 'button',
							'class': 'cbi-button cbi-button-neutral',
							'click': function() {
								return xpon.diagReport(true, false).then(function(r) {
									triggerDownload('xpon-olt-report-' + tsSlug() + '.txt', 'text/plain;charset=utf-8', r.content || '');
								}).catch(function(e) { notifyErr(_('Compact OLT report'), e); });
							}
						}, _('Download xpon-olt-report.txt'))
					])
				]),
				E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td left', 'style': 'font-weight:600' }, _('Full Report With Secrets (Unmasked)')),
					E('td', { 'class': 'td left' }, [
						E('button', {
							'type': 'button',
							'class': 'cbi-button cbi-button-neutral',
							'click': function() {
								return xpon.diagReportUnmasked(false, true).then(function(r) {
									triggerDownload('xpon-unmasked-report-' + tsSlug() + '.txt', 'text/plain;charset=utf-8', r.content || '');
								}).catch(function(e) { notifyErr(_('Unmasked report'), e); });
							}
						}, _('Download Unmasked Report'))
					])
				]),
				E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td left', 'style': 'font-weight:600' }, _('xpon-diag Ring Trace')),
					E('td', { 'class': 'td left' }, [
						E('button', {
							'type': 'button',
							'class': 'cbi-button cbi-button-neutral',
							'click': function() {
								return xpon.diagTrace('trace').then(function(r) {
									if (!r || !r.loaded)
										throw new Error(_('xpon-diag module is not loaded'));
									triggerDownload('xpon-diag-trace-' + tsSlug() + '.log', 'text/plain;charset=utf-8', r.content || '');
								}).catch(function(e) { notifyErr(_('Trace download'), e); });
							}
						}, _('Download Trace Log'))
					])
				]),
				E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td left', 'style': 'font-weight:600' }, _('OMCI Packet Capture (.pcap)')),
					E('td', { 'class': 'td left' }, [
						E('button', {
							'type': 'button',
							'class': 'cbi-button cbi-button-neutral',
							'click': function() {
								return xpon.diagPcap().then(function(r) {
									if (!r || !r.loaded)
										throw new Error(_('xpon-diag module is not loaded'));
									triggerDownload('xpon-omci-' + tsSlug() + '.pcap', 'application/vnd.tcpdump.pcap', b64ToBytes(r.content_b64));
								}).catch(function(e) { notifyErr(_('PCAP download'), e); });
							}
						}, _('Download OMCI PCAP')),
						E('div', { 'class': 'cbi-value-description', 'style': 'margin-top:4px' },
							_('Exports captured OMCI PDUs from the ring buffer as a standard EtherType 0x88b5 PCAP for Wireshark.'))
					])
				]),
				E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td left', 'style': 'font-weight:600' }, _('Current CLI Output')),
					E('td', { 'class': 'td left' }, [
						E('button', {
							'type': 'button',
							'class': 'cbi-button cbi-button-neutral',
							'click': function() {
								triggerDownload('xpon-cli-' + tsSlug() + '.txt', 'text/plain;charset=utf-8', consoleArea.value || currentRawText || '');
							}
						}, _('Download Console Output'))
					])
				]),
				E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td left', 'style': 'font-weight:600' }, _('Runtime JSON Snapshot (Masked)')),
					E('td', { 'class': 'td left' }, [
						E('button', {
							'type': 'button',
							'class': 'cbi-button cbi-button-neutral',
							'click': function() {
								return Promise.all([
									xpon.overview(-1, ''),
									xpon.diagStatus(),
									xpon.diagTrace('trace')
								]).then(function(res) {
									var payload = JSON.stringify(redactSecrets({
										generated_at: new Date().toISOString(),
										overview: res[0],
										diag_status: res[1],
										diag_trace: res[2]
									}), null, 2);
									triggerDownload('xpon-snapshot-' + tsSlug() + '.json', 'application/json;charset=utf-8', payload);
								}).catch(function(e) { notifyErr(_('JSON snapshot'), e); });
							}
						}, _('Download JSON Snapshot'))
					])
				]),
				E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td left', 'style': 'font-weight:600' }, _('Wireshark Dissector (xpon_diag.lua)')),
					E('td', { 'class': 'td left' }, [
						E('a', {
							'class': 'cbi-button cbi-button-neutral',
							'href': L.resource('xpon/xpon_diag.lua'),
							'download': 'xpon_diag.lua'
						}, _('Download xpon_diag.lua')),
						E('div', { 'class': 'cbi-value-description', 'style': 'margin-top:4px' },
							_('Wireshark 4.x Lua dissector for EtherType 0x88b5 frames captured on xponmon0 or exported via PCAP.'))
					])
				])
			])
		]);

		var diagInitialized = false;
		function onActivate() {
			if (diagInitialized)
				return;
			diagInitialized = true;
			refreshStatus();
			runCli(currentCmd);
		}

		return {
			node: E('div', {}, [ summarySection, tracerSection, cliSection, downloadSection ]),
			refresh: refreshAll,
			onActivate: onActivate
		};
	},

	render: function(data) {
		var devices = data[0] || [];
		var overview = data[1] || {};
		var mibList = data[2] || [];

		this.configMap = this.buildConfigMap(devices);
		this.eponMap = this.buildEponMap(devices);

		var self = this;
		return Promise.all([
			this.configMap.render(),
			this.eponMap.render()
		]).then(function(rendered) {
			var configFormNode = rendered[0];
			var eponFormNode = rendered[1];
			var omciPanel = self.renderOmciTab(devices, overview, mibList);
			var eponPanel = self.renderEponTab(devices, overview, eponFormNode);
			var diagPanel = self.renderDiagTab(overview);

			var diagTabPane = E('div', { 'data-tab': 'diagnostics', 'data-tab-title': _('Diagnostics') }, [
				diagPanel.node
			]);
			diagTabPane.addEventListener('cbi-tab-active', function() {
				diagPanel.onActivate();
			});

			var tabGroup = E('div', {}, [
				E('div', { 'data-tab': 'config', 'data-tab-title': _('Configuration') }, [
					configFormNode
				]),
				E('div', { 'data-tab': 'omci', 'data-tab-title': _('OMCI') }, [
					omciPanel.node
				]),
				E('div', { 'data-tab': 'epon', 'data-tab-title': _('EPON') }, [
					eponPanel.node
				]),
				diagTabPane
			]);

			var viewNode = E('div', {}, [
				E('h2', {}, _('xPON')),
				E('p', {}, _('Manage xPON devices, OMCI MIB & provisioning, and EPON links.')),
				tabGroup
			]);

			ui.tabs.initTabGroup(tabGroup.childNodes);
			return viewNode;
		});
	},

	handleSave: function(ev) {
		var p = Promise.resolve();
		if (this.configMap) p = p.then(L.bind(this.configMap.save, this.configMap));
		if (this.eponMap) p = p.then(L.bind(this.eponMap.save, this.eponMap));
		return p;
	},

	handleReset: function(ev) {
		var p = Promise.resolve();
		if (this.configMap) p.then(L.bind(this.configMap.reset, this.configMap));
		if (this.eponMap) p.then(L.bind(this.eponMap.reset, this.eponMap));
		return p;
	}
});
