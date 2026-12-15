'use strict';
'require view';
'require poll';
'require dom';
'require ui';
'require xpon.rpc as xpon';

var POLL_INTERVAL = 2;
var chartVisible = { rx: true, tx: true, temp: true };

/* Class B+ optical thresholds (dBm) */
var OPTICAL_LIMITS = {
	rx: { min: -35, max: -5, alarmLow: -30.0, warnLow: -28.0, warnHigh: -8.0, alarmHigh: -7.0 },
	tx: { min: -2, max: 8, alarmLow: 0.0, warnLow: 0.5, warnHigh: 5.0, alarmHigh: 6.0 }
};

function txt(v, fb) {
	return (v == null || v === '') ? (fb != null ? fb : '-') : String(v);
}

function fmtNum(v, decimals, suffix) {
	if (v == null || !Number.isFinite(Number(v)))
		return '-';
	var s = Number(v).toFixed(decimals != null ? decimals : 2);
	return suffix ? s + ' ' + suffix : s;
}

function fmtTime(ts) {
	if (!ts)
		return '';
	var d = new Date(Number(ts) * 1000);
	return String(d.getHours()).padStart(2, '0') + ':' +
	       String(d.getMinutes()).padStart(2, '0') + ':' +
	       String(d.getSeconds()).padStart(2, '0');
}

function hex(v, w) {
	if (v == null)
		return '-';
	return '0x' + Number(v).toString(16).padStart(w || 4, '0');
}

function wavelengths(tech) {
	if (tech === 3 || tech === 4 || tech === 6 || tech === 7 || tech === 8)
		return { rx: '1577nm', tx: '1270nm' };
	return { rx: '1490nm', tx: '1310nm' };
}

function opticalStateLabel(val, limits) {
	if (val == null || !Number.isFinite(Number(val)))
		return _('No signal');
	var n = Number(val);
	if (n <= limits.alarmLow || n >= limits.alarmHigh)
		return _('Alarm');
	if (n < limits.warnLow || n > limits.warnHigh)
		return _('Warning');
	return _('In range');
}

function pct(val, min, max) {
	var p = ((val - min) / (max - min)) * 100;
	return Math.max(0, Math.min(100, p));
}

function renderOpticalBar(val, limits) {
	var st = opticalStateLabel(val, limits);
	if (val == null || !Number.isFinite(Number(val)))
		return E('span', {}, '-- dBm (%s)'.format(st));

	var n = Number(val);
	var p = Math.round(pct(n, limits.min, limits.max));
	return E('div', { 'class': 'cbi-progressbar', 'title': '%s dBm (%s)'.format(n.toFixed(2), st) }, [
		E('div', { 'style': 'width:%d%%'.format(p) })
	]);
}

function kvTable(rows) {
	return E('table', { 'class': 'table' }, rows.map(function(r) {
		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td left', 'width': '33%' }, r[0]),
			E('td', { 'class': 'td left' }, r[1])
		]);
	}));
}

function svgEl(tag, attrs, children) {
	var el = document.createElementNS('http://www.w3.org/2000/svg', tag);
	if (attrs) {
		Object.keys(attrs).forEach(function(k) {
			el.setAttribute(k, String(attrs[k]));
		});
	}
	(children || []).forEach(function(c) {
		if (c != null)
			el.appendChild(typeof c === 'string' ? document.createTextNode(c) : c);
	});
	return el;
}

function validSeriesVal(p, key) {
	if (p[key] == null || !Number.isFinite(Number(p[key])))
		return null;
	var v = Number(p[key]);
	if (key === 'tx_dbm' && v < -10)
		return null;
	if (key === 'rx_dbm' && v < -38)
		return null;
	return v;
}

function seriesStats(pts, key) {
	var vals = [];
	pts.forEach(function(p) {
		var v = validSeriesVal(p, key);
		if (v != null)
			vals.push(v);
	});
	if (!vals.length)
		return null;
	return {
		cur: vals[vals.length - 1],
		min: Math.min.apply(null, vals),
		max: Math.max.apply(null, vals)
	};
}

