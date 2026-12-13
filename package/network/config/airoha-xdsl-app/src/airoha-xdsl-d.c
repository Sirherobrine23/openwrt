// SPDX-License-Identifier: GPL-2.0-only
/*
 * Airoha EN751627 xDSL userspace daemon (Generic Netlink + ubus + uloop)
 */

#define _GNU_SOURCE
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <syslog.h>
#include <unistd.h>

#include <netlink/genl/ctrl.h>
#include <netlink/genl/genl.h>
#include <netlink/msg.h>
#include <netlink/netlink.h>

#include <libubox/blobmsg_json.h>
#include <libubox/uloop.h>
#include <libubus.h>

#include <linux/airoha_xdsl.h>

struct xdsl_status {
	uint8_t running;
	uint8_t tc_mode;
	uint8_t dsl_mode;
	uint8_t annex;
	uint8_t rts_state;
	uint8_t ghs_state;
	uint8_t vdsl2_state;
	uint8_t adsl_state;
	uint8_t link;
	uint32_t uptime_s;
	uint32_t irq_cnt;
	uint32_t irq_spurious;
	uint32_t sym_cnt;
	uint32_t rx_afe_max;
	uint32_t ds_kbps;
	uint32_t us_kbps;
	uint32_t ds_attndr_kbps;
	uint32_t us_attndr_kbps;
	int32_t ds_snr_x10;
	int32_t us_snr_x10;
	int32_t ds_attn_x10;
	int32_t us_attn_x10;
	uint32_t ptm_tx0;
	uint32_t ptm_rx0;
	uint32_t ptm_crc_err;
	uint32_t atm_tx_cc;
	uint32_t atm_rx_cc;
	uint32_t atm_mis_rx;
	char version[32];
	char chipset[64];
	char driver_version[32];
	char api_version[32];
	bool got_reply;
};

static struct nl_sock *cmd_sock;
static struct nl_sock *ev_sock;
static int genl_family_id = -1;
static struct ubus_context *ubus_ctx;
static struct uloop_fd ev_ufd;
static struct blob_buf b;

