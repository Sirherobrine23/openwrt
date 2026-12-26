'use strict';
'require baseclass';
'require xpon.rpc as xpon';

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

function renderOpticalBar(val, limits) {
	var st = opticalStateLabel(val, limits);
	if (val == null || !Number.isFinite(Number(val)))
		return E('span', {}, '-- dBm (%s)'.format(st));

	var n = Number(val);
	var p = Math.round(Math.max(0, Math.min(100, ((n - limits.min) / (limits.max - limits.min)) * 100)));
	return E('div', { 'class': 'cbi-progressbar', 'title': '%s dBm (%s)'.format(n.toFixed(2), st) }, [
		E('div', { 'style': 'width:%d%%'.format(p) })
	]);
}

function renderDeviceSummary(data) {
	var dev = data.device || {};
	var st = data.state || {};
	var ploam = data.ploam || {};
	var omci = data.omci || {};
	var oam = data.oam || {};
	var telem = data.telemetry || {};
	var isIeee = !!dev.is_ieee;
	var wl = wavelengths(dev.tech);

	var actState = !isIeee
		? 'O%d (%s)'.format(ploam.state || 1, txt(st.registration_name))
		: txt(st.registration_name);

	var linkSummary = '%s · %s · %s'.format(
		actState,
		st.carrier ? _('Carrier UP') : _('Carrier DOWN'),
		st.los ? _('LOS') : _('Signal OK')
	);

	var oltVendor = !isIeee
		? (omci.olt_vendor_label || omci.olt_vendor || '')
		: (oam.remote_oui && oam.remote_oui !== '00:00:00' ? oam.remote_oui : '');

	var agentSummary = !isIeee
		? '%s · MIB Sync: %s (%s %s)%s'.format(
			omci.operational ? _('Operational') : (omci.channel_up ? _('Channel Up') : _('Down')),
			txt(omci.mib_sync, '0'),
			txt(omci.mib_objects, '0'),
			_('objects'),
			oltVendor ? ' · ' + oltVendor : '')
		: '%s · %s%s'.format(
			oam.active ? _('Operational') : _('Idle'),
			txt(oam.oam_state_name),
			oltVendor ? ' · ' + oltVendor : '');

	var vlans = Array.isArray(data.vlans) ? data.vlans : [];
	var gems = Array.isArray(data.gems) ? data.gems : [];
	var links = Array.isArray(data.links) ? data.links : [];

	var provSummary = !isIeee
		? '%d %s · %d %s'.format(vlans.length, _('VLANs'), gems.length, _('GEM Ports'))
		: '%d %s · %d %s'.format(vlans.length, _('VLANs'), links.length, _('Links'));

	var alarmFlags = [];
	if (telem.tx_fault) alarmFlags.push(_('TX Fault'));
	if (telem.rogue_onu) alarmFlags.push(_('Rogue ONU'));
	if (telem.alarms) alarmFlags.push('0x' + Number(telem.alarms).toString(16).padStart(4, '0'));

	var rows = [
		[ _('Device'), '%s (%s) · %s'.format(txt(dev.name, 'xpon0'), txt(dev.netdev), txt(dev.label || dev.tech_label, 'xPON')) ],
		[ _('Link State'), linkSummary ],
		[ !isIeee ? _('OMCI') : _('OAM'), agentSummary ],
		[ _('RX Optical Power (%s)').format(wl.rx), renderOpticalBar(telem.rx_dbm, OPTICAL_LIMITS.rx) ],
		[ _('TX Optical Power (%s)').format(wl.tx), renderOpticalBar(telem.tx_dbm, OPTICAL_LIMITS.tx) ],
		[ _('BoB / Die Temperature'), '%s / %s'.format(fmtNum(telem.bosa_temp_c, 1, '°C'), fmtNum(telem.temp_c, 1, '°C')) ],
		[ _('Provisioning'), provSummary ]
	];

	if (alarmFlags.length)
		rows.push([ _('Alarms'), alarmFlags.join(', ') ]);

	return E('table', { 'class': 'table' }, rows.map(function(r) {
		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td left', 'width': '33%' }, [ r[0] ]),
			E('td', { 'class': 'td left' }, [ r[1] ])
		]);
	}));
}

return baseclass.extend({
	title: _('xPON'),

	load: function() {
		return L.resolveDefault(xpon.devices(), []).then(function(devs) {
			var list = Array.isArray(devs) ? devs : [];
			if (!list.length)
				return [];

			return Promise.all(list.map(function(d) {
				return L.resolveDefault(xpon.overview(d.dev_id, d.netdev || ''), null);
			})).then(function(ovs) {
				return ovs.filter(function(ov) { return ov && !ov.error; });
			});
		});
	},

	render: function(entries) {
		if (!Array.isArray(entries) || !entries.length)
			return null;

		if (entries.length === 1)
			return renderDeviceSummary(entries[0]);

		return E('div', {}, entries.map(function(ov) {
			return renderDeviceSummary(ov);
		}));
	}
});