function renderTelemetryChart(data, onToggle) {
	var hist = (data.telemetry_history || []).slice();
	var tipNode = E('div', { 'style': 'font-size:12px;opacity:.8;margin-top:4px;font-family:monospace' },
		hist.length ? _('Hover chart to inspect timestamped RX/TX optical power and BoB temperature.') :
			_('Collecting optical and BoB temperature samples every 10 seconds...'));

	var rxS = seriesStats(hist, 'rx_dbm');
	var txS = seriesStats(hist, 'tx_dbm');
	var tpS = seriesStats(hist, 'temp_c');

	function legendBtn(key, color, label, stats, unit) {
		return E('button', {
			'type': 'button',
			'class': 'btn' + (chartVisible[key] ? '' : ' cbi-button-neutral'),
			'style': 'margin-right:6px;margin-bottom:4px;opacity:' + (chartVisible[key] ? '1' : '0.45'),
			'click': function() {
				chartVisible[key] = !chartVisible[key];
				onToggle();
			}
		}, [
			E('span', { 'style': 'display:inline-block;width:8px;height:8px;border-radius:50%;margin-right:6px;background:' + color }),
			label + (stats ? ': ' + stats.cur.toFixed(2) + ' ' + unit +
				' (' + stats.min.toFixed(1) + '..' + stats.max.toFixed(1) + ')' : ': -')
		]);
	}

	var W = 900, H = 220;
	var padL = 64, padR = 58, padT = 16, padB = 28;
	var plotW = W - padL - padR;
	var plotH = H - padT - padB;

	var dbmVals = [];
	hist.forEach(function(p) {
		var rv = chartVisible.rx ? validSeriesVal(p, 'rx_dbm') : null;
		var tv = chartVisible.tx ? validSeriesVal(p, 'tx_dbm') : null;
		if (rv != null) dbmVals.push(rv);
		if (tv != null) dbmVals.push(tv);
	});
	var dbmMin = dbmVals.length ? Math.floor(Math.min.apply(null, dbmVals) - 2) : -30;
	var dbmMax = dbmVals.length ? Math.ceil(Math.max.apply(null, dbmVals) + 2) : 6;
	if (dbmMax - dbmMin < 6) {
		dbmMin -= 3;
		dbmMax += 3;
	}

	var tVals = [];
	hist.forEach(function(p) {
		var cv = chartVisible.temp ? validSeriesVal(p, 'temp_c') : null;
		if (cv != null) tVals.push(cv);
	});
	var tMin = tVals.length ? Math.floor(Math.min.apply(null, tVals) - 3) : 20;
	var tMax = tVals.length ? Math.ceil(Math.max.apply(null, tVals) + 3) : 70;
	if (tMax - tMin < 8) {
		tMin -= 4;
		tMax += 4;
	}

	function xAt(i) {
		if (hist.length <= 1)
			return padL + plotW / 2;
		return padL + (i / (hist.length - 1)) * plotW;
	}
	function yDbm(v) {
		return padT + plotH - ((v - dbmMin) / (dbmMax - dbmMin)) * plotH;
	}
	function yTemp(v) {
		return padT + plotH - ((v - tMin) / (tMax - tMin)) * plotH;
	}

	var svg = svgEl('svg', {
		'viewBox': '0 0 ' + W + ' ' + H,
		'preserveAspectRatio': 'xMidYMid meet',
		'style': 'width:100%;height:auto;max-height:240px;display:block'
	});

	for (var g = 0; g <= 4; g++) {
		var gy = padT + (g / 4) * plotH;
		svg.appendChild(svgEl('line', {
			x1: padL, y1: gy, x2: W - padR, y2: gy,
			stroke: 'currentColor', 'stroke-opacity': '0.16', 'stroke-dasharray': '3,3'
		}));
		var dVal = dbmMax - (g / 4) * (dbmMax - dbmMin);
		svg.appendChild(svgEl('text', {
			x: padL - 8, y: gy + 4, 'text-anchor': 'end',
			fill: 'currentColor', 'fill-opacity': '0.72', 'font-size': '11',
			'font-family': 'monospace'
		}, [ dVal.toFixed(0) + ' dBm' ]));

		var cVal = tMax - (g / 4) * (tMax - tMin);
		svg.appendChild(svgEl('text', {
			x: W - padR + 8, y: gy + 4, 'text-anchor': 'start',
			fill: '#f59e0b', 'fill-opacity': '0.9', 'font-size': '11',
			'font-family': 'monospace'
		}, [ cVal.toFixed(0) + ' °C' ]));
	}

	if (hist.length > 0) {
		var xTicks = Math.min(5, hist.length);
		for (var xi = 0; xi < xTicks; xi++) {
			var idx = xTicks === 1 ? 0 : Math.round((xi / (xTicks - 1)) * (hist.length - 1));
			svg.appendChild(svgEl('text', {
				x: xAt(idx), y: H - 6, 'text-anchor': 'middle',
				fill: 'currentColor', 'fill-opacity': '0.68', 'font-size': '11',
				'font-family': 'monospace'
			}, [ fmtTime(hist[idx].ts) ]));
		}
	}

	function drawLine(visKey, dataKey, yFn, color) {
		if (!chartVisible[visKey])
			return;
		var d = '', pts = [], segOpen = false;
		hist.forEach(function(p, idx) {
			var v = validSeriesVal(p, dataKey);
			if (v == null) {
				segOpen = false;
				return;
			}
			var px = xAt(idx), py = yFn(v);
			pts.push([ px, py ]);
			d += (segOpen ? ' L' : ' M') + px.toFixed(1) + ',' + py.toFixed(1);
			segOpen = true;
		});
		if (!pts.length)
			return;
		if (pts.length > 1) {
			svg.appendChild(svgEl('path', {
				d: d.trim(), fill: 'none', stroke: color, 'stroke-width': '2', 'stroke-linejoin': 'round'
			}));
		}
		var lastPt = pts[pts.length - 1];
		svg.appendChild(svgEl('circle', {
			cx: lastPt[0].toFixed(1), cy: lastPt[1].toFixed(1), r: '3.5', fill: color
		}));
	}

	drawLine('rx', 'rx_dbm', yDbm, '#22c55e');
	drawLine('tx', 'tx_dbm', yDbm, '#3b82f6');
	drawLine('temp', 'temp_c', yTemp, '#f59e0b');

	var hoverLine = svgEl('line', {
		x1: 0, y1: padT, x2: 0, y2: padT + plotH,
		stroke: 'currentColor', 'stroke-opacity': '0', 'stroke-width': '1'
	});
	svg.appendChild(hoverLine);

	var hitRect = svgEl('rect', {
		x: padL, y: padT, width: plotW, height: plotH,
		fill: 'transparent', style: 'cursor:crosshair'
	});
	hitRect.addEventListener('mousemove', function(ev) {
		if (!hist.length)
			return;
		var rect = hitRect.getBoundingClientRect();
		var ratio = rect.width > 0 ? Math.max(0, Math.min(1, (ev.clientX - rect.left) / rect.width)) : 0;
		var idx = hist.length === 1 ? 0 : Math.round(ratio * (hist.length - 1));
		var p = hist[idx];
		var xx = xAt(idx);
		hoverLine.setAttribute('x1', xx.toFixed(1));
		hoverLine.setAttribute('x2', xx.toFixed(1));
		hoverLine.setAttribute('stroke-opacity', '0.45');
		tipNode.textContent = '%s | RX: %s dBm | TX: %s dBm | BoB Temp: %s °C'.format(
			fmtTime(p.ts),
			p.rx_dbm != null ? Number(p.rx_dbm).toFixed(2) : '-',
			p.tx_dbm != null ? Number(p.tx_dbm).toFixed(2) : '-',
			p.temp_c != null ? Number(p.temp_c).toFixed(2) : '-'
		);
	});
	hitRect.addEventListener('mouseleave', function() {
		hoverLine.setAttribute('stroke-opacity', '0');
	});
	svg.appendChild(hitRect);

	return E('div', { 'class': 'cbi-section' }, [
		E('h3', {}, _('Optical & BoB Telemetry History')),
		E('div', { 'style': 'margin-bottom:8px' }, [
			legendBtn('rx', '#22c55e', _('RX Power'), rxS, 'dBm'),
			legendBtn('tx', '#3b82f6', _('TX Power'), txS, 'dBm'),
			legendBtn('temp', '#f59e0b', _('BoB Temp'), tpS, '°C')
		]),
		svg,
		tipNode
	]);
}