static void parse_status_attrs(struct nlattr **tb, struct xdsl_status *st)
{
	memset(st, 0, sizeof(*st));
	snprintf(st->version, sizeof(st->version), "8.117.22.0");

	if (tb[AIROHA_XDSL_ATTR_RUNNING])
		st->running = nla_get_u8(tb[AIROHA_XDSL_ATTR_RUNNING]);
	if (tb[AIROHA_XDSL_ATTR_TC_MODE])
		st->tc_mode = nla_get_u8(tb[AIROHA_XDSL_ATTR_TC_MODE]);
	if (tb[AIROHA_XDSL_ATTR_DSL_MODE])
		st->dsl_mode = nla_get_u8(tb[AIROHA_XDSL_ATTR_DSL_MODE]);
	if (tb[AIROHA_XDSL_ATTR_ANNEX])
		st->annex = nla_get_u8(tb[AIROHA_XDSL_ATTR_ANNEX]);
	if (tb[AIROHA_XDSL_ATTR_RTS_STATE])
		st->rts_state = nla_get_u8(tb[AIROHA_XDSL_ATTR_RTS_STATE]);
	if (tb[AIROHA_XDSL_ATTR_GHS_STATE])
		st->ghs_state = nla_get_u8(tb[AIROHA_XDSL_ATTR_GHS_STATE]);
	if (tb[AIROHA_XDSL_ATTR_VDSL2_STATE])
		st->vdsl2_state = nla_get_u8(tb[AIROHA_XDSL_ATTR_VDSL2_STATE]);
	if (tb[AIROHA_XDSL_ATTR_ADSL_STATE])
		st->adsl_state = nla_get_u8(tb[AIROHA_XDSL_ATTR_ADSL_STATE]);
	if (tb[AIROHA_XDSL_ATTR_LINK])
		st->link = nla_get_u8(tb[AIROHA_XDSL_ATTR_LINK]);
	if (tb[AIROHA_XDSL_ATTR_UPTIME_S])
		st->uptime_s = nla_get_u32(tb[AIROHA_XDSL_ATTR_UPTIME_S]);
	if (tb[AIROHA_XDSL_ATTR_IRQ_CNT])
		st->irq_cnt = nla_get_u32(tb[AIROHA_XDSL_ATTR_IRQ_CNT]);
	if (tb[AIROHA_XDSL_ATTR_IRQ_SPURIOUS])
		st->irq_spurious = nla_get_u32(tb[AIROHA_XDSL_ATTR_IRQ_SPURIOUS]);
	if (tb[AIROHA_XDSL_ATTR_SYM_CNT])
		st->sym_cnt = nla_get_u32(tb[AIROHA_XDSL_ATTR_SYM_CNT]);
	if (tb[AIROHA_XDSL_ATTR_RX_AFE_MAX])
		st->rx_afe_max = nla_get_u32(tb[AIROHA_XDSL_ATTR_RX_AFE_MAX]);
	if (tb[AIROHA_XDSL_ATTR_DS_KBPS])
		st->ds_kbps = nla_get_u32(tb[AIROHA_XDSL_ATTR_DS_KBPS]);
	if (tb[AIROHA_XDSL_ATTR_US_KBPS])
		st->us_kbps = nla_get_u32(tb[AIROHA_XDSL_ATTR_US_KBPS]);
	if (tb[AIROHA_XDSL_ATTR_DS_ATTNDR_KBPS])
		st->ds_attndr_kbps = nla_get_u32(tb[AIROHA_XDSL_ATTR_DS_ATTNDR_KBPS]);
	if (tb[AIROHA_XDSL_ATTR_US_ATTNDR_KBPS])
		st->us_attndr_kbps = nla_get_u32(tb[AIROHA_XDSL_ATTR_US_ATTNDR_KBPS]);
	if (tb[AIROHA_XDSL_ATTR_DS_SNR_X10])
		st->ds_snr_x10 = (int32_t)nla_get_u32(tb[AIROHA_XDSL_ATTR_DS_SNR_X10]);
	if (tb[AIROHA_XDSL_ATTR_US_SNR_X10])
		st->us_snr_x10 = (int32_t)nla_get_u32(tb[AIROHA_XDSL_ATTR_US_SNR_X10]);
	if (tb[AIROHA_XDSL_ATTR_DS_ATTN_X10])
		st->ds_attn_x10 = (int32_t)nla_get_u32(tb[AIROHA_XDSL_ATTR_DS_ATTN_X10]);
	if (tb[AIROHA_XDSL_ATTR_US_ATTN_X10])
		st->us_attn_x10 = (int32_t)nla_get_u32(tb[AIROHA_XDSL_ATTR_US_ATTN_X10]);
	if (tb[AIROHA_XDSL_ATTR_PTM_TX0])
		st->ptm_tx0 = nla_get_u32(tb[AIROHA_XDSL_ATTR_PTM_TX0]);
	if (tb[AIROHA_XDSL_ATTR_PTM_RX0])
		st->ptm_rx0 = nla_get_u32(tb[AIROHA_XDSL_ATTR_PTM_RX0]);
	if (tb[AIROHA_XDSL_ATTR_PTM_CRC_ERR])
		st->ptm_crc_err = nla_get_u32(tb[AIROHA_XDSL_ATTR_PTM_CRC_ERR]);
	if (tb[AIROHA_XDSL_ATTR_ATM_TX_CC])
		st->atm_tx_cc = nla_get_u32(tb[AIROHA_XDSL_ATTR_ATM_TX_CC]);
	if (tb[AIROHA_XDSL_ATTR_ATM_RX_CC])
		st->atm_rx_cc = nla_get_u32(tb[AIROHA_XDSL_ATTR_ATM_RX_CC]);
	if (tb[AIROHA_XDSL_ATTR_ATM_MIS_RX])
		st->atm_mis_rx = nla_get_u32(tb[AIROHA_XDSL_ATTR_ATM_MIS_RX]);
	if (tb[AIROHA_XDSL_ATTR_VERSION])
		snprintf(st->version, sizeof(st->version), "%s",
			 nla_get_string(tb[AIROHA_XDSL_ATTR_VERSION]));
	if (tb[AIROHA_XDSL_ATTR_CHIPSET])
		snprintf(st->chipset, sizeof(st->chipset), "%s",
			 nla_get_string(tb[AIROHA_XDSL_ATTR_CHIPSET]));
	if (tb[AIROHA_XDSL_ATTR_DRIVER_VERSION])
		snprintf(st->driver_version, sizeof(st->driver_version), "%s",
			 nla_get_string(tb[AIROHA_XDSL_ATTR_DRIVER_VERSION]));
	if (tb[AIROHA_XDSL_ATTR_API_VERSION])
		snprintf(st->api_version, sizeof(st->api_version), "%s",
			 nla_get_string(tb[AIROHA_XDSL_ATTR_API_VERSION]));
	st->got_reply = true;
}

