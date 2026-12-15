export let data = {
	pon_devices: {
		xpon0: {
			'.name': 'xpon0', '.type': 'pon-device',
			serial: 'TEST12345678', olt_profile: 'auto',
			omci_permissive: '1', omci_fake: '0'
		}
	},
	services: {
		xpon0_services: {
			'.name': 'xpon0_services', '.type': 'services',
			device: 'xpon0', sync_ip_host: '0', sync_iptv: '0', sync_tr069: '0'
		}
	},
	epon_links: [],
	main: null,
	links: []
};

export function cursor() {
	return {
		get_all: (pkg, section) => {
			if (section == 'main')
				return data.main;
			if (data.pon_devices[section])
				return data.pon_devices[section];
			if (data.services[section])
				return data.services[section];
			return null;
		},
		unload: () => null,
		set: (pkg, section, key, value) => {
			if (data.pon_devices[section])
				data.pon_devices[section][key] = value;
			else if (data.services[section])
				data.services[section][key] = value;
			else if (section == 'main' && data.main)
				data.main[key] = value;
		},
		commit: () => true,
		foreach: (pkg, type, cb) => {
			if (type == 'pon-device') {
				for (let k in data.pon_devices)
					cb(data.pon_devices[k]);
			} else if (type == 'services') {
				for (let k in data.services)
					cb(data.services[k]);
			} else if (type == 'epon-link') {
				for (let link in data.epon_links)
					cb(link);
			} else if (type == 'link') {
				for (let link in data.links)
					cb(link);
			}
		}
	};
}