function showVlanModal(vlan) {
	var title = vlan.untagged ? _('Untagged / Transparent Service') : _('VLAN %d Details').format(vlan.vid);

	var summaryRows = [
		[ _('VLAN ID'), vlan.untagged ? _('Untagged / Pass-through') : String(vlan.vid) ],
		[ _('Alloc-ID (T-CONT)'), (vlan.alloc_ids || []).length ? vlan.alloc_ids.join(', ') : '-' ],
		[ _('GEM Ports'), (vlan.gem_ids || []).length ? vlan.gem_ids.join(', ') : '-' ],
		[ _('802.1p Mapper / Priorities'), (vlan.mappers || []).length ? vlan.mappers.join(', ') : '-' ],
		[ _('UNI Binding'), (vlan.unis || []).length ? vlan.unis.join(', ') : '-' ],
		[ _('VLAN Translation'), (vlan.rewrite_vids || []).length ? '→ VLAN ' + vlan.rewrite_vids.join(', ') : _('None (pass-through)') ],
		[ _('Hardware Offload'), vlan.offloaded ? _('Active') : _('Software / Pending') ],
		[ _('Provisioning Source'), (vlan.sources || []).length ? vlan.sources.join(' · ') : '-' ]
	];

	var gemRows = [
		E('tr', { 'class': 'tr table-titles' }, [
			E('th', { 'class': 'th' }, _('GEM Port')),
			E('th', { 'class': 'th' }, _('Direction')),
			E('th', { 'class': 'th' }, _('Alloc-ID')),
			E('th', { 'class': 'th' }, _('Crypto')),
			E('th', { 'class': 'th' }, _('HW Active')),
			E('th', { 'class': 'th' }, _('RX / TX Pkts'))
		])
	];
	(vlan.gems || []).forEach(function(g) {
		gemRows.push(E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td' }, txt(g.gem_port_id)),
			E('td', { 'class': 'td' }, txt(g.direction_name)),
			E('td', { 'class': 'td' }, txt(g.alloc_id)),
			E('td', { 'class': 'td' }, txt(g.crypto_state_name)),
			E('td', { 'class': 'td' }, g.hw_active ? _('Yes') : _('No')),
			E('td', { 'class': 'td' }, '%s / %s'.format(txt(g.rx_packets, '0'), txt(g.tx_packets, '0')))
		]));
	});
	if (gemRows.length === 1)
		gemRows.push(E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', colspan: 6 }, _('No GEM ports associated.')) ]));

	var ruleRows = [
		E('tr', { 'class': 'tr table-titles' }, [
			E('th', { 'class': 'th' }, _('Rule ID')),
			E('th', { 'class': 'th' }, _('Origin')),
			E('th', { 'class': 'th' }, _('Dir')),
			E('th', { 'class': 'th' }, _('GEM')),
			E('th', { 'class': 'th' }, _('Action')),
			E('th', { 'class': 'th' }, _('Offloaded'))
		])
	];
	(vlan.rules || []).forEach(function(r) {
		ruleRows.push(E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td' }, hex(r.id, 8)),
			E('td', { 'class': 'td' }, txt(r.origin_name)),
			E('td', { 'class': 'td' }, txt(r.dir_name)),
			E('td', { 'class': 'td' }, txt(r.wire_id)),
			E('td', { 'class': 'td' }, txt(r.action_summary)),
			E('td', { 'class': 'td' }, r.offloaded ? _('Yes') : _('No'))
		]));
	});
	if (ruleRows.length === 1)
		ruleRows.push(E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', colspan: 6 }, _('No kernel offload rules recorded for this VLAN.')) ]));

	ui.showModal(title, [
		kvTable(summaryRows),
		E('h4', { 'style': 'margin:14px 0 6px' }, _('Associated GEM Ports')),
		E('table', { 'class': 'table' }, gemRows),
		E('h4', { 'style': 'margin:14px 0 6px' }, _('Kernel Datapath Rules')),
		E('table', { 'class': 'table' }, ruleRows),
		E('div', { 'class': 'right', 'style': 'margin-top:14px' }, [
			E('button', { 'class': 'btn cbi-button-neutral', 'click': ui.hideModal }, _('Close'))
		])
	]);
}