static int status_cb(struct nl_msg *msg, void *arg)
{
	struct nlattr *tb[AIROHA_XDSL_ATTR_MAX + 1];
	struct genlmsghdr *gnlh = nlmsg_data(nlmsg_hdr(msg));
	struct xdsl_status *st = arg;

	nla_parse(tb, AIROHA_XDSL_ATTR_MAX, genlmsg_attrdata(gnlh, 0),
		  genlmsg_attrlen(gnlh, 0), NULL);
	parse_status_attrs(tb, st);
	return NL_OK;
}

static int ensure_genl_family(void)
{
	if (genl_family_id >= 0)
		return genl_family_id;

	genl_family_id = genl_ctrl_resolve(cmd_sock, AIROHA_XDSL_GENL_NAME);
	if (genl_family_id < 0)
		syslog(LOG_WARNING, "genl_ctrl_resolve(%s) failed: %d",
		       AIROHA_XDSL_GENL_NAME, genl_family_id);
	return genl_family_id;
}

static int error_handler(struct sockaddr_nl *nla, struct nlmsgerr *err, void *arg)
{
	(void)nla;
	*(int *)arg = err->error;
	return NL_STOP;
}

static int finish_handler(struct nl_msg *msg, void *arg)
{
	(void)msg;
	*(int *)arg = 0;
	return NL_STOP;
}

static int ack_handler(struct nl_msg *msg, void *arg)
{
	(void)msg;
	*(int *)arg = 0;
	return NL_STOP;
}

static int get_kernel_status(struct xdsl_status *st)
{
	struct nl_msg *msg;
	struct nl_cb *cb;
	int err = 1;
	int ret;

	memset(st, 0, sizeof(*st));

	if (ensure_genl_family() < 0)
		return -ENOENT;

	msg = nlmsg_alloc();
	cb = nl_cb_alloc(NL_CB_DEFAULT);
	if (!msg || !cb) {
		nlmsg_free(msg);
		nl_cb_put(cb);
		return -ENOMEM;
	}

	if (!genlmsg_put(msg, NL_AUTO_PID, NL_AUTO_SEQ, genl_family_id, 0, 0,
			 AIROHA_XDSL_CMD_GET_STATUS, AIROHA_XDSL_GENL_VERSION)) {
		nlmsg_free(msg);
		nl_cb_put(cb);
		return -EMSGSIZE;
	}

	nl_cb_err(cb, NL_CB_CUSTOM, error_handler, &err);
	nl_cb_set(cb, NL_CB_FINISH, NL_CB_CUSTOM, finish_handler, &err);
	nl_cb_set(cb, NL_CB_ACK, NL_CB_CUSTOM, ack_handler, &err);
	nl_cb_set(cb, NL_CB_VALID, NL_CB_CUSTOM, status_cb, st);

	ret = nl_send_auto_complete(cmd_sock, msg);
	nlmsg_free(msg);
	if (ret < 0) {
		nl_cb_put(cb);
		return ret;
	}

	while (err > 0) {
		ret = nl_recvmsgs(cmd_sock, cb);
		if (ret < 0) {
			err = ret;
			break;
		}
	}
	nl_cb_put(cb);

	if (err < 0) {
		syslog(LOG_ERR, "get_kernel_status nl_recvmsgs failed: %d", err);
		return err;
	}
	if (!st->got_reply) {
		syslog(LOG_ERR, "get_kernel_status: no valid reply");
		return -EIO;
	}
	return 0;
}

static const char *map_state(const struct xdsl_status *st, int *state_num)
{
	if (st->link) {
		*state_num = 3;
		return "SHOWTIME";
	}
	if (st->running) {
		if (st->rts_state >= 3) {
			*state_num = 2;
			return "TRAINING";
		}
		if (st->ghs_state >= 1) {
			*state_num = 1;
			return "HANDSHAKE";
		}
	}
	*state_num = 0;
	return "DOWN";
}

static int dsl_metrics_cb(struct ubus_context *ctx, struct ubus_object *obj,
			  struct ubus_request_data *req, const char *method,
			  struct blob_attr *msg)
{
	struct xdsl_status st;
	const char *state_str;
	char mode_buf[32];
	void *tbl, *err;
	int state_num = 0;
	int ret;

	(void)obj;
	(void)method;
	(void)msg;