function renderLinkAndHardwareTable(data) {
	var dev = data.device || {};
	var st = data.state || {};
	var hw = data.hw || {};
	var ploam = data.ploam || {};
	var omci = data.omci || {};
	var oam = data.oam || {};
	var crypto = data.crypto || {};
	var telem = data.telemetry || {};
	var cfg = data.config || {};
	var isIeee = !!dev.is_ieee;
	var wl = wavelengths(dev.tech);

	var actState;
	if (!isIeee) {
		var pstate = ploam.state || 1;
		actState = 'O%d (%s)'.format(pstate, txt(st.registration_name));
	} else {
		actState = txt(st.registration_name);
	}

	var agentSummary = !isIeee
		? '%s · %s · MIB Sync: %s (%s %s)'.format(
			omci.operational ? _('Operational') : (omci.channel_up ? _('Channel Up') : _('Down')),
			_('Profile: %s').format(txt(omci.olt_profile_name)),
			txt(omci.mib_sync, '0'),
			txt(omci.mib_objects, '0'),
			_('objects'))
		: '%s · %s · Ext: %s'.format(
			oam.active ? _('Operational') : _('Idle'),
			txt(oam.oam_state_name),
			txt(oam.ext_name, 'none'));

	var oltSummary = !isIeee
		? [ omci.olt_vendor_label || omci.olt_vendor, omci.olt_equip_id, omci.olt_version ]
			.filter(function(x) { return x != null && x !== ''; }).join(' · ') || _('Not reported')
		: (oam.remote_oui && oam.remote_oui !== '00:00:00' ? oam.remote_oui : _('Not reported'));

	var alarmFlags = [];
	if (telem.tx_fault) alarmFlags.push(_('TX Fault'));
	if (telem.rogue_onu) alarmFlags.push(_('Rogue ONU'));
	if (telem.alarms) alarmFlags.push(hex(telem.alarms, 4));
	var encSummary = '%s (%s, %s #%s, %s %s)'.format(
		txt(crypto.state_name, 'off'),
		txt(crypto.mode_name, 'none'),
		_('Key'),
		txt(crypto.key_index, '0'),
		alarmFlags.length ? _('Alarms: %s').format(alarmFlags.join(', ')) : _('No alarms'),
		crypto.exchanges ? '· %s %s'.format(crypto.exchanges, _('exchanges')) : ''
	).trim();

	var rows = [
		[ _('Device / Interface'), '%s (%s) · %s'.format(txt(dev.name, 'xpon0'), txt(dev.netdev), txt(dev.label || dev.tech_label, 'xPON')) ],
		[ _('Serial Number'), txt(cfg.serial) ],
		[ _('Link / Activation State'), '%s · %s · %s · %s'.format(
			actState,
			st.carrier ? _('Carrier UP') : _('Carrier DOWN'),
			st.los ? _('LOS') : _('Signal OK'),
			_('Readiness: %s').format(txt(st.hw_readiness_name))) ],
		[ !isIeee ? _('OMCI Agent') : _('OAM Agent'), agentSummary ],
		[ _('OLT Vendor'), oltSummary ],
		[ _('Encryption & Alarms'), encSummary ],
		[ _('RX Optical Power (%s)').format(wl.rx), renderOpticalBar(telem.rx_dbm, OPTICAL_LIMITS.rx) ],
		[ _('TX Optical Power (%s)').format(wl.tx), renderOpticalBar(telem.tx_dbm, OPTICAL_LIMITS.tx) ],
		[ _('BoB / Die Temperature'), '%s / %s'.format(fmtNum(telem.bosa_temp_c, 2, '°C'), fmtNum(telem.temp_c, 2, '°C')) ],
		[ _('Supply Voltage / Bias'), '%s / %s'.format(fmtNum(telem.voltage_v, 3, 'V'), fmtNum(telem.bias_ma, 2, 'mA')) ]
	];

	if (!isIeee) {
		rows.push(
			[ _('ONU-ID / EqD / Superframe'), '%s / %s / %s'.format(
				txt(ploam.onu_id != null ? ploam.onu_id : hw.onu_id),
				txt(ploam.eqd != null ? ploam.eqd : hw.eqd),
				txt(hw.superframe)) ],
			[ _('ToD Sync'), hw.tod_synced ? _('Synced (%s.%ss)').format(txt(hw.tod_sec), txt(hw.tod_nsec)) : _('Not synced') ],
			[ _('PLOAM RX / TX / Drops'), '%s / %s / %s'.format(txt(ploam.rx_msgs, '0'), txt(ploam.tx_msgs, '0'), txt(ploam.drops, '0')) ]
		);
	}

	rows.push(
		[ _('FEC DS / US (Corr / Uncorr CW)'), '%s / %s (%s / %s)'.format(
			hw.fec_ds ? _('On') : _('Off'), hw.fec_us ? _('On') : _('Off'),
			txt(hw.fec_corr_cw, '0'), txt(hw.fec_uncorr_cw, '0')) ],
		[ _('BIP / CRC / HEC / LOF'), '%s / %s / %s / %s'.format(
			txt(hw.bip_errors, '0'), txt(hw.rx_crc_errors, '0'),
			txt(hw.rx_hec_errors, '0'), txt(hw.rx_lof, '0')) ],
		[ _('MAC RX / TX Frames'), '%s / %s'.format(txt(hw.rx_frames, '0'), txt(hw.tx_frames, '0')) ]
	);

	return E('div', { 'class': 'cbi-section' }, [
		E('h3', {}, _('Link & Optical Status')),
		kvTable(rows)
	]);
}

function renderProvisioningSection(data) {
	var dev = data.device || {};
	var isIeee = !!dev.is_ieee;
	var gems = data.gems || [];
	var vlans = data.vlans || [];
	var links = data.links || [];

	var vlanRows = [
		E('tr', { 'class': 'tr table-titles' }, [
			E('th', { 'class': 'th' }, _('VLAN')),
			E('th', { 'class': 'th' }, _('Alloc-ID')),
			E('th', { 'class': 'th' }, _('GEM Ports')),
			E('th', { 'class': 'th' }, _('Source')),
			E('th', { 'class': 'th' }, _('Offload')),
			E('th', { 'class': 'th right' }, _('Actions'))
		])
	];
	vlans.forEach(function(v) {
		vlanRows.push(E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td' }, v.label),
			E('td', { 'class': 'td' }, (v.alloc_ids || []).length ? v.alloc_ids.join(', ') : '-'),
			E('td', { 'class': 'td' }, (v.gem_ids || []).length ? v.gem_ids.join(', ') : '-'),
			E('td', { 'class': 'td' }, (v.sources || []).length ? v.sources.join(', ') : '-'),
			E('td', { 'class': 'td' }, v.offloaded ? _('Offloaded') : _('Active')),
			E('td', { 'class': 'td right' }, [
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button-action',
					'click': function() { showVlanModal(v); }
				}, _('Details'))
			])
		]));
	});
	if (vlanRows.length === 1)
		vlanRows.push(E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', colspan: 6 }, _('No VLAN services provisioned yet.')) ]));

	var portTable;
	if (!isIeee) {
		var rows = [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, _('GEM Port')),
				E('th', { 'class': 'th' }, _('Direction')),
				E('th', { 'class': 'th' }, _('Type')),
				E('th', { 'class': 'th' }, _('Alloc-ID')),
				E('th', { 'class': 'th' }, _('802.1p Mapper')),
				E('th', { 'class': 'th' }, _('VLANs')),
				E('th', { 'class': 'th' }, _('Crypto')),
				E('th', { 'class': 'th' }, _('UNI / Rules')),
				E('th', { 'class': 'th' }, _('RX / TX Pkts'))
			])
		];
		gems.forEach(function(g) {
			var mapperTxt = (g.mappers || []).length
				? g.mappers.map(function(m) { return '%d (p %s)'.format(m.entity_id, m.priorities); }).join(', ')
				: '-';
			var uniTxt = (g.uni_labels || []).length ? g.uni_labels.join(', ') : '-';
			if (g.rule_count)
				uniTxt += ' (%d)'.format(g.rule_count);

			rows.push(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, String(g.gem_port_id)),
				E('td', { 'class': 'td' }, txt(g.direction_name)),
				E('td', { 'class': 'td' }, txt(g.type_name)),
				E('td', { 'class': 'td' }, g.alloc_id ? String(g.alloc_id) : '-'),
				E('td', { 'class': 'td' }, mapperTxt),
				E('td', { 'class': 'td' }, (g.vlans || []).length ? g.vlans.join(', ') : '-'),
				E('td', { 'class': 'td' }, txt(g.crypto_state_name, 'off')),
				E('td', { 'class': 'td' }, uniTxt),
				E('td', { 'class': 'td' }, '%s / %s'.format(txt(g.rx_packets, '0'), txt(g.tx_packets, '0')))
			]));
		});
		if (rows.length === 1)
			rows.push(E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', colspan: 9 }, _('No GEM ports provisioned.')) ]));
		portTable = E('table', { 'class': 'table' }, rows);
	} else {
		var lrows = [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, _('Link ID')),
				E('th', { 'class': 'th' }, _('Assigned LLID')),
				E('th', { 'class': 'th' }, _('MAC Address')),
				E('th', { 'class': 'th' }, _('MPCP State')),
				E('th', { 'class': 'th' }, _('Admin')),
				E('th', { 'class': 'th' }, _('RTT (TQ)')),
				E('th', { 'class': 'th' }, _('Crypto'))
			])
		];
		links.forEach(function(l) {
			lrows.push(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, txt(l.id)),
				E('td', { 'class': 'td' }, l.link_state === 3 ? hex(l.wire_id, 4) : '-'),
				E('td', { 'class': 'td' }, txt(l.mac_addr)),
				E('td', { 'class': 'td' }, txt(l.link_state_name)),
				E('td', { 'class': 'td' }, l.enabled ? _('Enabled') : _('Disabled')),
				E('td', { 'class': 'td' }, txt(l.rtt_tq, '0')),
				E('td', { 'class': 'td' }, txt(l.crypto_state_name, 'off'))
			]));
		});
		if (lrows.length === 1)
			lrows.push(E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', colspan: 7 }, _('No EPON links reported.')) ]));
		portTable = E('table', { 'class': 'table' }, lrows);
	}

	return E('div', {}, [
		E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Provisioned VLANs')),
			E('table', { 'class': 'table' }, vlanRows)
		]),
		E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, !isIeee ? _('GEM Ports') : _('EPON Links (LLIDs)')),
			portTable
		])
	]);
}