	ret = get_kernel_status(&st);
	if (ret < 0)
		return UBUS_STATUS_UNKNOWN_ERROR;

	state_str = map_state(&st, &state_num);
	snprintf(mode_buf, sizeof(mode_buf), "%s (%s)",
		 st.dsl_mode == 0 ? "ADSL" : "VDSL2",
		 st.tc_mode == 0 ? "atm" : "ptm");

	const char *power_str;

	blob_buf_init(&b, 0);
	blobmsg_add_string(&b, "api_version", st.api_version);
	blobmsg_add_string(&b, "firmware_version", st.version);
	blobmsg_add_string(&b, "chipset", st.chipset);
	blobmsg_add_string(&b, "driver_version", st.driver_version);
	blobmsg_add_string(&b, "state", state_str);
	blobmsg_add_u32(&b, "state_num", state_num);
	blobmsg_add_u8(&b, "up", st.link != 0);
	blobmsg_add_u32(&b, "uptime", st.uptime_s);
	blobmsg_add_string(&b, "mode", mode_buf);
	blobmsg_add_string(&b, "annex", st.annex ? "B" : "A");
	if (st.link)
		power_str = "L0 - Synchronized";
	else if (st.running)
		power_str = "L3 - Idle";
	else
		power_str = "L3 - No power";
	blobmsg_add_string(&b, "power_state", power_str);

	tbl = blobmsg_open_table(&b, "atu_c");
	blobmsg_add_string(&b, "vendor", "");
	blobmsg_add_string(&b, "vendor_id", "");
	blobmsg_close_table(&b, tbl);

	tbl = blobmsg_open_table(&b, "downstream");
	blobmsg_add_u64(&b, "data_rate", (uint64_t)st.ds_kbps * 1000ULL);
	blobmsg_add_u64(&b, "attndr", (uint64_t)st.ds_attndr_kbps * 1000ULL);
	blobmsg_add_double(&b, "snr", (double)st.ds_snr_x10 / 10.0);
	blobmsg_add_double(&b, "attenuation", (double)st.ds_attn_x10 / 10.0);
	blobmsg_add_double(&b, "latn", (double)st.ds_attn_x10 / 10.0);
	blobmsg_add_double(&b, "satn", (double)st.ds_attn_x10 / 10.0);
	blobmsg_close_table(&b, tbl);

	tbl = blobmsg_open_table(&b, "upstream");
	blobmsg_add_u64(&b, "data_rate", (uint64_t)st.us_kbps * 1000ULL);
	blobmsg_add_u64(&b, "attndr", (uint64_t)st.us_attndr_kbps * 1000ULL);
	blobmsg_add_double(&b, "snr", (double)st.us_snr_x10 / 10.0);
	blobmsg_add_double(&b, "attenuation", (double)st.us_attn_x10 / 10.0);
	blobmsg_add_double(&b, "latn", (double)st.us_attn_x10 / 10.0);
	blobmsg_add_double(&b, "satn", (double)st.us_attn_x10 / 10.0);
	blobmsg_close_table(&b, tbl);

	tbl = blobmsg_open_table(&b, "errors");
	err = blobmsg_open_table(&b, "near");
	blobmsg_add_u32(&b, "fecs", 0);
	blobmsg_add_u32(&b, "es", 0);
	blobmsg_add_u32(&b, "ses", 0);
	blobmsg_add_u32(&b, "loss", 0);
	blobmsg_add_u32(&b, "uas", 0);
	blobmsg_add_u32(&b, "cv_c", 0);
	blobmsg_add_u32(&b, "fec_c", 0);
	blobmsg_add_u32(&b, "hec", st.atm_mis_rx);
	blobmsg_add_u32(&b, "crc_p", st.ptm_crc_err);
	blobmsg_add_u32(&b, "crcp_p", 0);
	blobmsg_close_table(&b, err);
	err = blobmsg_open_table(&b, "far");
	blobmsg_add_u32(&b, "fecs", 0);
	blobmsg_add_u32(&b, "es", 0);
	blobmsg_add_u32(&b, "ses", 0);
	blobmsg_add_u32(&b, "loss", 0);
	blobmsg_add_u32(&b, "uas", 0);
	blobmsg_add_u32(&b, "cv_c", 0);
	blobmsg_add_u32(&b, "fec_c", 0);
	blobmsg_add_u32(&b, "hec", 0);
	blobmsg_add_u32(&b, "crc_p", 0);
	blobmsg_add_u32(&b, "crcp_p", 0);
	blobmsg_close_table(&b, err);
	blobmsg_close_table(&b, tbl);

	tbl = blobmsg_open_table(&b, "debug");
	blobmsg_add_u32(&b, "irq_cnt", st.irq_cnt);
	blobmsg_add_u32(&b, "irq_spurious", st.irq_spurious);
	blobmsg_add_u32(&b, "sym_cnt", st.sym_cnt);
	blobmsg_add_u32(&b, "rx_afe_max", st.rx_afe_max);
	blobmsg_close_table(&b, tbl);

	ubus_send_reply(ctx, req, b.head);
	return 0;
}

enum {
	CFG_TC_MODE,
	CFG_DSL_MODE,
	CFG_ANNEX,
	__CFG_MAX,
};

static const struct blobmsg_policy cfg_policy[__CFG_MAX] = {
	[CFG_TC_MODE] = { .name = "tc_mode", .type = BLOBMSG_TYPE_STRING },
	[CFG_DSL_MODE] = { .name = "dsl_mode", .type = BLOBMSG_TYPE_STRING },
	[CFG_ANNEX] = { .name = "annex", .type = BLOBMSG_TYPE_STRING },
};

static int dsl_configure_cb(struct ubus_context *ctx, struct ubus_object *obj,
			    struct ubus_request_data *req, const char *method,
			    struct blob_attr *msg)
{
	struct blob_attr *tb[__CFG_MAX];
	struct nl_msg *nl;
	int ret;

	(void)ctx;
	(void)obj;
	(void)req;
	(void)method;

	blobmsg_parse(cfg_policy, __CFG_MAX, tb, blob_data(msg), blob_len(msg));

	if (ensure_genl_family() < 0)
		return UBUS_STATUS_UNKNOWN_ERROR;

	nl = nlmsg_alloc();
	if (!nl)
		return UBUS_STATUS_UNKNOWN_ERROR;

	if (!genlmsg_put(nl, NL_AUTO_PID, NL_AUTO_SEQ, genl_family_id, 0, 0,
			 AIROHA_XDSL_CMD_SET_CONFIG, AIROHA_XDSL_GENL_VERSION)) {
		nlmsg_free(nl);
		return UBUS_STATUS_UNKNOWN_ERROR;
	}

	if (tb[CFG_TC_MODE]) {
		const char *s = blobmsg_get_string(tb[CFG_TC_MODE]);
		nla_put_u8(nl, AIROHA_XDSL_ATTR_TC_MODE,
			   strcmp(s, "atm") == 0 ? 0 : 1);
	}
	if (tb[CFG_DSL_MODE]) {
		const char *s = blobmsg_get_string(tb[CFG_DSL_MODE]);
		uint8_t mode = 5;
		if (strcmp(s, "adsl1") == 0 || strcmp(s, "adsl2") == 0 ||
		    strcmp(s, "adsl2plus") == 0 || strcmp(s, "adsl") == 0)
			mode = 0;
		nla_put_u8(nl, AIROHA_XDSL_ATTR_DSL_MODE, mode);
	}
	if (tb[CFG_ANNEX]) {
		const char *s = blobmsg_get_string(tb[CFG_ANNEX]);
		nla_put_u8(nl, AIROHA_XDSL_ATTR_ANNEX,
			   (s[0] == 'b' || s[0] == 'B') ? 1 : 0);
	}

	struct nl_cb *cb;
	int err = 1;

	cb = nl_cb_alloc(NL_CB_DEFAULT);
	if (!cb)
		return UBUS_STATUS_UNKNOWN_ERROR;

	nl_cb_err(cb, NL_CB_CUSTOM, error_handler, &err);
	nl_cb_set(cb, NL_CB_FINISH, NL_CB_CUSTOM, finish_handler, &err);
	nl_cb_set(cb, NL_CB_ACK, NL_CB_CUSTOM, ack_handler, &err);

	ret = nl_send_auto_complete(cmd_sock, nl);
	nlmsg_free(nl);
	if (ret < 0) {
		nl_cb_put(cb);
		return UBUS_STATUS_UNKNOWN_ERROR;
	}

	while (err > 0) {
		ret = nl_recvmsgs(cmd_sock, cb);
		if (ret < 0) {
			err = ret;
			break;
		}
	}
	nl_cb_put(cb);
	return err < 0 ? UBUS_STATUS_UNKNOWN_ERROR : 0;
}