function renderServicesSection(data) {
	var svc = data.omci_services || {};
	var tr069 = svc.tr069 || [];
	var ipHosts = svc.ip_hosts || [];
	var iptv = svc.iptv || {};
	var iptvProfs = iptv.profiles || [];
	var iptvSubs = iptv.subscribers || [];
	var iptvGems = iptv.gem_ports || [];
	var voip = svc.voip || {};
	var sipAgents = voip.sip_agents || [];
	var sipUsers = voip.sip_users || [];

	var sections = [];

	if (iptvProfs.length || iptvGems.length) {
		var p0 = iptvProfs[0] || {};
		sections.push(E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('IPTV / Multicast (ME 281 / 309 / 310)')),
			kvTable([
				[ _('Multicast GEM Ports'), iptvGems.length ? iptvGems.join(', ') : '-' ],
				[ _('IGMP Version / Mode'), iptvProfs.length ? 'v%s (%s)'.format(txt(p0.igmp_version, '2'), txt(p0.igmp_function_name, 'snooping')) : '-' ],
				[ _('Fast Leave / Robustness'), iptvProfs.length ? '%s / %s'.format(p0.immediate_leave ? _('Yes') : _('No'), txt(p0.robustness, '2')) : '-' ],
				[ _('Upstream / Downstream VLAN'), '%s / %s'.format(txt(p0.upstream_vid), txt(p0.downstream_vid)) ],
				[ _('Subscribers / Querier IP'), '%d / %s'.format(iptvSubs.length, txt(p0.querier_ip)) ]
			])
		]));
	}

	if (tr069.length) {
		var t0 = tr069[0];
		sections.push(E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('TR-069 / CWMP (ME 340 / 137 / 148)')),
			kvTable([
				[ _('Admin State'), t0.enabled ? _('Enabled') : _('Disabled') ],
				[ _('ACS URL'), txt(t0.acs_url) ],
				[ _('ACS Username'), txt(t0.acs_username) ],
				[ _('VLAN / PCP'), t0.vlan_id != null ? '%d (p%d)'.format(t0.vlan_id, t0.pcp || 0) : '-' ],
				[ _('IP Host ME'), t0.ip_host_id != null ? hex(t0.ip_host_id, 4) : '-' ]
			])
		]));
	}

	if (sipAgents.length || sipUsers.length) {
		var a0 = sipAgents[0] || {};
		var uList = sipUsers.map(function(u) { return u.user_part_aor || u.username || hex(u.entity_id, 4); });
		sections.push(E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('VoIP / SIP (ME 150 / 153 / 142 / 143)')),
			kvTable([
				[ _('SIP Proxy / Outbound'), '%s / %s'.format(txt(a0.proxy_server), txt(a0.outbound_proxy)) ],
				[ _('Registrar'), txt(a0.registrar) ],
				[ _('Configured Lines (%d)').format(sipUsers.length), uList.length ? uList.join(', ') : '-' ],
				[ _('Media / RTP Profiles'), '%d / %d'.format((voip.media_profiles || []).length, (voip.rtp_profiles || []).length) ],
				[ _('POTS UNIs'), String(voip.pots_count || 0) ]
			])
		]));
	}

	if (ipHosts.length) {
		sections.push(E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('IP Host / Management WAN (ME 134 / 136)')),
			kvTable(ipHosts.map(function(ih) {
				var mode = ih.dhcp ? 'DHCP' : (ih.ip ? ih.ip : _('Unconfigured'));
				var cur = ih.current_ip ? ' → ' + ih.current_ip : '';
				return [
					'%s (%s)'.format(String(ih.role || 'host').toUpperCase(), hex(ih.entity_id, 4)),
					'%s%s%s'.format(mode, cur, ih.vlan_id != null ? ' · VLAN ' + ih.vlan_id : '')
				];
			}))
		]));
	}

	return E('div', {}, sections);
}

function confirmAction(title, body, btnLabel, fn, onDone) {
	ui.showModal(title, [
		E('p', {}, body),
		E('div', { 'class': 'right' }, [
			E('button', { 'class': 'btn', 'click': ui.hideModal }, _('Cancel')),
			' ',
			E('button', {
				'class': 'btn cbi-button-negative important',
				'click': function() {
					ui.hideModal();
					return fn().then(function() {
						ui.addNotification(null, E('p', {}, _('%s triggered successfully.').format(title)));
						return onDone();
					}).catch(function(err) {
						ui.addNotification(null, E('p', {}, _('%s failed: %s').format(title, err?.message || err)), 'error');
					});
				}
			}, btnLabel)
		])
	]);
}

function createDevicePanel(devMeta, initialData, refreshFn) {
	var linkSlot = E('div');
	var chartSlot = E('div');
	var provSlot = E('div');
	var svcSlot = E('div');
	var actionSlot = E('div', { 'class': 'right', 'style': 'margin-bottom:10px' });

	var state = {
		devId: devMeta.dev_id,
		netdev: devMeta.netdev || '',
		lastData: initialData,
		lastChartSig: null,
		lastProvSig: null,
		lastSvcSig: null,
		lastIsIeee: null,
		el: E('div', {}, [ actionSlot, linkSlot, chartSlot, provSlot, svcSlot ])
	};

	function paint(data) {
		state.lastData = data;
		if (!data || data.error) {
			dom.content(linkSlot, E('div', { 'class': 'alert-message warning' },
				data?.error || _('Unable to read xPON status from xpon.agent.')));
			dom.content(chartSlot, '');
			dom.content(provSlot, '');
			dom.content(svcSlot, '');
			return;
		}

		var dev = data.device || {};
		var isIeee = !!dev.is_ieee;

		if (state.lastIsIeee !== isIeee) {
			state.lastIsIeee = isIeee;
			var btns = [];
			if (!isIeee) {
				btns.push(E('button', {
					'type': 'button',
					'class': 'btn cbi-button-action',
					'style': 'margin-right:6px',
					'click': function() {
						confirmAction(
							_('Reset OMCI MIB'),
							_('Reset the in-kernel OMCI MIB to baseline and clear OMCI-provisioned rules? The OLT will re-provision services.'),
							_('Reset MIB'),
							function() { return xpon.omciMibReset(state.devId, state.netdev); },
							refreshFn
						);
					}
				}, _('Reset MIB')));
			}
			btns.push(E('button', {
				'type': 'button',
				'class': 'btn cbi-button-negative',
				'click': function() {
					confirmAction(
						_('Re-register PON'),
						_('Restart the xPON link and re-register with the OLT? Active PON traffic will briefly disconnect.'),
						_('Re-register PON'),
						function() { return xpon.reRegister(state.devId, state.netdev); },
						refreshFn
					);
				}
			}, _('Re-register PON')));
			dom.content(actionSlot, btns);
		}

		dom.content(linkSlot, renderLinkAndHardwareTable(data));

		var hist = data.telemetry_history || [];
		var lastPt = hist.length ? hist[hist.length - 1] : null;
		var chartSig = hist.length + ':' + (lastPt ? lastPt.ts : 0) + ':' +
			(chartVisible.rx ? 1 : 0) + (chartVisible.tx ? 1 : 0) + (chartVisible.temp ? 1 : 0);
		if (chartSig !== state.lastChartSig) {
			state.lastChartSig = chartSig;
			dom.content(chartSlot, renderTelemetryChart(data, function() {
				state.lastChartSig = null;
				paint(state.lastData);
			}));
		}

		var provSig = JSON.stringify([ data.vlans, data.gems, data.tconts, data.links ]);
		if (provSig !== state.lastProvSig) {
			state.lastProvSig = provSig;
			dom.content(provSlot, renderProvisioningSection(data));
		}

		var svcSig = JSON.stringify(data.omci_services || {});
		if (svcSig !== state.lastSvcSig) {
			state.lastSvcSig = svcSig;
			dom.content(svcSlot, renderServicesSection(data));
		}
	}

	state.paint = paint;
	paint(initialData);
	return state;
}