static const struct ubus_method dsl_methods[] = {
	UBUS_METHOD_NOARG("metrics", dsl_metrics_cb),
	UBUS_METHOD("configure", dsl_configure_cb, cfg_policy),
};

static struct ubus_object_type dsl_object_type =
	UBUS_OBJECT_TYPE("dsl", dsl_methods);

static struct ubus_object dsl_object = {
	.name = "dsl",
	.type = &dsl_object_type,
	.methods = dsl_methods,
	.n_methods = ARRAY_SIZE(dsl_methods),
};

static int ev_cb(struct nl_msg *msg, void *arg)
{
	struct nlattr *tb[AIROHA_XDSL_ATTR_MAX + 1];
	struct genlmsghdr *gnlh = nlmsg_data(nlmsg_hdr(msg));
	struct xdsl_status st;
	const char *status_str;
	int dummy = 0;

	(void)arg;

	if (gnlh->cmd != AIROHA_XDSL_CMD_EVENT_STATE)
		return NL_OK;

	nla_parse(tb, AIROHA_XDSL_ATTR_MAX, genlmsg_attrdata(gnlh, 0),
		  genlmsg_attrlen(gnlh, 0), NULL);
	parse_status_attrs(tb, &st);
	status_str = st.link ? "UP" : map_state(&st, &dummy);

	if (fork() == 0) {
		setenv("DSL_NOTIFICATION_TYPE", "DSL_INTERFACE_STATUS", 1);
		setenv("DSL_INTERFACE_STATUS", status_str, 1);
		setenv("DSL_TC_LAYER_STATUS", st.tc_mode == 0 ? "ATM" : "EFM", 1);
		execl("/sbin/hotplug-call", "hotplug-call", "dsl", (char *)NULL);
		_exit(127);
	}

	return NL_OK;
}

static void ev_uloop_cb(struct uloop_fd *u, unsigned int events)
{
	(void)u;
	(void)events;
	nl_recvmsgs_default(ev_sock);
}

int main(void)
{
	int grp_id = -1;
	int ret;

	openlog("airoha-xdsl-d", LOG_PID | LOG_PERROR, LOG_DAEMON);

	cmd_sock = nl_socket_alloc();
	ev_sock = nl_socket_alloc();
	if (!cmd_sock || !ev_sock) {
		syslog(LOG_ERR, "nl_socket_alloc failed");
		return 1;
	}

	if (genl_connect(cmd_sock) < 0 || genl_connect(ev_sock) < 0) {
		syslog(LOG_ERR, "genl_connect failed");
		return 1;
	}

	genl_family_id = genl_ctrl_resolve(cmd_sock, AIROHA_XDSL_GENL_NAME);
	if (genl_family_id < 0) {
		syslog(LOG_WARNING, "genl family '%s' not ready yet (will retry)",
		       AIROHA_XDSL_GENL_NAME);
	} else {
		grp_id = genl_ctrl_resolve_grp(ev_sock, AIROHA_XDSL_GENL_NAME,
					       AIROHA_XDSL_MCGRP_EVENTS);
		if (grp_id >= 0) {
			nl_socket_disable_seq_check(ev_sock);
			nl_socket_add_membership(ev_sock, grp_id);
			nl_socket_set_nonblocking(ev_sock);
			nl_socket_modify_cb(ev_sock, NL_CB_VALID, NL_CB_CUSTOM,
					    ev_cb, NULL);
		} else {
			syslog(LOG_WARNING, "genl mcgrp '%s' not found: %d",
			       AIROHA_XDSL_MCGRP_EVENTS, grp_id);
		}
	}

	uloop_init();
	ubus_ctx = ubus_connect(NULL);
	if (!ubus_ctx) {
		syslog(LOG_ERR, "ubus_connect failed");
		return 1;
	}

	ubus_add_uloop(ubus_ctx);
	ret = ubus_add_object(ubus_ctx, &dsl_object);
	if (ret) {
		syslog(LOG_ERR, "ubus_add_object(dsl) failed: %s",
		       ubus_strerror(ret));
		return 1;
	}

	if (grp_id >= 0) {
		ev_ufd.fd = nl_socket_get_fd(ev_sock);
		ev_ufd.cb = ev_uloop_cb;
		uloop_fd_add(&ev_ufd, ULOOP_READ);
	}

	syslog(LOG_INFO, "started (genl_id=%d, grp_id=%d)", genl_family_id, grp_id);
	uloop_run();
	ubus_free(ubus_ctx);
	uloop_done();
	closelog();
	return 0;
}