return view.extend({
	load: function() {
		return xpon.devices().then(function(devs) {
			var list = Array.isArray(devs) ? devs : [];
			if (!list.length)
				return { devices: [], overviews: {} };
			return Promise.all(list.map(function(d) {
				return xpon.overview(d.dev_id, d.netdev || '').catch(function(err) {
					return { error: err?.message || String(err) };
				});
			})).then(function(ovs) {
				var byId = {};
				list.forEach(function(d, idx) {
					byId[d.dev_id] = ovs[idx];
				});
				return { devices: list, overviews: byId };
			});
		}).catch(function(err) {
			return { error: err?.message || String(err), devices: [], overviews: {} };
		});
	},

	render: function(initial) {
		var devices = (initial && initial.devices) || [];
		var overviews = (initial && initial.overviews) || {};
		var panels = {};

		if (initial && initial.error) {
			return E('div', { id: 'xpon-status-root' }, [
				E('h2', {}, _('xPON Status')),
				E('div', { 'class': 'alert-message warning' }, initial.error)
			]);
		}

		if (!devices.length) {
			return E('div', { id: 'xpon-status-root' }, [
				E('h2', {}, _('xPON Status')),
				E('div', { 'class': 'alert-message notice' }, _('No xPON devices registered in the kernel.'))
			]);
		}

		function refreshDevice(dev) {
			return xpon.overview(dev.dev_id, dev.netdev || '').then(function(ov) {
				if (panels[dev.dev_id])
					panels[dev.dev_id].paint(ov);
			}).catch(function(err) {
				if (panels[dev.dev_id])
					panels[dev.dev_id].paint({ error: err?.message || String(err) });
			});
		}

		function refreshAll() {
			return Promise.all(devices.map(refreshDevice));
		}

		var body;
		if (devices.length === 1) {
			var d0 = devices[0];
			var p0 = createDevicePanel(d0, overviews[d0.dev_id], function() { return refreshDevice(d0); });
			panels[d0.dev_id] = p0;
			body = p0.el;
		} else {
			var tabGroup = E('div', {}, devices.map(function(d) {
				var p = createDevicePanel(d, overviews[d.dev_id], function() { return refreshDevice(d); });
				panels[d.dev_id] = p;
				var title = d.netdev ? '%s (%s)'.format(d.name || ('xpon' + d.dev_id), d.netdev) : (d.name || ('xpon' + d.dev_id));
				return E('div', { 'data-tab': 'dev_' + d.dev_id, 'data-tab-title': title }, [ p.el ]);
			}));
			ui.tabs.initTabGroup(tabGroup.childNodes);
			body = tabGroup;
		}

		poll.add(refreshAll, POLL_INTERVAL);

		return E('div', { id: 'xpon-status-root' }, [
			E('h2', {}, _('xPON Status')),
			body
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
