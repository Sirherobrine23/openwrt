--[[
  Wireshark Lua dissector for Linux xpon-diag monitor frames (xponmon0 / legacy xponmon-rx/tx)
  and raw OMCI frames (EtherType 0x88B5 / ETH_P_802_EX1, compatible with omcilog2pcap / xpon-diag pcap).

  Monitor header v2 (12 bytes, big-endian):
    offset 0 (2B):   magic ("XP", 0x58 0x50)
    offset 2 (u8):   version (2)
    offset 3 (u8):   type (1 = GPON PLOAM, 2 = XGS-PON PLOAM, 3 = OMCI, 4 = EPON OAM)
    offset 4 (u8):   flags (bit0=TX, bit1=FAKED, bit2=EXTENDED)
    offset 5 (u8):   reserved
    offset 6 (be16): port (ONU-ID for PLOAM, GEM Port for OMCI, LLID for EPON OAM)
    offset 8 (be32): device_id (xPON device ID)
    offset 12..:     payload

  Also supports legacy v1 (8-byte header) and raw OMCI fallback (Device ID 0x0A/0x0B at offset 3).
  Self-contained (no BinDecHex.lua dependency) and compatible with Wireshark 3.x/4.x (Lua 5.1-5.5).
--]]

-- Pure-Lua hex-to-binary helper (replaces BinDecHex.lua, Lua 5.1-5.5 compatible)
local hex2bin_map = {
	["0"] = "0000", ["1"] = "0001", ["2"] = "0010", ["3"] = "0011",
	["4"] = "0100", ["5"] = "0101", ["6"] = "0110", ["7"] = "0111",
	["8"] = "1000", ["9"] = "1001", ["a"] = "1010", ["b"] = "1011",
	["c"] = "1100", ["d"] = "1101", ["e"] = "1110", ["f"] = "1111",
}

local function hex2bin(s)
	local parts = {}
	for ch in string.gmatch(tostring(s), ".") do
		local b = hex2bin_map[string.lower(ch)]
		if b then
			parts[#parts + 1] = b
		end
	end
	return table.concat(parts, " ")
end

local function format_pon_sn(tvb_range)
	if tvb_range:len() < 8 then
		return tostring(tvb_range)
	end
	local vendor = {}
	for idx = 0, 3 do
		local c = tvb_range(idx, 1):uint()
		if c >= 0x20 and c <= 0x7e then
			vendor[#vendor + 1] = string.char(c)
		else
			vendor[#vendor + 1] = "."
		end
	end
	return string.format("%s%08X", table.concat(vendor), tvb_range(4, 4):uint())
end

-- Interface name extractor to infer RX (Downstream) vs TX (Upstream) when captured on xponmon-rx / xponmon-tx
local f_iface_name = Field.new("frame.interface_name")

-- ============================================================================
-- Protocol definitions
-- ============================================================================
local xpon_diag = Proto("xpon_diag", "xPON Diagnostics Monitor")
local gpon_ploam = Proto("gpon_ploam", "GPON PLOAM (G.984.3)")
local xgspon_ploam = Proto("xgspon_ploam", "XGS-PON PLOAM (G.9807.1)")
local epon_oam = Proto("xpon_epon_oam", "EPON OAM (IEEE 802.3ah)")
local omciproto = Proto("xpon_omci", "xPON OMCI Protocol")

local omci_table_state = {}

function omciproto.init()
	omci_table_state = {}
end

-- Preferences for PLOAM direction when interface name doesn't contain rx/tx
local DIR_AUTO = 0
local DIR_DOWN = 1
local DIR_UP   = 2

xpon_diag.prefs.ploam_dir = Pref.enum(
	"PLOAM direction fallback",
	DIR_AUTO,
	"Direction used for PLOAM decoding when interface name is not xponmon-rx / xponmon-tx",
	{
		{ 1, "Auto (infer from interface, default Downstream)", DIR_AUTO },
		{ 2, "Force Downstream (RX / OLT -> ONU)", DIR_DOWN },
		{ 3, "Force Upstream (TX / ONU -> OLT)", DIR_UP },
	},
	false
)

local function resolve_ploam_dir(pinfo)
	if pinfo and pinfo.private and pinfo.private["xpon_diag.dir"] then
		local d = pinfo.private["xpon_diag.dir"]
		if d == "US" or d == "DS" then return d end
	end

	local pref = xpon_diag.prefs.ploam_dir
	if pref == DIR_DOWN then return "DS" end
	if pref == DIR_UP then return "US" end

	local ok, fi = pcall(f_iface_name)
	if ok and fi then
		local name = string.lower(tostring(fi))
		if string.find(name, "tx", 1, true) then
			return "US"
		elseif string.find(name, "rx", 1, true) then
			return "DS"
		end
	end
	return "DS"
end

-- ============================================================================
-- OMCI ME definitions & fields (from ITU-T G.984.4 / G.988 omci.lua)
-- ============================================================================
function me257_omcc_ver(f, expanded_view, omcc_v)
	expanded_view:add(f.me257_omcc_v, omcc_v)
end
local me257_omcc_v = {
	[128]="ITU-T G.984.4 (06/04)",
	[129]="ITU-T G.984.4 2004 Amd.1 (06/05)",
	[130]="ITU-T G.984.4 2004 Amd.2 (03/06)",
	[131]="ITU-T G.984.4 2004 Amd.3 (12/06)",
	[132]="ITU-T G.984.4 2008 (02/08)",
	[133]="ITU-T G.984.4 2008 Amd.1 (06/09)",
	[134]="ITU-T G.984.4 2008 Amd.2 (2009) Baseline",
	[135]="ITU-T G.984.4 2008 Amd.2 (2009) Extended",
	[160]="ITU-T G.988 (2010) Baseline",
	[161]="ITU-T G.988 Amd.1 (2011) Baseline",
	[162]="ITU-T G.988 Amd.2 (2012) Baseline",
	[163]="ITU-T G.988 (2012) Baseline",
	[164]="ITU-T G.988 Amd. 1 (2014) Baseline",
	[176]="ITU-T G.988 (2010) Extended",
	[177]="ITU-T G.988 Amd.1 (2011) Extended",
	[178]="ITU-T G.988 Amd.2 (2012) Extended",
	[179]="ITU-T G.988 (2012) Extended",
	[180]="ITU-T G.988 Amd1 (2014) Extended",
}

function me257_security_cap(f, expanded_view, sec_cap)
	expanded_view:add(f.me257_sec_cap, sec_cap)
end

local me257_sec_cap_meta = {
	__index = function(t, k)   
		if k < 3 and k > 7 then
			return "Reserved"
		elseif k > 7  and k < 11 then
			return "Reserved"
		elseif k > 11  and k < 15 then
			return "Reserved"
		elseif k > 15 and k < 19 then
			return "Reserved"
		elseif k > 19 and k < 23 then
			return "Reserved"
		elseif k > 23 and k < 27 then
			return "Reserved"
		elseif k > 27 and k < 31 then
			return "Reserved"
		elseif k > 31 then
			return "Reserved"
		end
	end
}

local me257_sec_cap = {
	[0]="Reserved",
	[1]="AES-128 payload encryption supported",
	[2]="Reserved",
	[3]="AES-128 and AES-256 payload encryption supported",
	[7]="AES-128, AES-256, and Camellia-128 payload encryption supported",
	[11]="AES-128, AES-256, and Camellia-256 payload encryption",
	[15]="AES-128, AES-256, Camellia-128 and Camellia-256 payload encryption supported",
	[19]="AES-128, AES-256, and SM4(-128) payload encryption supported",
	[23]="AES-128, AES-256, SM4(-128), and Camellia-128 payload encryption supported",
	[27]="AES-128, AES-256, SM4(-128), and Camellia-256 payload encryption supported",
	[31]="AES-128, AES-256, SM4(-128), Camellia-128, and Camellia-256 payload encryption supported",
}

setmetatable(me257_sec_cap, me257_sec_cap_meta)

function me257_security_mode(f, expanded_view, sec_mode)
	expanded_view:add(f.me257_sec_mode, sec_mode)
end

local me257_sec_mode_meta = {
	__index = function(t, k)
		return "Reserved"
	end
}

local me257_sec_mode = {
	[1]="AES-128 algorithm",
	[2]="AES-256 algorithm",
	[3]="Camellia-128 algorithm",
	[4]="Camellia-256 algorithm",
	[5]="SM4(-128) algorithm",
}
setmetatable(me257_sec_mode, me257_sec_mode_meta)

function me257_connectivity_cap(f, expanded_view, conn_type)
	for i=1,15 do
		if conn_type:bitfield(16-i,1) == 1 then
			expanded_view:add(f.me257_conn_type, i)
		end
	end
end

function me257_connectivity_mode(f, expanded_view, conn_type)
	for i=1,7 do
		if conn_type:bitfield(8-i,1) == 1 then
			expanded_view:add(f.me257_conn_type, i)
		end
	end
end

local me257_conn_type_meta = {
	__index = function(t, k)
		return "Reserved"
	end
}

local me257_conn_type = {
	[1]="N:1 bridging",
	[2]="1:M mapping",
	[3]="1:P filtering",
	[4]="N:M bridge-mapping",
	[5]="1:MP map-filtering",
	[6]="N:P bridge-filtering",
	[7]="N:MP bridge-map-filtering",
}

setmetatable(me257_conn_type, me257_conn_type_meta)

function me257_qos_flexibility(f, expanded_view, qos_flex)
	for i=1,15 do
		if qos_flex:bitfield(16-i,1) == 1 then
			expanded_view:add(f.me257_qos_flex, i)
		end
	end
end

local me257_qos_flex_meta = {
	__index = function(t, k)
		return "Reserved"
	end
}

local me257_qos_flex = {
	[1]="Priority queue ME: Port field of related port attribute is RW and can point to any T-CONT or UNI port in the same slot",
	[2]="Priority queue ME: The traffic scheduler pointer is permitted to refer to any other traffic scheduler in the same slot",
	[3]="Traffic scheduler ME: T-CONT pointer is RW",
	[4]="Traffic scheduler ME: Policy attribute is RW",
	[5]="T-CONT ME: Policy attribute is RW",
	[6]="Priority queue ME: Priority field of related port attribute is RW",
}

setmetatable(me257_qos_flex, me257_qos_flex_meta)



function dissect_evto_table_rule ( f, content_subtree, evto )
	local evto_w1 = evto:bitfield(0,32)
	local evto_w2 = evto:bitfield(32,32)
	local evto_w3 = evto:bitfield(64,32)
	local evto_w4 = evto:bitfield(96,32)
	local fo_prio = evto:bitfield(0,4)
	local fo_vid  = evto:bitfield(4,13)
	local fo_tpid  = evto:bitfield(17,3)
	local fo_pad  = evto:bitfield(20,12)
	expanded_view_w1 = content_subtree:add(f.evto_word, evto_w1)
	expanded_view_w1:add(f.evto_fo_prio, evto_w1)
	expanded_view_w1:add(f.evto_fo_vid, evto_w1)
	expanded_view_w1:add(f.evto_fo_tpid, evto_w1)
	expanded_view_w1:add(f.evto_fo_pad, evto_w1)
	expanded_view_w2 = content_subtree:add(f.evto_word, evto_w2)
	expanded_view_w2:add(f.evto_fi_prio, evto_w2)
	expanded_view_w2:add(f.evto_fi_vid, evto_w2)
	expanded_view_w2:add(f.evto_fi_tpid, evto_w2)
	expanded_view_w2:add(f.evto_fi_pad, evto_w2)
	expanded_view_w2:add(f.evto_fi_etht, evto_w2)
	if evto_w3 == 0xffffffff and evto_w4 == 0xffffffff then
		expanded_view_w3 = content_subtree:add("Delete entry")
	else
		expanded_view_w3 = content_subtree:add(f.evto_word, evto_w3)
		expanded_view_w3:add(f.evto_to_ttr, evto_w3)
		expanded_view_w3:add(f.evto_to_pad, evto_w3)
		expanded_view_w3:add(f.evto_to_prio, evto_w3)
		expanded_view_w3:add(f.evto_to_vid, evto_w3)
		expanded_view_w3:add(f.evto_to_tpid, evto_w3)
		expanded_view_w4 = content_subtree:add(f.evto_word, evto_w4)
		expanded_view_w4:add(f.evto_ti_pad, evto_w4)
		expanded_view_w4:add(f.evto_ti_prio, evto_w4)
		expanded_view_w4:add(f.evto_ti_vid, evto_w4)
		expanded_view_w4:add(f.evto_ti_tpid, evto_w4)
	end
end

function dissect_dacl_table_rule (f, expanded_view, dacl)
	local table_ctl = dacl:bitfield(0,16)
	expanded_view:add(f.dacl_tc_sctl, table_ctl)
	expanded_view:add(f.dacl_tc_rpid, table_ctl)
	expanded_view:add(f.dacl_tc_tst, table_ctl)
	expanded_view:add(f.dacl_tc_rkey, table_ctl)

	expanded_view:add(f.dacl_rp0_gem, dacl(2,2))
	expanded_view:add(f.dacl_rp0_vid, dacl(4,2))
	expanded_view:add(f.dacl_rp0_sip, dacl(6,4))
	expanded_view:add(f.dacl_rp0_dips, dacl(10,4))
	expanded_view:add(f.dacl_rp0_dipe, dacl(14,4))
	expanded_view:add(f.dacl_rp0_igbw, dacl(18,4))
	expanded_view:add(f.dacl_rp0_res, dacl(22,2))
end

function dissect_vlan_filter_table ( f, expanded_view, vfl)
	for i = 0, 11 do
		local vlan_id = vfl(i*2,2)
		expanded_view:add(f.type_vid, vlan_id)
	end
end

function dissect_vlan_filter_fwd_op( f, expanded_view, vfo)
	expanded_view:add(f.vf_fwd_op, vfo)
end

local vf_fwd_op = {
	[0]="Tagged - Bridging (a) (no investigation), Untagged - Bridging (a)",
	[1]="Tagged - Discarding (c), Untagged - Bridging (a)",
	[2]="Tagged - Bridging (a) (no investigation), Untagged - Discarding (c)",
	[3]="Tagged - Action (h) (VID investigation) , Untagged - Bridging (a)",
	[4]="Tagged - Action (h) (VID investigation) , Untagged - Discarding (c)",
	[5]="Tagged - Action (g) (VID investigation), Untagged - Bridging (a)",
	[6]="Tagged - Action (g) (VID investigation), Untagged - Discarding (c)",
	[7]="Tagged - Action (h) (user priority investigation), Untagged - Bridging (a)",
	[8]="Tagged - Action (h) (user priority investigation), Untagged - Discarding (c)",
	[9]="Tagged - Action (g) (user priority investigation), Untagged - Bridging (a)",
	[10]="Tagged - Action (g) (user priority investigation), Untagged - Discarding (c)",
	[11]="Tagged - Action (h) (TCI investigation), Untagged - Bridging (a)",
	[12]="Tagged - Action (h) (TCI investigation), Untagged - Discarding (c)",
	[13]="Tagged - Action (g) (TCI investigation), Untagged - Bridging (a)",
	[14]="Tagged - Action (g) (TCI investigation), Untagged - Discarding (c)",
	[15]="Tagged - Action (h) (VID investigation), Untagged - Bridging (a)",
	[16]="Tagged - Action (h) (VID investigation), Untagged - Discarding (c)",
	[17]="Tagged - Action (h) (user priority investigation) , Untagged - Bridging (a)",
	[18]="Tagged - Action (h) (user priority investigation) , Untagged - Discarding (c)",
	[19]="Tagged - Action (h) (TCI investigation), Untagged - Bridging (a)",
	[20]="Tagged - Action (h) (TCI investigation), Untagged - Discarding (c)",
	[21]="Tagged - Bridging (a) (no investigation), Untagged - Discarding (c)",
	[22]="Tagged - Action (j) (VID investigation), Untagged - Bridging (a)",
	[23]="Tagged - Action (j) (VID investigation), Untagged - Discarding (c)",
	[24]="Tagged - Action (j) (user priority investigation) , Untagged - Bridging (a)",
	[25]="Tagged - Action (j) (user priority investigation) , Untagged - Discarding (c)",
	[26]="Tagged - Action (j) (TCI investigation), Untagged - Bridging (a)",
	[27]="Tagged - Action (j) (TCI investigation), Untagged - Discarding (c)",
	[28]="Tagged - Action (h) (VID investigation), Untagged - Bridging (a)",
	[29]="Tagged - Action (h) (VID investigation), Untagged - Discarding (c)",
	[30]="Tagged - Action (h) (user priority investigation) , Untagged - Bridging (a)",
	[31]="Tagged - Action (h) (user priority investigation) , Untagged - Discarding (c)",
	[32]="Tagged - Action (h) (TCI investigation), Untagged - Bridging (a)",
	[33]="Tagged - Action (h) (TCI investigation), Untagged - Discarding (c)",
}

local evto_prio_f_meta = {
	__index = function(t, k)   
		if k < 14 and k > 8 then
			return "Reserved"
		end
	end
}

local evto_prio_f = {
	[0]="Match priority 0", 
	[1]="Match priority 1", 
	[2]="Match priority 2", 
	[3]="Match priority 3", 
	[4]="Match priority 4", 
	[5]="Match priority 5", 
	[6]="Match priority 6", 
	[7]="Match priority 7", 
	[8]="Match any priority",
	[14]="Default residual filter",
	[15]="Ignore filter"
}
setmetatable(evto_prio_f, evto_prio_f_meta)

local evto_vid_f_meta = {
	__index = function(t,k)
		if k >= 2 and k <= 4094 then 
			return "VLAN " .. k
		else 
			return "Reserved"
		end
	end
}

local evto_vid_f = {
	[0]="match VLANID 0 - Could be untagged!",
	[1]="match VLANID 1 - VLAN1 has special meaning!",
	[4096]="match any VLANID"
}
setmetatable(evto_vid_f, evto_vid_f_meta)

local evto_tpid_f_meta = {
	__index = function(t, k)   
    		if k > 0  and  k < 4 then
			return "Reserved"
		end
	end
}

local evto_tpid_f = {
	[0]="Do not filter",
	[4]="Filter TPID for 0x8100",
	[5]="Filter for input TPID, DEI bit don't care",
	[6]="Filter for input TPID, DEI bit = 0",
	[7]="Filter for input TPID, DEI bit = 1"
}
setmetatable(evto_tpid_f, evto_tpid_f_meta)

local evto_ethert_meta = {
	__index = function(t, k)   
		if k > 5 then
			return "Reserved"
		end
	end
}

local evto_ethert = {
	[0]="Do not filter on Ethertype",
	[1]="Filter Ethertype for 0x0800 (IPoE)",
	[2]="Filter Ethertype for 0x8863 (PPPoE)",
	[3]="Filter Ethertype for 0x0806 (ARP)",
	[4]="Filter Ethertype for 0x86DD (IPv6 IPoE)",
	[5]="Filter Ethertype for 0x888E (EAPOL)"
}
setmetatable(evto_ethert, evto_ethert_meta)

local evto_pad_meta = {
	__index = function(t, k)
		if k > 0  then
			return "Reserved, signs of illegal use of padding!"
		end
	end
}

local evto_pad = {
	[0]="Reserved"
}
setmetatable(evto_pad, evto_pad_meta)

local evto_ttr = {
	[0]="Remove no VLAN tags",
	[1]="Remove 1 VLAN tag",
	[2]="Remove 2 VLAN tags",
	[3]="Discard the frame, no symmetric downstream operation"
}

local evto_prio_t_meta = {
	__index = function(t, k)
		if k > 10  and  k < 15 then
			return "Reserved"
		end
	end
}

local evto_prio_t = {
	[0]="Add VLAN tag with priority value 0",
	[1]="Add VLAN tag with priority value 1",
	[2]="Add VLAN tag with priority value 2",
	[3]="Add VLAN tag with priority value 3",
	[4]="Add VLAN tag with priority value 4",
	[5]="Add VLAN tag with priority value 5",
	[6]="Add VLAN tag with priority value 6",
	[7]="Add VLAN tag with priority value 7",
	[8]="Add VLAN tag copy priority from received inner VLAN tag",
	[9]="Add VLAN tag copy priority from received outer VLAN tag",
	[10]="Add VLAN tag and derive priority from DSCP-Pbit mapping table",
	[15]="Do not add a VLAN tag"
}
setmetatable(evto_prio_t, evto_prio_t_meta)

local evto_vid_t_meta = {
	__index = function(vid, j)
		if j >= 2 and j <= 4094 then
			return "Set VLANID to " .. j .. ""
		else
			return "Reserved"
		end
	end
}

local evto_vid_t = {
	[0]="Set VLANID to 0 - may imply untagged!",
	[1]="Set VLANID to 1 - Note, VLAN1 has special meaning!",
	[4096]="Copy the VLANID from received inner VLAN tag",
	[4097]="Copy the VLANID from received outer VLAN tag",
}
setmetatable(evto_vid_t, evto_vid_t_meta)

local evto_tpid_t = {
	[0]="Copy TPID and DEI from received inner VLAN tag",
	[1]="Copy TPID and DEI from received outer VLAN tag",
	[2]="Set TPID to output TPID, copy DEI from received inner VLAN tag",
	[3]="Set TPID to output TPID, copy DEI from received outer VLAN tag",
	[4]="Set TPID to 0x8100",
	[5]="Reserved",
	[6]="Set TPID to output TPID and DEI to 0",
	[7]="Set TPID to output TPID and DEI to 1"
}

local dacl_tc_sctrl = {
	[0]="Reserved",
	[1]="(Over)write entry to table with row part ID and key",
	[2]="Delete entry including row parts from table",
	[3]="Clear all entries from tabel",
}

local dacl_tc_rpid_meta = {
	__index = function(t, k)   
		if k > 2 then
			return "Reserved"
		end
	end
}

local dacl_tc_rpid = {
	[0]="Row part is of format 0",
	[1]="Row part is of format 1",
	[2]="Row part is of format 2",
}
setmetatable(dacl_tc_rpid, dacl_tc_rpid_meta)

local dacl_tc_tst = {
	[0]="No",
	[1]="Yes"
}


local msgtype_meta = {
	__index = function(t, k)   
		if k < 4 or k > 29 then
			return "Reserved"
		end
	end
}

local msgtype = {
	[4]="Create",
	[5]="Create Complete Connection",
	[6]="Delete",
	[7]="Delete Complete Connection",
	[8]="Set",
	[9]="Get",
	[10]="Get Complete Connection",
	[11]="Get All Alarms",
	[12]="Get All Alarms Next",
	[13]="MIB Upload",
	[14]="MIB Upload Next",
	[15]="MIB Reset",
	[16]="Alarm",
	[17]="Attribute Value Change",
	[18]="Test",
	[19]="Start Software Download",
	[20]="Download Section",
	[21]="End Software Download",
	[22]="Activate Software",
	[23]="Commit Software",
	[24]="Synchronize Time",
	[25]="Reboot",
	[26]="Get Next",
	[27]="Test Result",
	[28]="Get Current Data",
	[29]="SetTable"
}
setmetatable(msgtype, msgtype_meta)

local msg_result_meta = {
	__index = function(t, k)   
		if k == 7 or k == 8 or k > 9 then
			return "Unknown"
		end
	end
}

local msg_result= {
	[0] = "Command processed successfully",
	[1] = "Command processing error",
	[2] = "Command not supported",
	[3] = "Command parameter error",
	[4] = "Unknown managed entity",
	[5] = "Unknown managed entity instance",
	[6] = "Device busy",
	[9] = "Attribute failed or unknown"
}
setmetatable(msg_result, msg_result_meta)

local test_message_name = {}
local test_message_name_meta = {
	__index = function(t, k)
		if k >= 0 and k <= 6 then
			return "Reserved for future use"
		elseif k == 7 then
			return "Self test"
		elseif k > 7 and k <=255 then 
			return "Vendor specific" 
		else
			return "***ERROR: Not a Test ID*** (" .. k .. ")"
		end
	end
}
setmetatable(test_message_name, test_message_name_meta)

local mt2 = {
  __index = function(t2, k)   
	local returntable = {}
	if k >= 172 and k <= 239 then
		returntable.me_class_name= "Reserved for future B-PON managed entities"
	elseif k >= 240 and k <= 255 then
		returntable.me_class_name= "Reserved for vendor-specific managed entities"
	elseif k >= 350 and k <= 399 then 
		returntable.me_class_name= "Reserved for vendor-specific use"
	elseif k >= 453 and k <= 65279 then 
		returntable.me_class_name= "Reserved for future standardization" 
	elseif k >= 65280 and k <= 65535 then 
		returntable.me_class_name= "Reserved for vendor-specific use"
	else
		returntable.me_class_name= "***TBD*** (" .. k .. ")"
    end
	return returntable
  end
}

local omci_def = {
[2] = { me_class_name = "ONT Data",
	{ attname="MIB Data Sync", length=1, setbycreate=false }},

[5] = { me_class_name = "Cardholder",
	{ attname="Actual Plug-in Unit Type", length=1, setbycreate=false },
	{ attname="Expected Plug-in Unit Type", length=1, setbycreate=false },
	{ attname="Expected Port Count", length=1, setbycreate=false },
	{ attname="Expected Equipment Id", length=20, setbycreate=false },
	{ attname="Actual Equipment Id", length=20, setbycreate=false },
	{ attname="Protection Profile Pointer", length=1, setbycreate=false },
	{ attname="Invoke Protection Switch", length=1, setbycreate=false },
	{ attname="Alarm-reporting control (ARC)", length=1, setbycreate=false },
	{ attname="ARC interval", length=1, setbycreate=false }},

[6] = { me_class_name = "Circuit Pack",
	{ attname="Type", length=1, setbycreate=true },
	{ attname="Number of ports", length=1, setbycreate=false },
	{ attname="Serial Number", length=8, setbycreate=false },
	{ attname="Version", length=14, setbycreate=false },
	{ attname="Vendor Id", length=4, setbycreate=false },
	{ attname="Administrative State", length=1, setbycreate=true },
	{ attname="Operational State", length=1, setbycreate=false },
	{ attname="Bridged or IP Ind", length=1, setbycreate=false },
	{ attname="Equipment Id", length=20, setbycreate=false },
	{ attname="Card Configuration", length=1, setbycreate=true },
	{ attname="Total T-CONT Buffer Number", length=1, setbycreate=false },
	{ attname="Total Priority Queue Number", length=1, setbycreate=false },
	{ attname="Total Traffic Scheduler Number", length=1, setbycreate=false },
	{ attname="Power Shed Override", length=4, setbycreate=false }},

[7] = { me_class_name = "Software Image",
	{ attname="Version", length=14, setbycreate=false },
	{ attname="Is committed", length=1, setbycreate=false },
	{ attname="Is active", length=1, setbycreate=false },
	{ attname="Is valid", length=1, setbycreate=false },
	{ attname="Product code", length=25, setbycreate=false },
	{ attname="Image hash", length=16, setbycreate=false }},

[11] = { me_class_name = "Physical path termination point Ethernet UNI",
	{attname="Expected Type",			length=1, setbycreate=false},
	{attname="Sensed Type",				length=1, setbycreate=false},
	{attname="Auto Detection Configuration",	length=1, setbycreate=false},
	{attname="Ethernet Loopback Configuration",	length=1, setbycreate=false},
	{attname="Administrative State",		length=1, setbycreate=false},
	{attname="Operational State",			length=1, setbycreate=false},
	{attname="Configuration Ind",			length=1, setbycreate=false},
	{attname="Max Frame Size",			length=2, setbycreate=false},
	{attname="DTE or DCE",				length=1, setbycreate=false},
	{attname="Pause Time",				length=2, setbycreate=false},
	{attname="Bridged or IP Ind",			length=1, setbycreate=false},
	{attname="ARC",					length=1, setbycreate=false},
	{attname="ARC Interval",			length=1, setbycreate=false},
	{attname="PPPoE Filter",			length=1, setbycreate=false},
	{attname="Power Control",			length=1, setbycreate=false},
	{attname="Disable packet-based time sync", 	length=1, setbycreate=false}},

[24] = { me_class_name = "Ethernet PM History Data",
	{ attname="Interval End Time", length=1, setbycreate=false },
	{ attname="Threshold Data 1/2 Id", length=2, setbycreate=true },
	{ attname="FCS errors Drop events", length=4, setbycreate=false },
	{ attname="Excessive Collision Counter", length=4, setbycreate=false },
	{ attname="Late Collision Counter", length=4, setbycreate=false },
	{ attname="Frames too long", length=4, setbycreate=false },
	{ attname="Buffer overflows on Receive", length=4, setbycreate=false },
	{ attname="Buffer overflows on Transmit", length=4, setbycreate=false },	
	{ attname="Single Collision Frame Counter", length=4, setbycreate=false },	
	{ attname="Multiple Collisions Frame Counter", length=4, setbycreate=false },
	{ attname="SQE counter", length=4, setbycreate=false },
	{ attname="Deferred Transmission Counter", length=4, setbycreate=false },
	{ attname="Internal MAC Transmit Error Counter", length=4, setbycreate=false },
	{ attname="Carrier Sense Error Counter", length=4, setbycreate=false },
	{ attname="Alignment Error Counter", length=4, setbycreate=false },
	{ attname="Internal MAC Receive Error Counter", length=4, setbycreate=false}},

[44] = { me_class_name = "Vendor Specific",
	{ attname="Sub-Entity", length=1, setbycreate=true },
	subentity_attr = {}},
		
[45] = { me_class_name = "MAC Bridge Service Profile",
	{ attname="Spanning tree ind", length=1, setbycreate=true },
	{ attname="Learning ind", length=1, setbycreate=true },
	{ attname="Port bridging ind", length=1, setbycreate=true },
	{ attname="Priority", length=2, setbycreate=true },
	{ attname="Max age", length=2, setbycreate=true },
	{ attname="Hello time", length=2, setbycreate=true },
	{ attname="Forward delay", length=2, setbycreate=true },
	{ attname="Unknown MAC address discard", length=1, setbycreate=true },
	{ attname="MAC learning depth", length=1, setbycreate=true },
	{ attname="Dynamic filtering ageing time", length=4, setbycreate=false }},

[46] = { me_class_name = "MAC bridge configuration data",
	{ attname="Bridge MAC address", length=6, setbycreate=true },
	{ attname="Bridge priority", length=2, setbycreate=true },
	{ attname="Designated root", length=8, setbycreate=true },
	{ attname="Root path cost", length=4, setbycreate=true },
	{ attname="Bridge port count", length=1, setbycreate=true },
	{ attname="Root port num", length=2, setbycreate=true },
	{ attname="Hello time", length=2, setbycreate=true },
	{ attname="Forward delay", length=2, setbycreate=true }},

[47] = { me_class_name = "MAC bridge port configuration data",
	{ attname="Bridge ID pointer", length=2, setbycreate=true },
	{ attname="Port num", length=1, setbycreate=true },
	{ attname="TP type", length=1, setbycreate=true },
	{ attname="TP pointer", length=2, setbycreate=true },
	{ attname="Port priority", length=2, setbycreate=true },
	{ attname="Port path cost", length=2, setbycreate=true },
	{ attname="Port spanning tree ind", length=1, setbycreate=true },
	{ attname="Encapsulation method - Deprecated 1", length=1, setbycreate=true },
	{ attname="LAN FCS ind - Deprecated 2", length=1, setbycreate=true },
	{ attname="Port MAC address", length=6, setbycreate=false },
	{ attname="Outbound TD pointer", length=2, setbycreate=false },
	{ attname="Inbound TD pointer", length=2, setbycreate=false },
	{ attname="MAC learning depth", length=1, setbycreate=true },
	{ attname="LASP ID pointer", length=2, setbycreate=true }},

[48] = { me_class_name = "MAC bridge port designation data",
	{ attname="Designated bridge root cost port", length=24, setbycreate=false },
	{ attname="Port state", length=1, setbycreate=false }},

[49] = { me_class_name = "MAC bridge port filter table data",
	{ attname="MAC filter table", length=8, setbycreate=false }},

[50] = { me_class_name = "MAC bridge port bridge table data",
	{ attname="Bridge table", length=8, setbycreate=false }},

[51] = { me_class_name = "MAC Bridge PM History Data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 ID", length=2, setbycreate=true },
	{ attname="Bridge learning entry discard count", length=4, setbycreate=false }},

[52] = { me_class_name = "MAC Bridge Port PM History Data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="Forwarded frame counter", length=4, setbycreate=false },	
	{ attname="Delay exceeded discard counter", length=4, setbycreate=false },	
	{ attname="MTU exceeded discard counter", length=4, setbycreate=false },	
	{ attname="Received frame counter", length=4, setbycreate=false },	
	{ attname="Received and discarded counter", length=4, setbycreate=false }},

[53] = { me_class_name = "Physical path termination point POTS UNI",
	{ attname="Administrative state", length=1, setbycreate=false },
	{ attname="Deprecated", length=2, setbycreate=false },
	{ attname="ARC", length=1, setbycreate=false },
	{ attname="ARC interval", length=1, setbycreate=false },
	{ attname="Impedance", length=1, setbycreate=false },
	{ attname="Transmission path", length=1, setbycreate=false },
	{ attname="Rx gain", length=1, setbycreate=false },
	{ attname="Tx gain", length=1, setbycreate=false },
	{ attname="Operational state", length=1, setbycreate=false },
	{ attname="Hook state", length=1, setbycreate=false },
	{ attname="POTS holdover time", length=2, setbycreate=false },
	{ attname="Nominal feed voltage", length=1, setbycreate=false },
	{ attname="Loss of softswitch", length=1, setbycreate=false }},

[58] = { me_class_name = "Voice service profile",
	{ attname="Announcement type", length=1, setbycreate=true },
	{ attname="Jitter target", length=2, setbycreate=true },
	{ attname="Jitter buffer max", length=2, setbycreate=true },	
	{ attname="Echo cancel ind", length=1, setbycreate=true },
	{ attname="PSTN protocol variant", length=2, setbycreate=true },
	{ attname="DTMF digit levels", length=2, setbycreate=true },
	{ attname="DTMF digit duration", length=2, setbycreate=true },
	{ attname="Hook flash minimum time", length=2, setbycreate=true },
	{ attname="Hook flash maximum time", length=2, setbycreate=true },
	{ attname="Tone pattern table", length=20, setbycreate=false },
	{ attname="Tone event table", length=7, setbycreate=false },
	{ attname="Ringing pattern table", length=5, setbycreate=false },
	{ attname="Ringing event table", length=7, setbycreate=false }},

[78] = { me_class_name = "VLAN tagging operation configuration data",
	{attname="Upstream VLAN tagging operation mode", length=1, setbycreate=true},
	{attname="Upstream VLAN tag TCI value", length=2, setbycreate=true},
	{attname="Downstream VLAN tagging operation mode",	length=1, setbycreate=true},
	{attname="Association type", length=1, setbycreate=true},
	{attname="Associated ME pointer", length=2, setbycreate=true}},

[79] = { me_class_name = "MAC bridge port filter preassign table",
	{ attname="IPv4 multicast filtering", length=1, setbycreate=false },
	{ attname="IPv6 multicast filtering", length=1, setbycreate=false },
	{ attname="IPv4 broadcast filtering", length=1, setbycreate=false },
	{ attname="RARP filtering", length=1, setbycreate=false },
	{ attname="IPX filtering", length=1, setbycreate=false },
	{ attname="NetBEUI filtering", length=1, setbycreate=false },
	{ attname="AppleTalk filtering", length=1, setbycreate=false },
	{ attname="Bridge management information filtering", length=1, setbycreate=false },
	{ attname="ARP filtering", length=1, setbycreate=false },
	{ attname="PPPoE broadcast filtering", length=1, setbycreate=false }},
	
[82] = { me_class_name = "Physical path termination point Video UNI",
	{attname="Administrative State", length=1, setbycreate=false},
	{attname="Operational State", length=1, setbycreate=false},
	{attname="ARC",	length=1, setbycreate=false},
	{attname="ARC Interval", length=1, setbycreate=false},
	{attname="Power Control", length=1, setbycreate=false}},
	
[84] = { me_class_name = "VLAN tagging filter data",
	{attname="VLAN filter list", 	length=24, setbycreate=true, callback=dissect_vlan_filter_table},
	{attname="Forward operation", 	length=1, setbycreate=true, callback=dissect_vlan_filter_fwd_op},
	{attname="Number of entries", 	length=1, setbycreate=true}},

[89] = { me_class_name = "Ethernet PM History Data 2",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="PPPoE filtered frame counter", length=4, setbycreate=false }},
	
[90] = { me_class_name = "Physical path termination point Video ANI",
	{attname="Administrative State", length=1, setbycreate=false},
	{attname="Operational State", length=1, setbycreate=false},
	{attname="ARC",	length=1, setbycreate=false},
	{attname="ARC Interval", length=1, setbycreate=false},
	{attname="Frequency Range Low", length=1, setbycreate=false},
	{attname="Frequency Range High", length=1, setbycreate=false},
	{attname="Signal Capability", length=1, setbycreate=false},
	{attname="Optical Signal Level", length=1, setbycreate=false},
	{attname="Pilot Signal Level", length=1, setbycreate=false},
	{attname="Signal Level min", length=1,	setbycreate=false},
	{attname="Signal Level max", length=1,	setbycreate=false},
	{attname="Pilot Frequency", length=4,	setbycreate=false},
	{attname="AGC Mode", length=1,	setbycreate=false},
	{attname="AGC Setting", length=1,	setbycreate=false},	
	{attname="Video Lower Optical Threshold", length=1, setbycreate=false},
	{attname="Video Upper Optical Threshold", length=1, setbycreate=false}},
 
 [130] = { me_class_name = "802.1P Mapper Service Profile",
	{attname="TP Pointer",					length=2,  setbycreate=true},
	{attname="Interwork TP pointer for P-bit priority 0",	length=2,  setbycreate=true},
	{attname="Interwork TP pointer for P-bit priority 1",	length=2,  setbycreate=true},
	{attname="Interwork TP pointer for P-bit priority 2",	length=2,  setbycreate=true},
	{attname="Interwork TP pointer for P-bit priority 3",	length=2,  setbycreate=true},
	{attname="Interwork TP pointer for P-bit priority 4",	length=2,  setbycreate=true},
	{attname="Interwork TP pointer for P-bit priority 5",	length=2,  setbycreate=true},
	{attname="Interwork TP pointer for P-bit priority 6",	length=2,  setbycreate=true},
	{attname="Interwork TP pointer for P-bit priority 7",	length=2,  setbycreate=true},
	{attname="Unmarked frame option",			length=1,  setbycreate=true},
	{attname="DSCP to P-bit mapping",			length=24, setbycreate=false},
	{attname="Default P-bit assumption",			length=1,  setbycreate=true},
	{attname="TP Type",					length=1,  setbycreate=true}},

[131] = { me_class_name = "OLT-G",
	{attname="OLT vendor id",		length=4,  setbycreate=false},
	{attname="Equipment id",		length=20,  setbycreate=false},
	{attname="OLT version",			length=14,  setbycreate=false},
	{attname="Time of day information",	length=14,  setbycreate=false}},
				
[133] = { me_class_name = "ONT Power Shedding",
	{ attname="Restore power timer reset interval", length=2, setbycreate=false },
	{ attname="Data class shedding interval", length=2, setbycreate=false },
	{ attname="Voice class shedding interval", length=2, setbycreate=false },
	{ attname="Video overlay class shedding interval", length=2, setbycreate=false },
	{ attname="Video return class shedding interval", length=2, setbycreate=false },
	{ attname="DSL class shedding interval", length=2, setbycreate=false },
	{ attname="ATM class shedding interval", length=2, setbycreate=false },
	{ attname="CES class shedding interval", length=2, setbycreate=false },
	{ attname="Frame class shedding interval", length=2, setbycreate=false },
	{ attname="SONET class shedding interval", length=2, setbycreate=false },
	{ attname="Shedding status", length=2, setbycreate=false }},

[134] = { me_class_name = "IP host config data",
	{ attname="IP options", length=1, setbycreate=false },
	{ attname="MAC address", length=6, setbycreate=false, field_type="mac" },
	{ attname="Onu identifier", length=25, setbycreate=false },
	{ attname="IP address", length=4, setbycreate=false, field_type="ipv4" },
	{ attname="Mask", length=4, setbycreate=false,field_type="ipv4" },
	{ attname="Gateway", length=4, setbycreate=false, field_type="ipv4" },
	{ attname="Primary DNS", length=4, setbycreate=false, field_type="ipv4" },
	{ attname="Secondary DNS", length=4, setbycreate=false, field_type="ipv4" },
	{ attname="Current address", length=4, setbycreate=false,field_type="ipv4" },
	{ attname="Current mask", length=4, setbycreate=false, field_type="ipv4" },
	{ attname="Current gateway", length=4, setbycreate=false, field_type="ipv4" },
	{ attname="Current primary DNS", length=4, setbycreate=false, field_type="ipv4" },
	{ attname="Current secondary DNS", length=4, setbycreate=false, field_type="ipv4" },
	{ attname="Domain name", length=25, setbycreate=false, field_type="host" },
	{ attname="Host name", length=25, setbycreate=false },
	{ attname="Relay agent options", length=2, setbycreate=false }},
	
[135] = { me_class_name = "IP host performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="ICMP errors", length=4, setbycreate=false },
	{ attname="DNS errors", length=4, setbycreate=false },
	{ attname="DHCP timeouts", length=2, setbycreate=false },
	{ attname="IP address conflict", length=2, setbycreate=false },
	{ attname="Out of memory", length=2, setbycreate=false },
	{ attname="Internal error", length=2, setbycreate=false }},
	
[136] = { me_class_name = "TCP/UDP config data",
	{ attname="Port id", length=2, setbycreate=true },
	{ attname="Protocol", length=1, setbycreate=true },
	{ attname="TOS/diffserv field", length=1, setbycreate=true },
	{ attname="IP host pointer", length=2, setbycreate=true }},
	
[137] = { me_class_name = "Network address",
	{ attname="Security pointer", length=2, setbycreate=true },
	{ attname="Address pointer", length=2, setbycreate=true }},

[138] = { me_class_name = "VoIP config data",
	{ attname="Available signalling protocols", length=1, setbycreate=false },
	{ attname="Signalling protocol used", length=1, setbycreate=false },
	{ attname="Available VoIP configuration methods", length=4, setbycreate=false },
	{ attname="VoIP configuration method used", length=1, setbycreate=false },
	{ attname="VoIP configuration address pointer", length=2, setbycreate=false },
	{ attname="VoIP configuration state", length=1, setbycreate=false },
	{ attname="Retrieve profile", length=1, setbycreate=false },
	{ attname="Profile version", length=25, setbycreate=false }},

[139] = { me_class_name = "VoIP voice CTP",
	{ attname="User protocol pointer", length=2, setbycreate=true },
	{ attname="PPTP pointer", length=2, setbycreate=true },
	{ attname="VOIP media profile pointer", length=2, setbycreate=true },
	{ attname="Signalling code", length=1, setbycreate=true }},

[140] = { me_class_name = "Call control performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="Call setup failures", length=4, setbycreate=false },
	{ attname="Call setup timer", length=4, setbycreate=false },
	{ attname="Call terminate failures", length=4, setbycreate=false },
	{ attname="Analog port releases", length=4, setbycreate=false },
	{ attname="Analog port off-hook timer", length=4, setbycreate=false }},

[141] = { me_class_name = "VoIP line status",
	{ attname="Voip codec used", length=2, setbycreate=false },
	{ attname="Voip voice server status", length=1, setbycreate=false },
	{ attname="Voip port session type", length=1, setbycreate=false },
	{ attname="Voip call 1 packet period", length=2, setbycreate=false },
	{ attname="Voip call 2 packet period", length=2, setbycreate=false },
	{ attname="Voip call 1 dest addr", length=25, setbycreate=false },
	{ attname="Voip call 2 dest addr", length=25, setbycreate=false },
	{ attname="Voip line state", length=1, setbycreate=false },
	{ attname="Emergency call status", length=1, setbycreate=false }},
	
[142] = { me_class_name = "VoIP media profile",
	{ attname="Fax mode", length=1, setbycreate=true },
	{ attname="Voice service profile pointer", length=2, setbycreate=true },
	{ attname="Codec selection (1st order)", length=1, setbycreate=true },
	{ attname="Packet period selection (1st order)", length=1, setbycreate=true },
	{ attname="Silence suppression (1st order)", length=1, setbycreate=true },
	{ attname="Codec selection (2nd order)", length=1, setbycreate=true },
	{ attname="Packet period selection (2nd order)", length=1, setbycreate=true },
	{ attname="Silence suppression (2nd order)", length=1, setbycreate=true },
	{ attname="Codec selection (3rd order)", length=1, setbycreate=true },
	{ attname="Packet period selection (3rd order)", length=1, setbycreate=true },
	{ attname="Silence suppression (3rd order)", length=1, setbycreate=true },
	{ attname="Codec selection (4th order)", length=1, setbycreate=true },
	{ attname="Packet period selection (4th order)", length=1, setbycreate=true },
	{ attname="Silence suppression (4th order)", length=1, setbycreate=true },
	{ attname="OOB DTMF", length=1, setbycreate=true },
	{ attname="RTP profile pointer", length=2, setbycreate=true }},

[143] = { me_class_name = "RTP profile data",
	{ attname="Local port min", length=2, setbycreate=true },
	{ attname="Local port max", length=2, setbycreate=true },
	{ attname="DSCP mark", length=1, setbycreate=true },
	{ attname="Piggyback events", length=1, setbycreate=true },
	{ attname="Tone events", length=1, setbycreate=true },
	{ attname="DTMF events", length=1, setbycreate=true },
	{ attname="CAS events", length=1, setbycreate=true }},

[144] = { me_class_name = "RTP performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="RTP errors", length=4, setbycreate=false },
	{ attname="Packet loss", length=4, setbycreate=false },
	{ attname="Maximum jitter", length=4, setbycreate=false },
	{ attname="Maximum time between RTCP packets", length=4, setbycreate=false },
	{ attname="Buffer underflows", length=4, setbycreate=false },
	{ attname="Buffer overflows", length=4, setbycreate=false }},

[145] = { me_class_name = "Network dial plan table",
	{ attname="Dial plan number", length=2, setbycreate=false },
	{ attname="Dial plan table max size", length=2, setbycreate=true },
	{ attname="Critical dial timeout", length=2, setbycreate=true },
	{ attname="Partial dial timeout", length=2, setbycreate=true },
	{ attname="Dial plan format", length=1, setbycreate=true },
	{ attname="Dial plan table", length=30, setbycreate=false }},

[146] = { me_class_name = "VoIP application service profile",
	{ attname="CID features", length=1, setbycreate=true },
	{ attname="Call waiting features", length=1, setbycreate=true },
	{ attname="Call progress or transfer features", length=2, setbycreate=true },
	{ attname="Call presentation features", length=2, setbycreate=true },
	{ attname="Direct connect feature", length=1, setbycreate=true },
	{ attname="Direct connect URI pointer", length=2, setbycreate=true },
	{ attname="Bridged line agent URI pointer", length=2, setbycreate=true },
	{ attname="Conference factory URI pointer", length=2, setbycreate=true }},

[147] = { me_class_name = "VoIP feature access codes",
	{ attname="Cancel call waiting", length=5, setbycreate=false },
	{ attname="Call hold", length=5, setbycreate=false },
	{ attname="Call park", length=5, setbycreate=false },
	{ attname="Caller ID activate", length=5, setbycreate=false },
	{ attname="Caller ID deactivate", length=5, setbycreate=false },
	{ attname="Do not disturb activation", length=5, setbycreate=false },
	{ attname="Do not disturb deactivation", length=5, setbycreate=false },
	{ attname="Do not disturb PIN change", length=5, setbycreate=false },
	{ attname="Emergency service number", length=5, setbycreate=false },
	{ attname="Intercom service", length=5, setbycreate=false },
	{ attname="Unattended/blind call transfer", length=5, setbycreate=false },
	{ attname="Attended call transfer", length=5, setbycreate=false }},

[148] = { me_class_name = "Authentication security method",
	{ attname="Validation scheme", length=1, setbycreate=false },
	{ attname="Username 1", length=25, setbycreate=false },
	{ attname="Password", length=25, setbycreate=false },
	{ attname="Realm", length=25, setbycreate=false },
	{ attname="Username 2", length=25, setbycreate=false }},

[149] = { me_class_name = "SIP config portal",
	{ attname="Configuration text table", length=1, setbycreate=false }},

[150] = { me_class_name = "SIP agent config data",
	{ attname="Proxy server address pointer", length=2, setbycreate=true },
	{ attname="Outbound proxy address pointer", length=2, setbycreate=true },
	{ attname="Primary SIP DNS", length=4, setbycreate=true },
	{ attname="Secondary SIP DNS", length=4, setbycreate=true },
	{ attname="TCP/UDP pointer", length=2, setbycreate=false },
	{ attname="SIP reg exp time", length=4, setbycreate=false },
	{ attname="SIP rereg head start time", length=4, setbycreate=false },
	{ attname="Host part URI", length=2, setbycreate=true },
	{ attname="SIP status", length=1, setbycreate=false },
	{ attname="SIP registrar", length=2, setbycreate=true },
	{ attname="Softswitch", length=4, setbycreate=true },
	{ attname="SIP response table", length=5, setbycreate=false },
	{ attname="SIP option transmit control", length=1, setbycreate=true },
	{ attname="SIP URI format", length=1, setbycreate=true },
	{ attname="Redundant SIP agent pointer", length=2, setbycreate=true }},

[151] = { me_class_name = "SIP agent performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="Transactions", length=4, setbycreate=false },
	{ attname="Rx invite reqs", length=4, setbycreate=false },
	{ attname="Rx invite retrans", length=4, setbycreate=false },
	{ attname="Rx noninvite reqs", length=4, setbycreate=false },
	{ attname="Rx noninvite retrans", length=4, setbycreate=false },
	{ attname="Rx response", length=4, setbycreate=false },
	{ attname="Rx response retransmissions", length=4, setbycreate=false },
	{ attname="Tx invite reqs", length=4, setbycreate=false },
	{ attname="Tx invite retrans", length=4, setbycreate=false },
	{ attname="Tx noninvite reqs", length=4, setbycreate=false },
	{ attname="Tx noninvite retrans", length=4, setbycreate=false },
	{ attname="Tx response", length=4, setbycreate=false },
	{ attname="Tx response retransmissions", length=4, setbycreate=false }},

[152] = { me_class_name = "SIP call initiation performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="Failed to connect counter", length=4, setbycreate=false },
	{ attname="Failed to validate counter", length=4, setbycreate=false },
	{ attname="Timeout counter", length=4, setbycreate=false },
	{ attname="Failure received counter", length=4, setbycreate=false },
	{ attname="Failed to authenticate counter", length=4, setbycreate=false }},

[153] = { me_class_name = "SIP user data",
	{ attname="SIP agent pointer", length=2, setbycreate=true },
	{ attname="User part AOR", length=2, setbycreate=true },
	{ attname="SIP display name", length=25, setbycreate=false },
	{ attname="Username/password", length=2, setbycreate=true },
	{ attname="Voicemail server SIP URI", length=2, setbycreate=true },
	{ attname="Voicemail subscription expiration time", length=4, setbycreate=true },
	{ attname="Network dial plan pointer", length=2, setbycreate=true },
	{ attname="Application services profile pointer", length=2, setbycreate=true },
	{ attname="Feature code pointer", length=2, setbycreate=true },
	{ attname="PPTP pointer", length=2, setbycreate=true },
	{ attname="Release timer", length=1, setbycreate=false },
	{ attname="ROH timer", length=1, setbycreate=false }},

[154] = { me_class_name = "MGC config portal",
	{ attname="Configuration text table", length=1, setbycreate=false }},

[155] = { me_class_name = "MGC config data",
	{ attname="Primary MGC", length=2, setbycreate=true },
	{ attname="Secondary MGC", length=2, setbycreate=true },
	{ attname="TCP/UDP pointer", length=2, setbycreate=true },
	{ attname="Version", length=1, setbycreate=true },
	{ attname="Message format", length=2, setbycreate=true },
	{ attname="Maximum retry time", length=2, setbycreate=false },
	{ attname="Maximum retry attempts", length=2, setbycreate=true },
	{ attname="Service change delay", length=2, setbycreate=false },
	{ attname="Termination ID base", length=25, setbycreate=false },
	{ attname="Softswitch", length=4, setbycreate=true },
	{ attname="Message ID pointer", length=2, setbycreate=true }},

[156] = { me_class_name = "MGC performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="Received messages", length=4, setbycreate=false },
	{ attname="Received octets", length=4, setbycreate=false },
	{ attname="Sent messages", length=4, setbycreate=false },
	{ attname="Sent octets", length=4, setbycreate=false },
	{ attname="Protocol errors", length=4, setbycreate=false },
	{ attname="Transport losses", length=4, setbycreate=false },
	{ attname="Last detected event", length=1, setbycreate=false },
	{ attname="Last detected event time", length=4, setbycreate=false },
	{ attname="Last detected reset time", length=4, setbycreate=false }},

[157] = { me_class_name = "Large string",
	{ attname="Number of parts", length=1, setbycreate=false },
	{ attname="Part 1, Part 2, Part 3, Part 4, Part 5, Part 6, Part 7, Part 8, Part 9, Part 10, Part 11, Part 12, Part 13, Part 14, Part 15", length=375, setbycreate=false }},

[158] = { me_class_name = "ONT remote debug",
	{ attname="Command format", length=1, setbycreate=false },
	{ attname="Command", length=25, setbycreate=false },
	{ attname="Reply table", length=4, setbycreate=false }},

[159] = { me_class_name = "Equipment protection profile",
	{ attname="Protect slot 1,protect slot 2", length=2, setbycreate=true },
	{ attname="working slot 1,working slot 2,working slot 3,working slot 4,working slot 5,working slot 6,working slot 7,working slot 8", length=8, setbycreate=true },
	{ attname="Protect status 1,protect status 2", length=2, setbycreate=false },
	{ attname="Revertive ind", length=1, setbycreate=true },
	{ attname="Wait to restore time", length=1, setbycreate=true }},

[160] = { me_class_name = "Equipment extension package",
	{ attname="Environmental sense", length=2, setbycreate=false },
	{ attname="Contact closure output", length=2, setbycreate=false }},

[171] = { me_class_name = "Extended VLAN tagging operation configuration data",
	{ attname="Association type", length=1, setbycreate=true },
	{ attname="Received frame VLAN tagging operation table max size", length=2, setbycreate=false },
	{ attname="Input TPID", length=2, setbycreate=false },
	{ attname="Output TPID", length=2, setbycreate=false },	
	{ attname="Downstream mode", length=1, setbycreate=false },
	{ attname="Received frame VLAN tagging operation table", length=16, setbycreate=false, callback=dissect_evto_table_rule },
	{ attname="Associated ME pointer", length=2, setbycreate=true },
	{ attname="DSCP to P-bit mapping", length=24, setbycreate=false },
	{ attname="Enhanced mode", length=1, setbycreate=true },
	{ attname="Enhanced received frame classification and processing table", length=28, setbycreate=false }},
	
[256] = { me_class_name = "ONU-G",
	{ attname="Vendor Id", length=4, setbycreate=false },
	{ attname="Version", length=14, setbycreate=false },
	{ attname="Serial Nr", length=8, setbycreate=false },
	{ attname="Traffic management option", length=1, setbycreate=false },
	{ attname="VP/VC cross connection function option - Deprecated", length=1, setbycreate=false },
	{ attname="Battery backup", length=1, setbycreate=false },
	{ attname="Administrative State", length=1, setbycreate=false },
	{ attname="Operational State", length=1, setbycreate=false },
	{ attname="ONU survival time", length=1, setbycreate=false },
	{ attname="Logical ONU ID", length=24, setbycreate=false },
	{ attname="Logical password", length=12, setbycreate=false },
	{ attname="Credentials status", length=1, setbycreate=false },
	{ attname="Extended TC-layer options", length=2, setbycreate=false }},

[257] = { me_class_name = "ONU2-G",
	{ attname="Equipment id", length=20, setbycreate=false },
	{ attname="OMCC version", length=1, setbycreate=false, callback=me257_omcc_ver },
	{ attname="Vendor product code", length=2, setbycreate=false },
	{ attname="Security capability", length=1, setbycreate=false, callback=me257_security_cap },
	{ attname="Security mode", length=1, setbycreate=false, callback=me257_security_mode },
	{ attname="Total priority queue number", length=2, setbycreate=false },
	{ attname="Total traffic scheduler number", length=1, setbycreate=false },
	{ attname="Mode (Deprecated)", length=1, setbycreate=false },
	{ attname="Total GEM port-ID number", length=2, setbycreate=false },
	{ attname="SysUp Time", length=4, setbycreate=false },
	{ attname="Connectivity capability", length=2, setbycreate=false, callback=me257_connectivity_cap },
	{ attname="Current connectivity mode", length=1, setbycreate=false, callback=me257_connectivity_mode },
	{ attname="Quality of service (QoS) configuration flexibility", length=2, setbycreate=false, callback=me257_qos_flexibility },
	{ attname="Priority queue scale factor", length=2, setbycreate=false }},

[262] = { me_class_name = "T-CONT",
	{ attname="Alloc-id", length=2, setbycreate=false },
	{ attname="Mode indicator - Deprecated", length=1, setbycreate=false },
	{ attname="Policy", length=1, setbycreate=false }},

[263] = { me_class_name = "ANI-G",
	{ attname="SR indication", length=1, setbycreate=false },
	{ attname="Total T-CONT number", length=2, setbycreate=false },
	{ attname="GEM block length", length=2, setbycreate=false },
	{ attname="Piggyback DBA reporting", length=1, setbycreate=false },
	{ attname="Whole ONT DBA reporting", length=1, setbycreate=false },
	{ attname="SF threshold", length=1, setbycreate=false },
	{ attname="SD threshold", length=1, setbycreate=false },
	{ attname="ARC", length=1, setbycreate=false },
	{ attname="ARC interval", length=1, setbycreate=false },
	{ attname="Optical signal level", length=2, setbycreate=false },
	{ attname="Lower optical threshold", length=1, setbycreate=false },
	{ attname="Upper optical threshold", length=1, setbycreate=false },
	{ attname="ONT response time", length=2, setbycreate=false },
	{ attname="Transmit optical level", length=2, setbycreate=false },
	{ attname="Lower transmit power threshold", length=1, setbycreate=false },
	{ attname="Upper transmit power threshold", length=1, setbycreate=false }},

[264] = { me_class_name = "UNI-G",
	{ attname="Config option status", length=2, setbycreate=false },
	{ attname="Administrative state", length=1, setbycreate=false }},
	
[266] = { me_class_name = "GEM Interworking Termination Point",
	{ attname="GEM port network CTP connectivity pointer", length=2, setbycreate=true },
	{ attname="Interworking option", length=1, setbycreate=true },
	{ attname="Service profile pointer", length=2, setbycreate=true },
	{ attname="Interworking termination point pointer", length=2, setbycreate=true },
	{ attname="PPTP counter", length=1, setbycreate=false },
	{ attname="Operational state", length=1, setbycreate=false },
	{ attname="GAL profile pointer", length=2, setbycreate=true },
	{ attname="GAL loopback configuration", length=1, setbycreate=false }},

[267] = { me_class_name = "GEM Port PM History Data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="Lost packets", length=4, setbycreate=false },
	{ attname="Misinserted packets", length=4, setbycreate=false },
	{ attname="Received packets", length=5, setbycreate=false },
	{ attname="Received blocks", length=5, setbycreate=false },
	{ attname="Transmitted blocks", length=5, setbycreate=false },
	{ attname="Impaired blocks", length=4, setbycreate=false }},

[268] = { me_class_name = "GEM Port Network CTP",
	{ attname="Port ID", length=2, setbycreate=true },
	{ attname="T-CONT pointer", length=2, setbycreate=true },
	{ attname="Direction", length=1, setbycreate=true },
	{ attname="Traffic management pointer for upstream", length=2, setbycreate=true },
	{ attname="Traffic descriptor profile pointer upstream", length=2, setbycreate=true },
	{ attname="UNI counter", length=1, setbycreate=false },
	{ attname="Priority queue pointer for downstream", length=2, setbycreate=true },
	{ attname="Encryption state", length=1, setbycreate=false },
	{ attname="Traffic descriptor profile pointer for downstream", length=2, setbycreate=true },
	{ attname="Encryption key ring", length=1, setbycreate=true }}
	,
	
[271] = { me_class_name = "GAL TDM profile",
	{ attname="GEM frame loss integration period", length=2, setbycreate=true }},

[272] = { me_class_name = "GAL Ethernet profile",
	{ attname="Maximum GEM payload size", length=2, setbycreate=true }},

[273] = { me_class_name = "Threshold Data 1",
	{attname="Threshold value 1",	length=4,  setbycreate=true},
	{attname="Threshold value 2",	length=4,  setbycreate=true},
	{attname="Threshold value 3",	length=4,  setbycreate=true},
	{attname="Threshold value 4",	length=4,  setbycreate=true},
	{attname="Threshold value 5",	length=4,  setbycreate=true},
	{attname="Threshold value 6",	length=4,  setbycreate=true},
	{attname="Threshold value 7",	length=4,  setbycreate=true}},

[274] = { me_class_name = "Threshold Data 2",
	{attname="Threshold value 8",	length=4,  setbycreate=true},
	{attname="Threshold value 9",	length=4,  setbycreate=true},
	{attname="Threshold value 10",	length=4,  setbycreate=true},
	{attname="Threshold value 11",	length=4,  setbycreate=true},
	{attname="Threshold value 12",	length=4,  setbycreate=true},
	{attname="Threshold value 13",	length=4,  setbycreate=true},
	{attname="Threshold value 14",	length=4,  setbycreate=true}},

[275] = { me_class_name = "GAL TDM PM History Data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="GEM frame loss", length=4, setbycreate=false },
	{ attname="Buffer underflows", length=4, setbycreate=false },
	{ attname="Buffer overflows", length=4, setbycreate=false }},

[276] = { me_class_name = "GAL Ethernet PM History Data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="Discarded frames", length=4, setbycreate=false }},

[277] = { me_class_name = "Priority Queue",
	{attname="Queue Configuration Option",		length=1,  setbycreate=false},
	{attname="Maximum Queue Size",			length=2,  setbycreate=false},
	{attname="Allocated Queue Size",		length=2,  setbycreate=false},
	{attname="Discard-block Counter Reset Interval",length=2,  setbycreate=false},
	{attname="Threshold Value For Discarded Blocks Due To Buffer Overflow",	length=2,  setbycreate=false},
	{attname="Related Port",			length=4,  setbycreate=false},
	{attname="Traffic Scheduler-G Pointer",		length=2,  setbycreate=false},
	{attname="Weight",				length=1,  setbycreate=false},
	{attname="Back Pressure Operation",		length=2,  setbycreate=false},
	{attname="Back Pressure Time",			length=4,  setbycreate=false},
	{attname="Back Pressure Occur Queue Threshold",	length=2,  setbycreate=false},
	{attname="Back Pressure Clear Queue Threshold",	length=2,  setbycreate=false},
	{attname="Packet drop queue thresholds",	length=8,  setbycreate=false},
	{attname="Packet drop max_p",			length=2,  setbycreate=false},
	{attname="Queue drop w_q",			length=1,  setbycreate=false},
	{attname="Drop precedence colour marking",	length=1,  setbycreate=false}},
		
[278] = { me_class_name = "Traffic Scheduler",
	{ attname="TCONT pointer", length=2, setbycreate=false },
	{ attname="Traffic sheduler pointer", length=2, setbycreate=false },
	{ attname="Policy", length=1, setbycreate=false },
	{ attname="Priority/weight", length=1, setbycreate=false }},
	
[279] = { me_class_name = "Protection data",
	{ attname="Working ANI-G pointer", length=2, setbycreate=false },
	{ attname="Protection ANI-G pointer", length=2, setbycreate=false },
	{ attname="Protection type", length=2, setbycreate=false },
	{ attname="Revertive ind", length=1, setbycreate=false },
	{ attname="Wait to restore time", length=1, setbycreate=false },
	{ attname="Switching guard time", length=2, setbycreate=false }},

[280] = { me_class_name = "Traffic descriptor",
	{ attname="CIR", length=4, setbycreate=true },
	{ attname="PIR", length=4, setbycreate=true },
	{ attname="CBS", length=4, setbycreate=true },
	{ attname="PBS", length=4, setbycreate=true },
	{ attname="Colour mode", length=1, setbycreate=true },
	{ attname="Ingress colour marking", length=1, setbycreate=true },
	{ attname="Egress colour marking", length=1, setbycreate=true },
	{ attname="Meter type", length=1, setbycreate=true }},

[281] = { me_class_name = "Multicast GEM interworking termination point",
	{ attname="GEM port network CTP connectivity pointer", length=2, setbycreate=true },
	{ attname="Interworking option", length=1, setbycreate=true },
	{ attname="Service profile pointer", length=2, setbycreate=true },
	{ attname="Interworking termination point pointer - Not used 1", length=2, setbycreate=true },
	{ attname="PPTP counter", length=1, setbycreate=false },
	{ attname="Operational state", length=1, setbycreate=false },
	{ attname="GAL profile pointer", length=2, setbycreate=true },
	{ attname="GAL loopback configuration - Not used 2", length=1, setbycreate=true },
	{ attname="IPv4 Multicast address table", length=12, setbycreate=false },
	{ attname="IPv6 Multicast address table", length=24, setbycreate=false }},

[287] = { me_class_name = "OMCI",
	{ attname="ME Type Table", length=2, setbycreate=false, table=true, tablesize=200, tablecontents="" },
	{ attname="Message Type Table", length=1, setbycreate=false }},

[288] = { me_class_name = "Managed entity",
	{ attname="Name", length=25, setbycreate=false },
	{ attname="Attributes table", length=2, setbycreate=false },
	{ attname="Access", length=1, setbycreate=false },
	{ attname="Alarms table", length=1, setbycreate=false },
	{ attname="AVCs table", length=1, setbycreate=false },
	{ attname="Actions", length=4, setbycreate=false },
	{ attname="Instances table", length=2, setbycreate=false },
	{ attname="Support", length=1, setbycreate=false }},

[289] = { me_class_name = "Attribute",
	{ attname="Name", length=25, setbycreate=false },
	{ attname="Size", length=2, setbycreate=false },
	{ attname="Access", length=1, setbycreate=false },
	{ attname="Format", length=1, setbycreate=false },
	{ attname="Lower limit", length=4, setbycreate=false },
	{ attname="Upper limit", length=4, setbycreate=false },
	{ attname="Bit field", length=4, setbycreate=false },
	{ attname="Code points table", length=2, setbycreate=false },
	{ attname="Support", length=1, setbycreate=false }},

[290] = { me_class_name = "Dot1X Port Extension Package",
	{ attname="Dot1x Enable", length=1, setbycreate=false },
	{ attname="Action Register", length=1, setbycreate=false },
	{ attname="Authenticator PAE State", length=1, setbycreate=false },
	{ attname="Backend Authentication State", length=1, setbycreate=false },
	{ attname="Admin Controlled Directions", length=1, setbycreate=false },
	{ attname="Operational Controlled Directions", length=1, setbycreate=false },
	{ attname="Authenticator Controlled Port Status", length=1, setbycreate=false },
	{ attname="Quiet Period", length=2, setbycreate=false },
	{ attname="Server Timeout Period", length=2, setbycreate=false },
	{ attname="Reauthentication Period", length=2, setbycreate=false },
	{ attname="Reauthentication Enabled", length=1, setbycreate=false },
	{ attname="Key transmission Enabled", length=1, setbycreate=false }},
	
[291] = { me_class_name = "Dot1X configuration profile",
	{ attname="Circuit ID prefix", length=2, setbycreate=false },
	{ attname="Fallback policy", length=1, setbycreate=false },
	{ attname="Auth server 1", length=2, setbycreate=false },
	{ attname="Shared secret auth1", length=25, setbycreate=false },
	{ attname="Auth server 2", length=2, setbycreate=false },
	{ attname="Shared secret auth2", length=25, setbycreate=false },
	{ attname="Auth server 3", length=2, setbycreate=false },
	{ attname="Shared secret auth3", length=25, setbycreate=false },
	{ attname="OLT proxy address", length=4, setbycreate=false }},

[292] = { me_class_name = "Dot1X performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="EAPOL frames received", length=4, setbycreate=false },
	{ attname="EAPOL frames transmitted", length=4, setbycreate=false },
	{ attname="EAPOL start frames received", length=4, setbycreate=false },
	{ attname="EAPOL logoff frames received", length=4, setbycreate=false },
	{ attname="Invalid EAPOL frames received", length=4, setbycreate=false },
	{ attname="EAP resp/id frames received", length=4, setbycreate=false },
	{ attname="EAP response frames received", length=4, setbycreate=false },
	{ attname="EAP initial request frames transmitted", length=4, setbycreate=false },
	{ attname="EAP request frames transmitted", length=4, setbycreate=false },
	{ attname="EAP length error frames received", length=4, setbycreate=false },
	{ attname="EAP success frames generated autonomously", length=4, setbycreate=false },
	{ attname="EAP failure frames generated autonomously", length=4, setbycreate=false }},

[293] = { me_class_name = "Radius performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="Access-request packets transmitted", length=4, setbycreate=false },
	{ attname="Access-request retransmission count", length=4, setbycreate=false },
	{ attname="Access-challenge packets received", length=4, setbycreate=false },
	{ attname="Access-accept packets received", length=4, setbycreate=false },
	{ attname="Access-reject packets received", length=4, setbycreate=false },
	{ attname="Invalid radius packets received", length=4, setbycreate=false }},

[296] = { me_class_name = "Ethernet PM History Data 3",
	{ attname="Interval End Time", length=1, setbycreate=false },
	{ attname="Threshold Data 1/2 Id", length=2, setbycreate=true },
	{ attname="Drop events", length=4, setbycreate=false },
	{ attname="Octets", length=4, setbycreate=false },
	{ attname="Packets", length=4, setbycreate=false },
	{ attname="Broadcast Packets", length=4, setbycreate=false },
	{ attname="Multicast Packets", length=4, setbycreate=false },
	{ attname="Undersize Packets", length=4, setbycreate=false },	
	{ attname="Fragments", length=4, setbycreate=false },	
	{ attname="Jabbers", length=4, setbycreate=false },	
	{ attname="Packets 64 Octets", length=4, setbycreate=false },
	{ attname="Packets 65 to 127 Octets", length=4, setbycreate=false },
	{ attname="Packets 128 to 255 Octets", length=4, setbycreate=false },
	{ attname="Packets 256 to 511 Octets", length=4, setbycreate=false },
	{ attname="Packets 512 to 1023 Octets", length=4, setbycreate=false },
	{ attname="Packets 1024 to 1518 Octets", length=4, setbycreate=false }},
	
[297] = { me_class_name = "Port mapping package-G",
	{ attname="Max ports", length=1, setbycreate=false },
	{ attname="Port list 1", length=16, setbycreate=false },
	{ attname="Port list 2", length=16, setbycreate=false },
	{ attname="Port list 3", length=16, setbycreate=false },
	{ attname="Port list 4", length=16, setbycreate=false },
	{ attname="Port list 5", length=16, setbycreate=false },
	{ attname="Port list 6", length=16, setbycreate=false },
	{ attname="Port list 7", length=16, setbycreate=false },
	{ attname="Port list 8", length=16, setbycreate=false }},

[298] = { me_class_name = "Dot1 rate limiter",
	{ attname="Parent ME pointer", length=2, setbycreate=true },
	{ attname="TP type", length=1, setbycreate=true },
	{ attname="Upstream unicast flood rate pointer", length=2, setbycreate=true },
	{ attname="Upstream broadcast rate pointer", length=2, setbycreate=true },
	{ attname="Upstream multicast payload rate pointer", length=2, setbycreate=true }},

[299] = { me_class_name = "Dot1ag maintenance domain",
	{ attname="MD level", length=1, setbycreate=true },
	{ attname="MD name format", length=1, setbycreate=true },
	{ attname="MD name 1, MD name 2", length=50, setbycreate=false },
	{ attname="MHF creation", length=1, setbycreate=true },
	{ attname="Sender ID permission", length=1, setbycreate=true }},

[300] = { me_class_name = "Dot1ag maintenance association",
	{ attname="MD pointer", length=2, setbycreate=true },
	{ attname="Short MA name format", length=1, setbycreate=true },
	{ attname="Short MA name 1, Short MA name 2", length=50, setbycreate=false },
	{ attname="CCM interval", length=1, setbycreate=true },
	{ attname="Associated VLANs", length=24, setbycreate=false },
	{ attname="MHF creation", length=1, setbycreate=true },
	{ attname="Sender ID permission", length=1, setbycreate=true }},
	
[301] = { me_class_name = "Dot1ag default MD level",
	{ attname="Layer 2 type", length=1, setbycreate=false },
	{ attname="Catchall level", length=1, setbycreate=false },
	{ attname="Catchall MHF creation", length=1, setbycreate=false },
	{ attname="Catchall sender ID permission", length=1, setbycreate=false },
	{ attname="Default MD level table", length=29, setbycreate=false }},
	
[302] = { me_class_name = "Dot1ag MEP",
	{ attname="Layer 2 entity pointer", length=2, setbycreate=true },
	{ attname="Layer 2 type", length=1, setbycreate=true },
	{ attname="MA pointer", length=2, setbycreate=true },
	{ attname="MEP ID", length=2, setbycreate=true },
	{ attname="MEP control", length=1, setbycreate=true },
	{ attname="Primary VLAN", length=2, setbycreate=true },
	{ attname="Administrative state", length=1, setbycreate=false },
	{ attname="CCM and LTM priority", length=1, setbycreate=true },
	{ attname="Egress identifier", length=8, setbycreate=true },
	{ attname="Peer MEP IDs", length=24, setbycreate=false },
	{ attname="ETH AIS control", length=1, setbycreate=true },
	{ attname="Fault alarm threshold", length=1, setbycreate=true },
	{ attname="Alarm declaration soak time", length=2, setbycreate=false },
	{ attname="Alarm clear soak time", length=2, setbycreate=false }},

[303] = { me_class_name = "Dot1ag MEP status",
	{ attname="MEP MAC address", length=6, setbycreate=false },
	{ attname="Fault notification generator state", length=1, setbycreate=false },
	{ attname="Highest priority defect observed", length=1, setbycreate=false },
	{ attname="Current defects", length=1, setbycreate=false },
	{ attname="Last received errored CCM table", length=128, setbycreate=false },
	{ attname="Last received xcon CCM table", length=128, setbycreate=false },
	{ attname="Out of sequence CCMs count", length=4, setbycreate=false },
	{ attname="CCMs transmitted count", length=4, setbycreate=false },
	{ attname="Unexpected LTRs count", length=4, setbycreate=false },
	{ attname="LBRs transmitted count", length=4, setbycreate=false },
	{ attname="Next loopback transaction identifier", length=4, setbycreate=false },
	{ attname="Next link trace transaction identifier", length=4, setbycreate=false }},

[304] = { me_class_name = "Dot1ag MEP CCM database",
	{ attname="RMEP 1 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 2 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 3 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 4 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 5 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 6 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 7 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 8 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 9 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 10 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 11 database table", length=16, table=true, setbycreate=false },
	{ attname="RMEP 12 database table", length=16, table=true, setbycreate=false }},

[305] = { me_class_name = "Dot1ag CFM stack",
	{ attname="Layer 2 type", length=1, setbycreate=false },
	{ attname="MP status table", length=18, setbycreate=false },
	{ attname="Configuration error list table", length=5, setbycreate=false }},

[306] = { me_class_name = "Dot1ag chassis-management info",
	{ attname="Chassis ID length", length=1, setbycreate=false },
	{ attname="Chassis ID subtype", length=1, setbycreate=false },
	{ attname="Chassis ID part 1, Chassis ID part 2", length=50, setbycreate=false },
	{ attname="Management address domain length", length=1, setbycreate=false },
	{ attname="Management address domain 1, Management address domain 2", length=50, setbycreate=false },
	{ attname="Management address length", length=1, setbycreate=false },
	{ attname="Management address 1, Management address 2", length=50, setbycreate=false }},

[307] = { me_class_name = "Octet string",
	{ attname="Length", length=2, setbycreate=false },
	{ attname="Part 1, Part 2, Part 3, Part 4, Part 5, Part 6, Part 7, Part 8, Part 9, Part 10, Part 11, Part 12, Part 13, Part 14, Part 15", length=375, setbycreate=false }},

[308] = { me_class_name = "General purpose buffer",
	{ attname="Maximum size", length=4, setbycreate=true },
	{ attname="Buffer table", length=1, setbycreate=false }},

[309] = { me_class_name = "Multicast operations profile",
	{ attname="IGMP version", length=1, setbycreate=true },
	{ attname="IGMP function", length=1, setbycreate=true },
	{ attname="Immediate leave", length=1, setbycreate=true },
	{ attname="Upstream IGMP TCI", length=2, setbycreate=true },
	{ attname="Upstream IGMP tag control", length=1, setbycreate=true },
	{ attname="Upstream IGMP rate", length=4, setbycreate=true },
	{ attname="Dynamic access control list table", length=24, setbycreate=false, callback=dissect_dacl_table_rule },
	{ attname="Static access control list table", length=24, setbycreate=false },	
	{ attname="Lost groups list table", length=10, setbycreate=false },		
	{ attname="Robustness", length=1, setbycreate=true },	
	{ attname="Querier IP address", length=4, setbycreate=true },		
	{ attname="Query interval", length=4, setbycreate=true },		
	{ attname="Query max response time", length=4, setbycreate=true },		
	{ attname="Last member query interval", length=4, setbycreate=false },
	{ attname="Unauthorized join request behaviour", length=1, setbycreate=false },
	{ attname="Downstream IGMP and multicast TCI", length=3, setbycreate=true }},

[310] = { me_class_name = "Multicast subscriber config info",
	{ attname="ME type", length=1, setbycreate=true },
	{ attname="Multicast operations profile pointer", length=2, setbycreate=true },
	{ attname="Max simultaneous groups", length=2, setbycreate=true },
	{ attname="Max multicast bandwidth", length=4, setbycreate=true },
	{ attname="Bandwidth enforcement", length=1, setbycreate=true },
	{ attname="Multicast service package table", length=20, setbycreate=false },	
	{ attname="Allowed preview groups table", length=22, setbycreate=false }},	
	
[311] = { me_class_name = "Multicast Subscriber Monitor",
	{ attname="ME type", length=1, setbycreate=true },
	{ attname="Current multicast bandwidth", length=4, setbycreate=false },
	{ attname="Max Join messages counter", length=4, setbycreate=false },
	{ attname="Bandwidth exceeded counter:", length=4, setbycreate=false },
	{ attname="IPv4 active group list table", length=24, setbycreate=false },
	{ attname="IPv6 active group list table", length=58, setbycreate=false }},	

[312] = { me_class_name = "FEC PM History Data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="Corrected bytes", length=4, setbycreate=false },
	{ attname="Corrected code words", length=4, setbycreate=false },
	{ attname="Uncorrectable code words", length=4, setbycreate=false },
	{ attname="Total code words", length=4, setbycreate=false },
	{ attname="FEC seconds", length=2, setbycreate=false }},

[318] = { me_class_name = "File transfer controller",
	{ attname="Supported transfer protocols", length=2, setbycreate=false },
	{ attname="File type", length=2, setbycreate=false },
	{ attname="File instance", length=2, setbycreate=false },
	{ attname="Local file name pointer", length=2, setbycreate=false },
	{ attname="Network address pointer", length=2, setbycreate=false },
	{ attname="File transfer trigger", length=1, setbycreate=false },
	{ attname="File transfer status", length=1, setbycreate=false },
	{ attname="GEM IWTP pointer", length=2, setbycreate=false },
	{ attname="VLAN", length=2, setbycreate=false },
	{ attname="File size", length=2, setbycreate=false },
	{ attname="Directory listing table", length=1, setbycreate=false }},

[321] = { me_class_name = "Ethernet Frame PM History Data DS",
	{ attname="Interval End Time", length=1, setbycreate=false },
	{ attname="Threshold Data 1/2 Id", length=2, setbycreate=true },
	{ attname="Drop events", length=4, setbycreate=false },
	{ attname="Octets", length=4, setbycreate=false },
	{ attname="Packets", length=4, setbycreate=false },
	{ attname="Broadcast Packets", length=4, setbycreate=false },
	{ attname="Multicast Packets", length=4, setbycreate=false },
	{ attname="CRC Errored Packets", length=4, setbycreate=false },	
	{ attname="Undersize Packets", length=4, setbycreate=false },	
	{ attname="Oversize Packets", length=4, setbycreate=false },
	{ attname="Packets 64 Octets", length=4, setbycreate=false },
	{ attname="Packets 65 to 127 Octets", length=4, setbycreate=false },
	{ attname="Packets 128 to 255 Octets", length=4, setbycreate=false },
	{ attname="Packets 256 to 511 Octets", length=4, setbycreate=false },
	{ attname="Packets 512 to 1023 Octets", length=4, setbycreate=false },
	{ attname="Packets 1024 to 1518 Octets", length=4, setbycreate=false }},

[322] = { me_class_name = "Ethernet Frame PM History Data US",
	{ attname="Interval End Time", length=1, setbycreate=false },
	{ attname="Threshold Data 1/2 Id", length=2, setbycreate=true },
	{ attname="Drop events", length=4, setbycreate=false },
	{ attname="Octets", length=4, setbycreate=false },
	{ attname="Packets", length=4, setbycreate=false },
	{ attname="Broadcast Packets", length=4, setbycreate=false },
	{ attname="Multicast Packets", length=4, setbycreate=false },
	{ attname="CRC Errored Packets", length=4, setbycreate=false },	
	{ attname="Undersize Packets", length=4, setbycreate=false },	
	{ attname="Oversize Packets", length=4, setbycreate=false },
	{ attname="Packets 64 Octets", length=4, setbycreate=false },
	{ attname="Packets 65 to 127 Octets", length=4, setbycreate=false },
	{ attname="Packets 128 to 255 Octets", length=4, setbycreate=false },
	{ attname="Packets 256 to 511 Octets", length=4, setbycreate=false },
	{ attname="Packets 512 to 1023 Octets", length=4, setbycreate=false },
	{ attname="Packets 1024 to 1518 Octets", length=4, setbycreate=false }},

[425] = { me_class_name = "Ethernet frame extended PM 64 bit",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Control block", length=16, setbycreate=true },
	{ attname="Drop events", length=8, setbycreate=false },
	{ attname="Octets", length=8, setbycreate=false },
	{ attname="Frames", length=8, setbycreate=false },
	{ attname="Broadcast frames", length=8, setbycreate=false },
	{ attname="Multicast frames", length=8, setbycreate=false },
	{ attname="CRC errored frames", length=8, setbycreate=false },
	{ attname="Undersize frames", length=8, setbycreate=false },
	{ attname="Oversize frames", length=8, setbycreate=false },
	{ attname="Frames 64 octets", length=8, setbycreate=false },
	{ attname="Frames 65 to 127 octets", length=8, setbycreate=false },
	{ attname="Frames 128 to 255 octets", length=8, setbycreate=false },
	{ attname="Frames 256 to 511 octets", length=8, setbycreate=false },
	{ attname="Frames 512 to 1023 octets", length=8, setbycreate=false },
	{ attname="Frames 1024 to 1518 octets", length=8, setbycreate=false }},

[426] = { me_class_name = "Threshold data 64 bit",
	{ attname="Threshold value 1", length=8, setbycreate=false },
	{ attname="Threshold value 2", length=8, setbycreate=false },
	{ attname="Threshold value 3", length=8, setbycreate=false },
	{ attname="Threshold value 4", length=8, setbycreate=false },
	{ attname="Threshold value 5", length=8, setbycreate=false },
	{ attname="Threshold value 6", length=8, setbycreate=false },
	{ attname="Threshold value 7", length=8, setbycreate=false },
	{ attname="Threshold value 8", length=8, setbycreate=false },
	{ attname="Threshold value 9", length=8, setbycreate=false },
	{ attname="Threshold value 10", length=8, setbycreate=false },
	{ attname="Threshold value 11", length=8, setbycreate=false },
	{ attname="Threshold value 12", length=8, setbycreate=false },
	{ attname="Threshold value 13", length=8, setbycreate=false },
	{ attname="Threshold value 14", length=8, setbycreate=false }},

[329] = { me_class_name = "Virtual Ethernet interface point",
	{ attname="Administrative state", length=1, setbycreate=false },
	{ attname="Operational state", length=1, setbycreate=false },
	{ attname="Interdomain name", length=25, setbycreate=false },
	{ attname="TCP/UDP pointer", length=2, setbycreate=false },
	{ attname="IANA assigned port", length=2, setbycreate=false }},

[330] = { me_class_name = "Generic status portal",
	{ attname="Status document table", length=1, setbycreate=false },
	{ attname="Configuration document table", length=1, setbycreate=false },
	{ attname="AVC report rate", length=1, setbycreate=true }},
	
[331] = { me_class_name = "ONU-E",
	{ attname="Vendor id", length=4, setbycreate=false },
	{ attname="Version", length=14, setbycreate=false },
	{ attname="Serial number", length=8, setbycreate=false }},

[332] = { me_class_name = "Enhanced security control",
	{ attname="OLT crypto capabilities", length=16, setbycreate=false },
	{ attname="OLT random challenge table", length=17, setbycreate=false },
	{ attname="OLT challenge status", length=1, setbycreate=false },
	{ attname="ONU selected crypto capabilities", length=1, setbycreate=false },
	{ attname="ONU random challenge table", length=16, setbycreate=false },
	{ attname="ONU authentication result table", length=16, setbycreate=false },
	{ attname="OLT authentication result table", length=17, setbycreate=false },
	{ attname="OLT result status", length=1, setbycreate=false },
	{ attname="ONU authentication status", length=1, setbycreate=false },
	{ attname="Master session key name", length=16, setbycreate=false },
	{ attname="Broadcast key table", length=18, setbycreate=false },
	{ attname="Effective key length", length=2, setbycreate=false }},
	
[334] = { me_class_name = "Ethernet frame extended PM",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Control Block", length=16, setbycreate=true },
	{ attname="Drop events", length=4, setbycreate=false },
	{ attname="Octets", length=4, setbycreate=false },
	{ attname="Frames", length=4, setbycreate=false },
	{ attname="Broadcast frames", length=4, setbycreate=false },
	{ attname="Multicast frames", length=4, setbycreate=false },
	{ attname="CRC errored frames", length=4, setbycreate=false },
	{ attname="Undersize frames", length=4, setbycreate=false },
	{ attname="Oversize frames", length=4, setbycreate=false },
	{ attname="Frames 64 octets", length=4, setbycreate=false },
	{ attname="Frames 65 to 127 octets", length=4, setbycreate=false },
	{ attname="Frames 128 to 255 octets", length=4, setbycreate=false },
	{ attname="Frames 256 to 511 octets", length=4, setbycreate=false },
	{ attname="Frames 512 to 1023 octets", length=4, setbycreate=false },
	{ attname="Frames 1024 to 1518 octets", length=4, setbycreate=false }},

[335] = { me_class_name = "SNMP configuration data",
	{ attname="SNMP version", length=2, setbycreate=true },
	{ attname="SNMP agent address", length=2, setbycreate=true },
	{ attname="SNMP server address", length=4, setbycreate=true },
	{ attname="SNMP server port", length=2, setbycreate=true },
	{ attname="Security name pointer", length=2, setbycreate=true },
	{ attname="Community for read", length=2, setbycreate=true },
	{ attname="Community for write", length=2, setbycreate=true },
	{ attname="Sys name pointer", length=2, setbycreate=true }},

[336] = { me_class_name = "ONU dynamic power management control",
	{ attname="Power reduction management capability", length=1, setbycreate=false },
	{ attname="Power reduction management mode", length=1, setbycreate=false },
	{ attname="Itransinitr", length=2, setbycreate=false },
	{ attname="Itxinit", length=2, setbycreate=false },
	{ attname="Maximum sleep interval", length=4, setbycreate=false },
	{ attname="Minimum aware interval", length=4, setbycreate=false },
	{ attname="Minimum active held interval", length=2, setbycreate=false }},

[340] = { me_class_name = "BBF TR-069 management server",
	{ attname="Administrative state", length=1, setbycreate=false },
	{ attname="ACS network address", length=2, setbycreate=false },
	{ attname="Associated tag", length=2, setbycreate=false }},

[341] = { me_class_name = "GEM port network CTP performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 ID", length=2, setbycreate=true },
	{ attname="Transmitted GEM frames", length=4, setbycreate=false },
	{ attname="Received GEM frames", length=4, setbycreate=false },
	{ attname="Received payload bytes", length=8, setbycreate=false },
	{ attname="Transmitted payload bytes", length=8, setbycreate=false },
	{ attname="Encryption key errors", length=4, setbycreate=false }},
	
[342] = { me_class_name = "TCP/UDP performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 1/2 id", length=2, setbycreate=true },
	{ attname="Socket failed", length=2, setbycreate=false },
	{ attname="Listen failed", length=2, setbycreate=false },
	{ attname="Bind failed", length=2, setbycreate=false },
	{ attname="Accept failed", length=2, setbycreate=false },
	{ attname="Select failed", length=2, setbycreate=false }},
	
[347] = { me_class_name = "IPv6 host config data",
	{ attname="IP options", length=1, setbycreate=false },
	{ attname="MAC address", length=6, setbycreate=false },
	{ attname="Onu identifier", length=25, setbycreate=false },
	{ attname="IPv6 link local address", length=16, setbycreate=false },
	{ attname="IPv6 address", length=16, setbycreate=false },
	{ attname="Gateway", length=16, setbycreate=false },
	{ attname="Primary DNS", length=16, setbycreate=false },
	{ attname="Secondary DNS", length=16, setbycreate=false },
	{ attname="Current address", length=24, setbycreate=false },
	{ attname="Current gateway", length=16, setbycreate=false },
	{ attname="Current DNS", length=16, setbycreate=false },
	{ attname="DUID", length=25, setbycreate=false },
	{ attname="On-link prefix", length=17, setbycreate=false },
	{ attname="Current On-link prefix", length=26, setbycreate=false }},

[440] = { me_class_name = "Time Status Message",
	{ attname="Domain number", length=1, setbycreate=false },
	{ attname="currentUtcOffset", length=2, setbycreate=false },
	{ attname="Priority1", length=1, setbycreate=false },
	{ attname="clockClass", length=1, setbycreate=false },
	{ attname="Accuracy", length=1, setbycreate=false },
	{ attname="offsetScaledLogVariance", length=2, setbycreate=false },
	{ attname="Priority2", length=1, setbycreate=false },
	{ attname="Grandmaster ID", length=8, setbycreate=false },
	{ attname="Steps removed", length=2, setbycreate=false },
	{ attname="Time source", length=1, setbycreate=false }},

[441] = { me_class_name = "ONU3-G",
	{ attname="Flash memory performance value", length=1, setbycreate=false },
	{ attname="Latest restart reason", length=1, setbycreate=false },
	{ attname="Total number of status snapshots", length=2, setbycreate=false },
	{ attname="Number of valid status snapshots", length=2, setbycreate=false },
	{ attname="Next status snapshot index", length=2, setbycreate=false },
	{ attname="Status snapshot record table", length=1, setbycreate=false },
	{ attname="Snap action", length=1, setbycreate=false },
	{ attname="Most recent status snapshot", length=1, setbycreate=false },
	{ attname="Reset action", length=1, setbycreate=false },
	{ attname="Enhanced mode", length=1, setbycreate=false }},

[453] = { me_class_name = "Enhanced FEC performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 64 bit ID", length=2, setbycreate=true },
	{ attname="Corrected bytes", length=8, setbycreate=false },
	{ attname="Corrected code words", length=8, setbycreate=false },
	{ attname="Uncorrectable code words", length=8, setbycreate=false },
	{ attname="Total code words", length=8, setbycreate=false },
	{ attname="FEC errored seconds", length=2, setbycreate=false }},

[454] = { me_class_name = "Enhanced TC performance monitoring history data",
	{ attname="Interval end time", length=1, setbycreate=false },
	{ attname="Threshold data 64 bit ID", length=2, setbycreate=true },
	{ attname="PSBd HEC error count", length=4, setbycreate=false },
	{ attname="XGTC HEC error count", length=4, setbycreate=false },
	{ attname="Unknown profile count", length=4, setbycreate=false },
	{ attname="Transmitted XGEM frames", length=8, setbycreate=false },
	{ attname="Fragment XGEM frames", length=8, setbycreate=false },
	{ attname="XGEM HEC lost words count", length=8, setbycreate=false },
	{ attname="XGEM key errors", length=8, setbycreate=false },
	{ attname="XGEM HEC error count", length=8, setbycreate=false },
	{ attname="Transmitted bytes in non-idle XGEM frames", length=8, setbycreate=false },
	{ attname="Received bytes in non-idle XGEM frames", length=8, setbycreate=false },
	{ attname="LODS event count", length=4, setbycreate=false },
	{ attname="LODS event restored count", length=4, setbycreate=false },
	{ attname="ONU reactivation by LODS events", length=4, setbycreate=false }},

[255] = { me_class_name = "Vendor-Specific ME 255 (Huawei/ZTE)",
	{ attname="Attribute 1", length=4, setbycreate=false },
	{ attname="Attribute 2", length=4, setbycreate=false }},

[350] = { me_class_name = "Huawei Vendor ME 350 (Optical/ONT Extended Config)",
	{ attname="Attribute 1", length=4, setbycreate=false },
	{ attname="Attribute 2", length=4, setbycreate=false }},

[370] = { me_class_name = "Huawei Vendor ME 370 (ONT Capability / Extended)",
	{ attname="Attribute 1", length=4, setbycreate=false },
	{ attname="Attribute 2", length=4, setbycreate=false }},

[373] = { me_class_name = "Huawei Vendor ME 373 (ONT Extended Info)",
	{ attname="Attribute 1", length=4, setbycreate=false },
	{ attname="Attribute 2", length=4, setbycreate=false }},

[456] = { me_class_name = "Vendor-Specific ME 456",
	{ attname="Attribute 1", length=4, setbycreate=false },
	{ attname="Attribute 2", length=4, setbycreate=false }},

[65282] = { me_class_name = "Nokia VS ME - Ethernet Traffic Monitoring History Data",
	{ attname="Interval End Time", length=1, setbycreate=false },
	{ attname="Threshold Data 1 / 2 Id", length=2, setbycreate=true },
	{ attname="Frames upstream", length=4, setbycreate=false },
	{ attname="Frames downstream", length=4, setbycreate=false },
	{ attname="Bytes upstream", length=4, setbycreate=false },
	{ attname="Byte downstream", length=4, setbycreate=false },
	{ attname="Dropped Frames upstream", length=4, setbycreate=false },
	{ attname="Dropped Bytes upstream", length=4, setbycreate=false },
	{ attname="Dropped Frames downstream", length=4, setbycreate=false },
	{ attname="Dropped Bytes downstream", length=4, setbycreate=false },
	{ attname="Multicast Frames upstream", length=4, setbycreate=true },
	{ attname="Multicast Frames downstream", length=4, setbycreate=true },
	{ attname="Bytes upstream - 64b", length=8, setbycreate=false },
	{ attname="Bytes downstream - 64b", length=8, setbycreate=false },
	{ attname="Packets upstream - 64b", length=8, setbycreate=false },
	{ attname="Packets downstream - 64b", length=8, setbycreate=false }},

[65305] = { me_class_name = "Vendor-Specific ME 65305",
	{ attname="Attribute 1", length=4, setbycreate=false },
	{ attname="Attribute 2", length=4, setbycreate=false }},

[65529] = { me_class_name = "ONU capability",
	{ attname="Operator ID", length=4, setbycreate=false },
	{ attname="CTC Spec Version", length=1, setbycreate=false },
	{ attname="ONU type", length=1, setbycreate=false },
	{ attname="ONU Tx power supply control", length=1, setbycreate=false }},
	
[65530] = { me_class_name = "LOID authentication",
	{ attname="Operator ID", length=4, setbycreate=false },
	{ attname="LOID", length=24, setbycreate=false },
	{ attname="Password", length=12, setbycreate=false },
	{ attname="Authentication status", length=1, setbycreate=false }},
	
[65531] = { me_class_name = "Extended multicast operations profiles",
	{ attname="IGMP version", length=1, setbycreate=true },
	{ attname="IGMP function", length=1, setbycreate=true },
	{ attname="Immediate leave", length=1, setbycreate=true },
	{ attname="Upstream IGMP TCI", length=2, setbycreate=true },
	{ attname="Upstream IGMP tag control", length=1, setbycreate=true },
	{ attname="Upstream IGMP rate", length=4, setbycreate=true },
	{ attname="Dynamic access control list table", length=30, setbycreate=false },
	{ attname="Static access control list table", length=30, setbycreate=false },
	{ attname="Lost groups list table", length=16, setbycreate=false },
	{ attname="Robustness", length=1, setbycreate=true },
	{ attname="Querier IP address", length=16, setbycreate=false },
	{ attname="Query interval", length=4, setbycreate=true },
	{ attname="Query max response time", length=4, setbycreate=true },
	{ attname="Last member query interval", length=4, setbycreate=false },
	{ attname="Unauthorized join request behaviour", length=1, setbycreate=false },
	{ attname="Downstream IGMP and multicast TCI", length=3, setbycreate=true }},

[65300] = { me_class_name = "Nokia VS ME - GEM Port Protocol Monitoring History Data - Part 2",
	{ attname="Interval End Time", length=1, setbycreate=true },
	{ attname="Threshold Data 1 / 2 Id", length=2, setbycreate=false },
	{ attname="Lost GEM Fragment Counter upstream", length=4, setbycreate=false },
	{ attname="Transmitted GEM Fragment Counter", length=5, setbycreate=false }},

[65296] = { me_class_name = "Nokia VS ME - ONT Generic V2",
	{ attname="IGMP Snoop Enable", length=1, setbycreate=false },
	{ attname="Force Data Storage CMD", length=1, setbycreate=false },
	{ attname="Time of Last Data Storge Op", length=4, setbycreate=false },
	{ attname="Craft Enable/Disable Ind", length=1, setbycreate=false },
	{ attname="Ethernet Port to Port Traffic Enable Ind", length=1, setbycreate=false },
	{ attname="Static Mcast VLAN Translation Ind", length=1, setbycreate=false },
	{ attname="ALU Proprietary ME Capablity Bitmap", length=4, setbycreate=false },
	{ attname="Flexible PQ AAssignment Capability", length=1, setbycreate=false },
	{ attname="SLID Capability", length=1, setbycreate=false },
	{ attname="YP Serial Number", length=12, setbycreate=false },
	{ attname="ALU Special Behavior Field", length=4, setbycreate=false },
	{ attname="ALU Propietary ME Capability Bitmap Part 2", length=25, setbycreate=false }},
}

setmetatable(omci_def, mt2)

-- GUI field definition
local f = omciproto.fields
f.tci = ProtoField.uint16("omciproto.tci", "Transaction Correlation ID")
f.msg_type_db = ProtoField.uint8("omciproto.msg_type_db", "Destination Bit", base.HEX, nil, 0x80)
f.msg_type_ar = ProtoField.uint8("omciproto.msg_type_ar", "Acknowledge Request", base.HEX, nil, 0x40)
f.msg_type_ak = ProtoField.uint8("omciproto.msg_type_ak", "Acknowledgement", base.HEX, nil, 0x20)
f.msg_type_mt = ProtoField.uint8("omciproto.msg_type_mt", "Message Type", base.DEC, msgtype, 0x1F)
f.dev_id = ProtoField.uint8("omciproto.dev_id", "Device Identifier", base.HEX)
f.me_id = ProtoField.uint16("omciproto.me_id", "Managed Entity Instance", base.HEX)
f.me_class = ProtoField.uint16("omciproto.me_class", "Managed Entity Class", base.DEC) 
f.me_class_str = ProtoField.string("omciproto.me_class_str", "Managed Entity Class") 
f.attribute_mask = ProtoField.uint16("omciproto.attribute_mask", "Attribute Mask", base.HEX, nil, 0xFFFF)
f.attribute = ProtoField.bytes("omciproto.attribute", "Attribute")
f.content = ProtoField.bytes("omciproto.content", "Message Content")
f.trailer = ProtoField.bytes("omciproto.trailer", "Trailer")
f.cpcsuu_cpi = ProtoField.uint16("omciproto.cpcsuu_cpi", "CPCS-UU and CPI", base.HEX)
f.cpcssdu_length = ProtoField.uint16("omciproto.cpcssdu_length", "CPCS-SDU Length", base.HEX)
f.crc32 = ProtoField.uint32("omciproto.crc32", "CRC32", base.HEX)

f.get_tbl_size = ProtoField.uint16("omciproto.get_tbl_size", "Table size (bytes)", base.DEC)
f.omci_me = ProtoField.uint16("omciproto.omci_me", "ONU supports ME", base.DEC)
f.evto_word = ProtoField.uint32("omciproto.evto_word", "EVTO WORD", base.HEX)

f.evto_fo_prio = ProtoField.uint32("omciproto.evto_fo_prio", "Filter Outer Priority", base.DEC, evto_prio_f, 0xF0000000)
f.evto_fo_vid = ProtoField.uint32("omciproto.evto_fo_vid", "Filter Outer VID", base.DEC, evto_vid_f, 0x0FFF8000)
f.evto_fo_tpid = ProtoField.uint32("omciproto.evto_fo_tpid", "Filter Outer TPID", base.HEX, evto_tpid_f, 0x00007000)
f.evto_fo_pad = ProtoField.uint32("omciproto.evto_fo_pad", "Filter Outer Pad", base.HEX, evto_pad, 0x00000FFF)

f.evto_fi_prio = ProtoField.uint32("omciproto.evto_fi_prio", "Filter Inner Priority", base.DEC, evto_prio_f, 0xF0000000)
f.evto_fi_vid = ProtoField.uint32("omciproto.evto_fi_vid", "Filter Inner VID", base.DEC, evto_vid_f, 0x0FFF8000)
f.evto_fi_tpid = ProtoField.uint32("omciproto.evto_fi_tpid", "Filter Inner TPID", base.HEX, evto_tpid_f, 0x00007000)
f.evto_fi_pad = ProtoField.uint32("omciproto.evto_fi_pad", "Filter Inner Pad", base.HEX, evto_pad, 0x00000FF0)
f.evto_fi_etht = ProtoField.uint32("omciproto.evto_fi_ethtype", "Filter Ethertype", base.HEX, evto_ethert, 0x0000000F)

f.evto_to_ttr = ProtoField.uint32("omciproto.evto_to_ttr", "Tags to remove", base.DEC, evto_ttr, 0xC0000000)
f.evto_to_pad = ProtoField.uint32("omciproto.evto_to_pad", "Treatment Outer Pad", base.HEX, evto_pad, 0x3FF00000)
f.evto_to_prio = ProtoField.uint32("omciproto.evto_to_prio", "Treatment Outer Prio", base.HEX, evto_prio_t, 0x000F0000)
f.evto_to_vid = ProtoField.uint32("omciproto.evto_to_vid", "Treatment Outer VID", base.DEC, evto_vid_t, 0x0000FFF8)
f.evto_to_tpid = ProtoField.uint32("omciproto.evto_to_tpid", "Treatment Outer TPID", base.HEX, evto_tpid_t, 0x00000007)

f.evto_ti_pad = ProtoField.uint32("omciproto.evto_ti_pad", "Treatment Inner Pad", base.HEX, evto_pad, 0xFFF00000)
f.evto_ti_prio = ProtoField.uint32("omciproto.evto_ti_prio", "Treatment Inner Prio", base.HEX, evto_prio_t, 0x000F0000)
f.evto_ti_vid = ProtoField.uint32("omciproto.evto_ti_vid", "Treatment Inner VID", base.DEC, evto_vid_t, 0x0000FFF8)
f.evto_ti_tpid = ProtoField.uint32("omciproto.evto_ti_tpid", "Treatment Inner TPID", base.HEX, evto_tpid_t, 0x00000007)

f.dacl_tc_sctl =  ProtoField.uint16("omciproto.dacl_tc_sctl", "Set ctrl", base.HEX, dacl_tc_sctrl, 0xC000)
f.dacl_tc_rpid =  ProtoField.uint16("omciproto.dacl_tc_rpid", "Row part ID", base.HEX, dacl_tc_rpid, 0x3000)
f.dacl_tc_tst =  ProtoField.uint16("omciproto.dacl_tc_tst", "Test", base.HEX, dacl_tc_tst, 0x0800)
f.dacl_tc_rkey =  ProtoField.uint16("omciproto.dacl_tc_rkey", "Row key", base.DEC, nil, 0x07FF)

f.dacl_rp0_gem = ProtoField.uint16("omciproto.dacl_rp0_gem", "GEM port ID", base.DEC)
f.dacl_rp0_vid = ProtoField.uint16("omciproto.dacl_rp0_vid", "ANI VLANID", base.DEC)
f.dacl_rp0_sip = ProtoField.ipv4("omciproto.dacl_rp0_sip", "Source IP")
f.dacl_rp0_dips = ProtoField.ipv4("omciproto.dacl_rp0_dips", "Dest IP start")
f.dacl_rp0_dipe = ProtoField.ipv4("omciproto.dacl_rp0_dipe", "Dest IP end")
f.dacl_rp0_igbw = ProtoField.uint32("omciproto.dacl_rp0_igbw", "Imputed group bw", base.DEC)
f.dacl_rp0_res = ProtoField.uint16("omciproto.dacl_rp0_res", "Reserved", base.HEX)
f.type_ipv4 = ProtoField.ipv4("omci_type_ipv4", "IPv4")
f.type_mac = ProtoField.ether("omci_type_mac", "MAC")
f.type_vid = ProtoField.uint16("omciproto.vlan", "VID", base.DEC)
f.vf_fwd_op = ProtoField.uint8("omciproto.vf_op", "Forwarding operation", base.HEX,vf_fwd_op)

f.me257_omcc_v = ProtoField.uint8("omciproto.omcc_v", "Version", base.HEX, me257_omcc_v)
f.me257_sec_cap = ProtoField.uint8("omciproto.sec_cap", "Capability", base.HEX, me257_sec_cap)
f.me257_sec_mode = ProtoField.uint8("omciproto.sec_mode", "Mode", base.HEX, me257_sec_mode)
f.me257_conn_type = ProtoField.uint16("omciproto.conn_type", "Mode", base.HEX, me257_conn_type)
f.me257_qos_flex = ProtoField.uint16("omciproto.qos_flex", "Supports", base.HEX, me257_qos_flex)

f.ext_content_len = ProtoField.uint16("omciproto.ext_content_len", "Message Content Length", base.DEC)
f.dev_id_str = ProtoField.uint8("omciproto.dev_id_val", "Device Identifier", base.HEX, {[0x0a] = "Baseline OMCI (0x0A)", [0x0b] = "Extended OMCI (0x0B)"})


-- ============================================================================
-- OMCI Dissector (Baseline 0x0A: 44B/48B & Extended 0x0B)
-- ============================================================================
local function invoke_attr_callback(cb, fields_tbl, subtree_node, attr_bytes)
	if type(cb) == "function" then
		pcall(cb, fields_tbl, subtree_node, attr_bytes)
	elseif type(cb) == "string" then
		local loader = loadstring or load
		local fn = loader and loader(cb)
		if fn then
			pcall(fn, fields_tbl, subtree_node, attr_bytes)
		end
	end
end

function omciproto.dissector(buffer, pinfo, tree)
	local blen = buffer:len()
	if blen < 8 then return end

	pinfo.cols.protocol = "OMCI"
	local subtree = tree:add(omciproto, buffer())
	local offset = 0

	-- OMCI Transaction Correlation Identifier (2B)
	local tci = buffer(offset, 2)
	subtree:add(f.tci, tci)
	offset = offset + 2

	-- OMCI Message Type (1B)
	local msg_type = buffer(offset, 1)
	local mt_val = msg_type:bitfield(3, 5)
	local msg_type_mt = msgtype[mt_val] or string.format("Unknown (0x%02x)", mt_val)
	local msg_type_ar = msg_type:bitfield(1, 1)
	local msg_type_ak = msg_type:bitfield(2, 1)
	local msgtype_subtree = subtree:add(msg_type, "Message Type = " .. msg_type_mt)
	msgtype_subtree:add(f.msg_type_db, msg_type)
	msgtype_subtree:add(f.msg_type_ar, msg_type)
	msgtype_subtree:add(f.msg_type_ak, msg_type)
	msgtype_subtree:add(f.msg_type_mt, msg_type)
	offset = offset + 1

	-- OMCI Device ID (1B): 0x0A = Baseline, 0x0B = Extended
	local dev_id = buffer(offset, 1)
	local dev_id_val = dev_id:uint()
	subtree:add(f.dev_id_str, dev_id)
	offset = offset + 1

	-- OMCI Managed Entity Class & Instance (4B)
	local me_class = buffer(offset, 2)
	local me_instance = buffer(offset + 2, 2)
	local me_class_id = me_class:uint()
	local me_def = omci_def[me_class_id]
	local me_class_name = (me_def and me_def.me_class_name) or string.format("Unknown (%d)", me_class_id)

	local devid_subtree = subtree:add(
		buffer(offset, 4),
		string.format("Message Identifier, ME Class = %s (%d), Instance = 0x%04x (%d)",
			me_class_name, me_class_id, me_instance:uint(), me_instance:uint())
	)
	devid_subtree:add(f.me_class, me_class)
	devid_subtree:add(f.me_class_str, me_class_name .. " (" .. me_class_id .. ")")
	devid_subtree:add(f.me_id, me_instance)
	offset = offset + 4

	-- Content slice: Baseline (32B at offset 8) vs Extended (2B len at offset 8, content at offset 10)
	local content
	local content_len = 32
	if dev_id_val == 0x0b then
		if blen >= offset + 2 then
			local clen_range = buffer(offset, 2)
			content_len = clen_range:uint()
			subtree:add(f.ext_content_len, clen_range)
			offset = offset + 2
		end
	end

	local avail = blen - offset
	if avail < 0 then avail = 0 end
	local slice_len = math.min(content_len, avail)
	content = buffer(offset, slice_len)

	local function safe_slice(buf, off, len)
		if off >= 0 and len > 0 and (off + len) <= buf:len() then
			return buf(off, len)
		end
		return nil
	end

	local function result_str(code)
		return msg_result[code] or string.format("Unknown (%d)", code)
	end

	-- Get / Get Current Data / Get Next Request
	if (msg_type_mt == "Get" or msg_type_mt == "Get Current Data" or msg_type_mt == "Get Next")
		and msg_type_ar == 1 and msg_type_ak == 0 and slice_len >= 2 then
		local attribute_mask = content(0, 2)
		local attributemask_subtree = subtree:add(attribute_mask, "Attribute Mask (0x" .. tostring(attribute_mask) .. ")")
		attributemask_subtree:add(attribute_mask, hex2bin(attribute_mask))
		local content_subtree = subtree:add(content, "Attribute List")
		local attributes = omci_def[me_class_id]
		for i = 1, #attributes do
			local attr = attributes[i]
			if i <= 16 and attribute_mask:bitfield(i - 1, 1) == 1 then
				content_subtree:add(string.format("%2.2d: %s", i, attr.attname))
				if msg_type_mt == "Get Next" and slice_len >= 4 then
					content_subtree:add(content(2, 2), "Sequence number: " .. content(2, 2):uint())
				end
			end
		end
	end

	-- Get / Get Current Data / Get Next Response
	if (msg_type_mt == "Get" or msg_type_mt == "Get Current Data" or msg_type_mt == "Get Next")
		and msg_type_ar == 0 and msg_type_ak == 1 and slice_len >= 3 then
		local res_code = content(0, 1):uint()
		subtree:add(content(0, 1), "Result: " .. result_str(res_code) .. " (" .. tostring(content(0, 1)) .. ")")
		local attribute_mask = content(1, 2)
		local attributemask_subtree = subtree:add(attribute_mask, "Attribute Mask (0x" .. tostring(attribute_mask) .. ")")
		attributemask_subtree:add(attribute_mask, hex2bin(attribute_mask))
		local content_subtree = subtree:add(content, "Attribute List")
		local attributes = omci_def[me_class_id]
		local attribute_offset = 3
		for i = 1, #attributes do
			local attr = attributes[i]
			if i <= 16 and attribute_mask:bitfield(i - 1, 1) == 1 then
				local attr_bytes = safe_slice(content, attribute_offset, attr.length)
				if not attr_bytes then break end
				if attr.table == true then
					content_subtree:add(attr_bytes, string.format("%2.2d: %s", i, attr.attname))
					local tkey = string.format("%d:%d:%d", me_class_id, me_instance:uint(), i)
					local tstate = omci_table_state[tkey]
					if msg_type_mt == "Get" and safe_slice(content, attribute_offset, 4) then
						omci_table_state[tkey] = {
							size = content(attribute_offset, 4):uint(),
							content = ""
						}
					elseif msg_type_mt == "Get Next" and tstate ~= nil then
						local chunk_len = math.min(29, slice_len - 3)
						if tstate.size >= chunk_len and chunk_len > 0 then
							tstate.size = tstate.size - chunk_len
							tstate.content = tstate.content .. tostring(content(3, chunk_len))
						elseif tstate.size > 0 then
							local rem = math.min(tstate.size, slice_len - 3)
							tstate.content = tstate.content .. tostring(content(3, rem))
							tstate.size = 0
						end
						if tstate.content and attr.length > 0 then
							local max_j = math.floor((string.len(tstate.content) - 2 * attr.length) / (2 * attr.length))
							for j = 0, max_j do
								local value = string.sub(tstate.content, (j * 2 * attr.length) + 1, 2 * (j * attr.length + attr.length))
								local nval = tonumber(value, 16)
								if nval then
									content_subtree:add(f.omci_me, nval)
								end
							end
						end
					end
				else
					local sub = content_subtree:add(attr_bytes, string.format("%2.2d: %s (%s)", i, attr.attname, tostring(attr_bytes)))
					if attr.callback ~= nil then
						invoke_attr_callback(attr.callback, f, sub, attr_bytes)
					end
				end
				if attr.field_type == "ipv4" and attr_bytes:len() == 4 then
					content_subtree:add(f.type_ipv4, attr_bytes)
				end
				attribute_offset = attribute_offset + attr.length
			end
		end
	end

	-- Set Request
	if msg_type_mt == "Set" and msg_type_ar == 1 and msg_type_ak == 0 and slice_len >= 2 then
		local attribute_mask = content(0, 2)
		local attributemask_subtree = subtree:add(attribute_mask, "Attribute Mask (0x" .. tostring(attribute_mask) .. ")")
		attributemask_subtree:add(attribute_mask, hex2bin(attribute_mask))
		local content_subtree = subtree:add(content, "Attribute List")
		local attributes = omci_def[me_class_id]
		local attribute_offset = 2
		for i = 1, #attributes do
			local attr = attributes[i]
			if i <= 16 and attribute_mask:bitfield(i - 1, 1) == 1 then
				local attr_bytes = safe_slice(content, attribute_offset, attr.length)
				if not attr_bytes then break end
				local content_subsubtree = content_subtree:add(attr_bytes, string.format("%2.2d: %s (%s)", i, attr.attname, tostring(attr_bytes)))
				if attr.callback ~= nil then
					invoke_attr_callback(attr.callback, f, content_subsubtree, attr_bytes)
				end
				attribute_offset = attribute_offset + attr.length
			end
		end
	end

	-- Set / Create / Delete / MIB Reset / Test / Reboot / Synchronize Time / SetTable / SW Download Responses
	if (msg_type_mt == "Set" or msg_type_mt == "Create" or msg_type_mt == "Delete"
		or msg_type_mt == "MIB Reset" or msg_type_mt == "Test"
		or msg_type_mt == "Reboot" or msg_type_mt == "Synchronize Time"
		or msg_type_mt == "SetTable" or msg_type_mt == "Start Software Download"
		or msg_type_mt == "Download Section" or msg_type_mt == "End Software Download"
		or msg_type_mt == "Activate Software" or msg_type_mt == "Commit Software")
		and msg_type_ar == 0 and msg_type_ak == 1 and slice_len >= 1 then
		local res_code = content(0, 1):uint()
		subtree:add(content(0, 1), "Result: " .. result_str(res_code) .. " (" .. tostring(content(0, 1)) .. ")")
		if msg_type_mt == "Set" and res_code == 9 and slice_len >= 5 then
			local unsup_mask = content(1, 2)
			local fail_mask = content(3, 2)
			subtree:add(unsup_mask, "Unsupported Attribute Mask: 0x" .. tostring(unsup_mask) .. " (" .. hex2bin(unsup_mask) .. ")")
			subtree:add(fail_mask, "Failed Attribute Mask: 0x" .. tostring(fail_mask) .. " (" .. hex2bin(fail_mask) .. ")")
		elseif msg_type_mt == "Start Software Download" and slice_len >= 2 then
			subtree:add(content(1, 1), "Window Size: " .. (content(1, 1):uint() + 1) .. " sections")
		elseif msg_type_mt == "Download Section" and slice_len >= 2 then
			subtree:add(content(1, 1), "Download Section Number: " .. content(1, 1):uint())
		end
	end

	-- SetTable Request (msg_type 29)
	if msg_type_mt == "SetTable" and msg_type_ar == 1 and msg_type_ak == 0 and slice_len >= 2 then
		local attribute_mask = content(0, 2)
		local attributemask_subtree = subtree:add(attribute_mask, "Attribute Mask (0x" .. tostring(attribute_mask) .. ")")
		attributemask_subtree:add(attribute_mask, hex2bin(attribute_mask))
		if slice_len > 2 then
			subtree:add(content(2, slice_len - 2), string.format("Table Entry Data (%d bytes)", slice_len - 2))
		end
	end

	-- Attribute Value Change (AVC, msg_type 17)
	if msg_type_mt == "Attribute Value Change" and msg_type_ar == 0 and msg_type_ak == 0 and slice_len >= 2 then
		local attribute_mask = content(0, 2)
		local attributemask_subtree = subtree:add(attribute_mask, "Attribute Mask (0x" .. tostring(attribute_mask) .. ")")
		attributemask_subtree:add(attribute_mask, hex2bin(attribute_mask))
		local content_subtree = subtree:add(content, "Changed Attributes")
		local attributes = omci_def[me_class_id]
		local attribute_offset = 2
		for i = 1, #attributes do
			local attr = attributes[i]
			if i <= 16 and attribute_mask:bitfield(i - 1, 1) == 1 then
				local attr_bytes = safe_slice(content, attribute_offset, attr.length)
				if not attr_bytes then break end
				local sub = content_subtree:add(attr_bytes, string.format("%2.2d: %s (%s)", i, attr.attname, tostring(attr_bytes)))
				if attr.callback ~= nil then
					invoke_attr_callback(attr.callback, f, sub, attr_bytes)
				end
				attribute_offset = attribute_offset + attr.length
			end
		end
	end

	-- Software Download Requests (19-22)
	if msg_type_mt == "Start Software Download" and msg_type_ar == 1 and msg_type_ak == 0 and slice_len >= 6 then
		subtree:add(content(0, 1), "Window Size: " .. (content(0, 1):uint() + 1) .. " sections")
		subtree:add(content(1, 4), "Image Size: " .. content(1, 4):uint() .. " bytes")
		subtree:add(content(5, 1), "Number of Circuit Pack Instances: " .. content(5, 1):uint())
	elseif msg_type_mt == "Download Section" and msg_type_ak == 0 and slice_len >= 1 then
		subtree:add(content(0, 1), "Download Section Number: " .. content(0, 1):uint())
		if slice_len > 1 then
			subtree:add(content(1, slice_len - 1), string.format("Section Data (%d bytes)", slice_len - 1))
		end
	elseif msg_type_mt == "End Software Download" and msg_type_ar == 1 and msg_type_ak == 0 and slice_len >= 9 then
		subtree:add(content(0, 4), "CRC-32: 0x" .. tostring(content(0, 4)))
		subtree:add(content(4, 4), "Image Size: " .. content(4, 4):uint() .. " bytes")
		subtree:add(content(8, 1), "Number of Circuit Pack Instances: " .. content(8, 1):uint())
	elseif msg_type_mt == "Activate Software" and msg_type_ar == 1 and msg_type_ak == 0 and slice_len >= 1 then
		local act_flags = content(0, 1):uint()
		local act_names = { [0] = "Unconditional", [1] = "Only if no POTS/VoIP call", [2] = "Only if no emergency call" }
		subtree:add(content(0, 1), string.format("Activate Flags: 0x%02x (%s)", act_flags, act_names[act_flags] or "Reserved"))
	end

	-- Create Request
	if msg_type_mt == "Create" and msg_type_ar == 1 and msg_type_ak == 0 then
		local content_subtree = subtree:add(content, "Attribute List")
		local attributes = omci_def[me_class_id]
		local attribute_offset = 0
		for i = 1, #attributes do
			local attr = attributes[i]
			if attr.setbycreate then
				local attr_bytes = safe_slice(content, attribute_offset, attr.length)
				if not attr_bytes then break end
				local content_subsubtree = content_subtree:add(attr_bytes, string.format("%2.2d: %s (%s)", i, attr.attname, tostring(attr_bytes)))
				if attr.callback ~= nil then
					invoke_attr_callback(attr.callback, f, content_subsubtree, attr_bytes)
				end
				attribute_offset = attribute_offset + attr.length
			end
		end
	end

	-- MIB Upload Response
	if msg_type_mt == "MIB Upload" and msg_type_ar == 0 and msg_type_ak == 1 and slice_len >= 2 then
		subtree:add(content(0, 2), "Number of subsequent commands: " .. content(0, 2):uint() .. " (" .. tostring(content(0, 2)) .. ")")
	end

	-- MIB Upload Next Request
	if msg_type_mt == "MIB Upload Next" and msg_type_ar == 1 and msg_type_ak == 0 and slice_len >= 2 then
		subtree:add(content(0, 2), "Command number: " .. content(0, 2):uint() .. " (" .. tostring(content(0, 2)) .. ")")
	end

	-- MIB Upload Next Response
	if msg_type_mt == "MIB Upload Next" and msg_type_ar == 0 and msg_type_ak == 1 and slice_len >= 6 then
		local upload_subtree = subtree:add(content, "ME Class Upload Content")
		local upload_me_class = content(0, 2)
		local upload_me_id = upload_me_class:uint()
		local upload_def = omci_def[upload_me_id]
		local upload_name = (upload_def and upload_def.me_class_name) or string.format("Unknown (%d)", upload_me_id)
		upload_subtree:add(upload_me_class, "Managed Entity Class: " .. upload_name .. " (" .. upload_me_id .. ")")
		upload_subtree:add(content(2, 2), "Managed Entity Instance: " .. content(2, 2):uint() .. " (0x" .. tostring(content(2, 2)) .. ")")
		local attribute_mask = content(4, 2)
		local attributemask_subtree = upload_subtree:add(attribute_mask, "Attribute Mask (0x" .. tostring(attribute_mask) .. ")")
		attributemask_subtree:add(attribute_mask, hex2bin(attribute_mask))
		local content_subtree = upload_subtree:add(content, "Attribute List")
		local attribute_offset = 6
		for i = 1, #upload_def do
			local attr = upload_def[i]
			if i <= 16 and attribute_mask:bitfield(i - 1, 1) == 1 then
				local attr_bytes = safe_slice(content, attribute_offset, attr.length)
				if not attr_bytes then break end
				local field_content_subtree = content_subtree:add(attr_bytes, string.format("%2.2d: %s (%s)", i, attr.attname, tostring(attr_bytes)))
				if attr.callback ~= nil then
					invoke_attr_callback(attr.callback, f, field_content_subtree, attr_bytes)
				end
				attribute_offset = attribute_offset + attr.length
			end
		end
		me_class_name = me_class_name .. " (" .. upload_name .. ")"
	end

	-- Test Request
	if msg_type_mt == "Test" and msg_type_ar == 1 and msg_type_ak == 0 and slice_len >= 1 then
		if me_class_id == 263 then -- ANI-G
			local t_id = content(0, 1):uint()
			subtree:add(content(0, 1), "Test to perform: " .. tostring(test_message_name[t_id]) .. " (" .. tostring(content(0, 1)) .. ")")
		end
	end

	-- Test Result
	if msg_type_mt == "Test Result" and msg_type_ar == 0 and msg_type_ak == 0 then
		local content_subtree = subtree:add(content, "Test report")
		if me_class_name == "ANI-G" and slice_len >= 15 then
			if content(0, 1):uint() == 1 then
				content_subtree:add(content(0, 3), "Test 01: Power feed voltage = " .. content(1, 2):int() * 20 .. " mV (0x" .. tostring(content(1, 2)) .. ")")
			end
			if content(3, 1):uint() == 3 then
				if content(4, 2):int() ~= 0 then
					content_subtree:add(content(3, 3), "Test 03: Received optical power = " .. (content(4, 2):int() * 0.002 - 30) .. " dBm (0x" .. tostring(content(4, 2)) .. ")")
				else
					content_subtree:add(content(3, 3), "Test 03: Received optical power: Not supported")
				end
			end
			if content(6, 1):uint() == 5 then
				if content(7, 2):int() ~= 0 then
					content_subtree:add(content(6, 3), "Test 05: Transmitted optical power = " .. (content(7, 2):int() * 0.002 - 30) .. " dBm (0x" .. tostring(content(7, 2)) .. ")")
				else
					content_subtree:add(content(6, 3), "Test 05: Transmitted optical power: Not supported")
				end
			end
			if content(9, 1):uint() == 9 then
				content_subtree:add(content(9, 3), "Test 09: Laser bias current = " .. content(10, 2):int() * 2 .. " uA (0x" .. tostring(content(10, 2)) .. ")")
			end
			if content(12, 1):uint() == 12 then
				content_subtree:add(content(12, 3), "Test 12: Temperature = " .. (content(13, 2):int() / 256.0) .. " deg C (0x" .. tostring(content(13, 2)) .. ")")
			end
		else
			subtree:add(content, "Test Result for ME Class " .. me_class_name)
		end
	end

	-- Alarm
	if msg_type_mt == "Alarm" and msg_type_ar == 0 and msg_type_ak == 0 and slice_len >= 32 then
		local alarm_subtree = subtree:add(content(0, 28), "Alarms")
		local alarm_set = false
		for i = 0, 27 do
			for j = 0, 7 do
				if content(i, 1):bitfield(j, 1) == 1 then
					alarm_subtree:add(content(i, 1), "Alarm number " .. (i * 8 + j) .. " is set")
					alarm_set = true
				end
			end
		end
		if not alarm_set then
			alarm_subtree:add("All alarms cleared")
		end
		alarm_subtree:add(content(28, 3), "Padding")
		alarm_subtree:add(content(31, 1), "Sequence number: 0x" .. tostring(content(31, 1)))
	end

	offset = offset + slice_len

	-- Baseline OMCI Trailer (4B without MIC/CRC32, or 8B with MIC/CRC32)
	if dev_id_val == 0x0a then
		local rem = blen - offset
		if rem >= 4 then
			local tlen = (rem >= 8) and 8 or 4
			local trailer = buffer(offset, tlen)
			local trailer_subtree = subtree:add(trailer, "Trailer")
			trailer_subtree:add(f.cpcsuu_cpi, trailer(0, 2))
			trailer_subtree:add(f.cpcssdu_length, trailer(2, 2))
			if tlen >= 8 then
				trailer_subtree:add(f.crc32, trailer(4, 4))
			end
		end
	end

	local dir_tag = (msg_type_ar == 1) and "OLT>" or "ONU<"
	local faked_tag = (pinfo.private and pinfo.private["xpon_diag.faked"] == "1") and " [FAKED]" or ""
	local info_str = string.format("%s %-18s ME=%s (%d) Inst=0x%04x TCI=0x%04x%s",
		dir_tag, msg_type_mt, me_class_name, me_class_id, me_instance:uint(), tci:uint(), faked_tag)
	pinfo.cols.info:set(info_str)
	subtree:append_text(", " .. info_str)
end

-- ============================================================================
-- GPON PLOAM Dissector (ITU-T G.984.3, 12-byte body without BIP-8)
-- ============================================================================
local gpon_ds_msg_names = {
	[0x01] = "Upstream_Overhead",
	[0x02] = "Assign_ONU-ID (legacy)",
	[0x03] = "Assign_ONU-ID",
	[0x04] = "Ranging_Time",
	[0x05] = "Deactivate_ONU-ID",
	[0x06] = "Disable_Serial_Number",
	[0x08] = "Encrypted_Port-ID",
	[0x09] = "Request_Password",
	[0x0a] = "Assign_Alloc-ID",
	[0x0b] = "No_Message",
	[0x0c] = "POPUP",
	[0x0d] = "Request_Key",
	[0x0e] = "Configure_Port-ID",
	[0x0f] = "PEE",
	[0x10] = "Change_Power_Level",
	[0x11] = "PST",
	[0x12] = "BER_Interval",
	[0x13] = "Key_Switching_Time",
	[0x14] = "Extended_Burst_Length",
	[0x15] = "PON-ID",
	[0x16] = "Swift_POPUP",
	[0x17] = "Ranging_Adjustment",
	[0x18] = "Sleep_Allow",
}

local gpon_us_msg_names = {
	[0x01] = "Serial_Number_ONU",
	[0x02] = "Password",
	[0x03] = "Dying_Gasp",
	[0x04] = "No_Message",
	[0x05] = "Encryption_Key",
	[0x06] = "PEE",
	[0x07] = "PST",
	[0x08] = "REI",
	[0x09] = "Acknowledge",
	[0x0a] = "Sleep_Request",
}

local gpon_disable_modes = {
	[0x00] = "Enable ONU (participate)",
	[0x0f] = "Enable All ONUs",
	[0xf0] = "Disable All ONUs",
	[0xff] = "Disable ONU (denied)",
}

local gpon_alloc_types = {
	[0x00] = "ATM payload",
	[0x01] = "GEM payload",
	[0x02] = "DBA payload",
	[0xff] = "Deallocate",
}

local fg = gpon_ploam.fields
fg.onu_id  = ProtoField.uint8("gpon_ploam.onu_id", "ONU-ID", base.DEC_HEX)
fg.msg_id  = ProtoField.uint8("gpon_ploam.msg_id", "Message ID", base.HEX)
fg.content = ProtoField.bytes("gpon_ploam.content", "Content")
fg.sn      = ProtoField.string("gpon_ploam.sn", "Serial Number")
fg.eqd     = ProtoField.uint32("gpon_ploam.eqd", "Equalization Delay", base.DEC)
fg.alloc_id = ProtoField.uint16("gpon_ploam.alloc_id", "Alloc-ID", base.DEC)
fg.port_id = ProtoField.uint16("gpon_ploam.port_id", "GEM Port-ID", base.DEC)

function gpon_ploam.dissector(buffer, pinfo, tree)
	local blen = buffer:len()
	if blen < 2 then return end

	local dir = resolve_ploam_dir(pinfo)
	local onu_id_r = buffer(0, 1)
	local msg_id_r = buffer(1, 1)
	local onu_id = onu_id_r:uint()
	local msg_id = msg_id_r:uint()

	local msg_table = (dir == "US") and gpon_us_msg_names or gpon_ds_msg_names
	local msg_name = msg_table[msg_id] or string.format("Unknown (0x%02x)", msg_id)
	local onu_str = (onu_id == 0xff) and "Broadcast (0xFF)" or tostring(onu_id)

	pinfo.cols.protocol = "GPON-PLOAM"
	local subtree = tree:add(gpon_ploam, buffer())
	subtree:add(fg.onu_id, onu_id_r):append_text(onu_id == 0xff and " (Broadcast)" or "")
	subtree:add(fg.msg_id, msg_id_r):append_text(" (" .. msg_name .. ", " .. dir .. ")")

	local detail = ""
	if blen >= 12 then
		local content = buffer(2, 10)
		local ctree = subtree:add(fg.content, content)

		if dir == "DS" then
			if msg_id == 0x01 then -- Upstream_Overhead
				local guard = content(0, 1):uint()
				local t1 = content(1, 1):uint()
				local t2 = content(2, 1):uint()
				local t3 = content(3, 1):uint()
				local delim = tostring(content(4, 3))
				local flags = content(7, 1):uint()
				local pre_eqd = content(8, 2):uint()
				ctree:add(content(0, 1), "Guard Bits: " .. guard)
				ctree:add(content(1, 1), "Type 1 Preamble: " .. t1)
				ctree:add(content(2, 1), "Type 2 Preamble: " .. t2)
				ctree:add(content(3, 1), string.format("Type 3 Pattern: 0x%02x", t3))
				ctree:add(content(4, 3), "Delimiter: 0x" .. delim)
				ctree:add(content(7, 1), string.format("Flags: 0x%02x (PreEqD=%d, SNMask=%d, PowerLvl=%d)",
					flags, content(7, 1):bitfield(2, 1), content(7, 1):bitfield(3, 1), content(7, 1):bitfield(6, 2)))
				ctree:add(content(8, 2), "Pre-assigned EqD: " .. pre_eqd)
				detail = string.format("guard=%d delim=0x%s flags=0x%02x", guard, delim, flags)
			elseif msg_id == 0x03 then -- Assign_ONU-ID
				local assigned = content(0, 1):uint()
				local sn = format_pon_sn(content(1, 8))
				ctree:add(content(0, 1), "Assigned ONU-ID: " .. assigned)
				ctree:add(fg.sn, content(1, 8), sn)
				detail = string.format("ONU-ID=%d SN=%s", assigned, sn)
			elseif msg_id == 0x04 then -- Ranging_Time
				local opt = content(0, 1):uint()
				local eqd = content(1, 4):uint()
				ctree:add(content(0, 1), string.format("Options: 0x%02x (%s)", opt, content(0, 1):bitfield(7, 1) == 1 and "Protection" or "Main"))
				ctree:add(fg.eqd, content(1, 4), eqd)
				detail = string.format("EqD=%u", eqd)
			elseif msg_id == 0x06 then -- Disable_Serial_Number
				local mode = content(0, 1):uint()
				local sn = format_pon_sn(content(1, 8))
				ctree:add(content(0, 1), string.format("Control: 0x%02x (%s)", mode, gpon_disable_modes[mode] or "Unknown"))
				ctree:add(fg.sn, content(1, 8), sn)
				detail = string.format("mode=0x%02x SN=%s", mode, sn)
			elseif msg_id == 0x08 then -- Encrypted_Port-ID
				local flags = content(0, 1):uint()
				local enc = content(0, 1):bitfield(7, 1)
				local is_gem = content(0, 1):bitfield(6, 1)
				local port_id = content(1, 2):bitfield(0, 12)
				ctree:add(content(0, 1), string.format("Flags: 0x%02x (Type=%s, Encrypted=%s)",
					flags, is_gem == 1 and "GEM" or "ATM", enc == 1 and "Yes" or "No"))
				ctree:add(fg.port_id, content(1, 2), port_id)
				detail = string.format("Port-ID=%d %s enc=%d", port_id, is_gem == 1 and "GEM" or "ATM", enc)
			elseif msg_id == 0x0a then -- Assign_Alloc-ID
				local alloc_id = content(0, 2):bitfield(0, 12)
				local atype = content(2, 1):uint()
				ctree:add(fg.alloc_id, content(0, 2), alloc_id)
				ctree:add(content(2, 1), string.format("Type: 0x%02x (%s)", atype, gpon_alloc_types[atype] or "Unknown"))
				detail = string.format("Alloc-ID=%d type=0x%02x", alloc_id, atype)
			elseif msg_id == 0x0e then -- Configure_Port-ID
				local act = content(0, 1):bitfield(7, 1)
				local port_id = content(1, 2):bitfield(0, 12)
				ctree:add(content(0, 1), "Activate: " .. (act == 1 and "Activate" or "Deactivate"))
				ctree:add(fg.port_id, content(1, 2), port_id)
				detail = string.format("OMCI Port-ID=%d act=%d", port_id, act)
			elseif msg_id == 0x13 then -- Key_Switching_Time
				local sfc = content(0, 4):uint()
				ctree:add(content(0, 4), string.format("Superframe Counter: 0x%08x (%u)", sfc, sfc))
				detail = string.format("SFC=0x%08x", sfc)
			elseif msg_id == 0x14 then -- Extended_Burst_Length
				local pre = content(0, 1):uint()
				local ranged = content(1, 1):uint()
				ctree:add(content(0, 1), "Pre-ranged Type 3 Preamble Count: " .. pre)
				ctree:add(content(1, 1), "Ranged Type 3 Preamble Count: " .. ranged)
				detail = string.format("pre=%d ranged=%d", pre, ranged)
			end
		else -- US
			if msg_id == 0x01 then -- Serial_Number_ONU
				local sn = format_pon_sn(content(0, 8))
				local rdelay = content(8, 2):uint()
				ctree:add(fg.sn, content(0, 8), sn)
				ctree:add(content(8, 2), "Random Delay: " .. rdelay)
				detail = string.format("SN=%s delay=%d", sn, rdelay)
			elseif msg_id == 0x02 then -- Password
				ctree:add(content(0, 10), "Password: " .. content(0, 10):string())
				detail = "Password"
			elseif msg_id == 0x05 then -- Encryption_Key
				ctree:add(content(0, 1), "Key Index: " .. content(0, 1):uint())
				ctree:add(content(1, 1), "Fragment Index: " .. content(1, 1):uint())
				ctree:add(content(2, 8), "Key Fragment: " .. tostring(content(2, 8)))
				detail = string.format("idx=%d frag=%d", content(0, 1):uint(), content(1, 1):uint())
			elseif msg_id == 0x09 then -- Acknowledge
				local acked = content(0, 1):uint()
				ctree:add(content(0, 1), string.format("Acked Msg ID: 0x%02x (%s)", acked, gpon_ds_msg_names[acked] or "Unknown"))
				detail = string.format("ack=0x%02x", acked)
			end
		end
	end

	local arrow = (dir == "US") and "ONU<" or "OLT>"
	local info = string.format("%s %-22s ONU=%s%s", arrow, msg_name, onu_str, detail ~= "" and (" " .. detail) or "")
	pinfo.cols.info:set(info)
	subtree:append_text(", " .. info)
end

-- ============================================================================
-- XGS-PON PLOAM Dissector (ITU-T G.9807.1, 40-byte body without MIC)
-- ============================================================================
local xgs_ds_msg_names = {
	[0x01] = "Burst_Profile",
	[0x03] = "Assign_ONU-ID",
	[0x04] = "Ranging_Time",
	[0x05] = "Deactivate_ONU-ID",
	[0x06] = "Disable_Serial_Number",
	[0x09] = "Request_Registration",
	[0x0a] = "Assign_Alloc-ID",
	[0x0d] = "Key_Control",
	[0x12] = "Sleep_Allow",
	[0x1d] = "Reboot_ONU",
}

local xgs_us_msg_names = {
	[0x01] = "Serial_Number_ONU",
	[0x02] = "Registration",
	[0x05] = "Key_Report",
	[0x09] = "Acknowledgment",
	[0x10] = "Sleep_Request",
}

local fx = xgspon_ploam.fields
fx.onu_id  = ProtoField.uint16("xgspon_ploam.onu_id", "ONU-ID", base.DEC_HEX)
fx.msg_id  = ProtoField.uint8("xgspon_ploam.msg_id", "Message ID", base.HEX)
fx.seq_no  = ProtoField.uint8("xgspon_ploam.seq_no", "Sequence Number", base.DEC)
fx.content = ProtoField.bytes("xgspon_ploam.content", "Content")
fx.sn      = ProtoField.string("xgspon_ploam.sn", "Serial Number")

function xgspon_ploam.dissector(buffer, pinfo, tree)
	local blen = buffer:len()
	if blen < 4 then return end

	local dir = resolve_ploam_dir(pinfo)
	local onu_id_r = buffer(0, 2)
	local msg_id_r = buffer(2, 1)
	local seq_no_r = buffer(3, 1)
	local onu_id = onu_id_r:uint()
	local msg_id = msg_id_r:uint()
	local seq_no = seq_no_r:uint()

	local msg_table = (dir == "US") and xgs_us_msg_names or xgs_ds_msg_names
	local msg_name = msg_table[msg_id] or string.format("Unknown (0x%02x)", msg_id)
	local onu_str = (onu_id == 0x03ff) and "Broadcast (0x03FF)" or tostring(onu_id)

	pinfo.cols.protocol = "XGSPON-PLOAM"
	local subtree = tree:add(xgspon_ploam, buffer())
	subtree:add(fx.onu_id, onu_id_r):append_text(onu_id == 0x03ff and " (Broadcast)" or "")
	subtree:add(fx.msg_id, msg_id_r):append_text(" (" .. msg_name .. ", " .. dir .. ")")
	subtree:add(fx.seq_no, seq_no_r)

	local detail = ""
	if blen >= 40 then
		local content = buffer(4, 36)
		local ctree = subtree:add(fx.content, content)
		if dir == "DS" then
			if msg_id == 0x01 then -- Burst_Profile
				local pctl = content(0, 1):uint()
				local pver = content(0, 1):bitfield(0, 4)
				local pidx = content(0, 1):bitfield(6, 2)
				local fec = content(1, 1):bitfield(7, 1)
				local delim_len = content(2, 1):uint()
				local pre_len = content(11, 1):uint()
				ctree:add(content(0, 1), string.format("Profile Control: 0x%02x (ver=%d, idx=%d)", pctl, pver, pidx))
				ctree:add(content(1, 1), string.format("US FEC: %s", fec == 1 and "Enabled" or "Disabled"))
				ctree:add(content(2, 1), "Delimiter Length: " .. delim_len)
				ctree:add(content(3, 8), "Delimiter: 0x" .. tostring(content(3, 8)))
				ctree:add(content(11, 1), "Preamble Length: " .. pre_len)
				ctree:add(content(12, 8), "Preamble: 0x" .. tostring(content(12, 8)))
				detail = string.format("idx=%d ver=%d fec=%d", pidx, pver, fec)
			elseif msg_id == 0x03 then -- Assign_ONU-ID
				local assigned = content(0, 2):uint()
				local sn = format_pon_sn(content(2, 8))
				ctree:add(content(0, 2), "Assigned ONU-ID: " .. assigned)
				ctree:add(fx.sn, content(2, 8), sn)
				detail = string.format("ONU-ID=%d SN=%s", assigned, sn)
			elseif msg_id == 0x04 then -- Ranging_Time
				local opt = content(0, 1):uint()
				local eqd = content(1, 4):uint()
				ctree:add(content(0, 1), string.format("Options: 0x%02x", opt))
				ctree:add(content(1, 4), "Equalization Delay: " .. eqd)
				detail = string.format("EqD=%u", eqd)
			elseif msg_id == 0x06 then -- Disable_Serial_Number
				local mode = content(0, 1):uint()
				local sn = format_pon_sn(content(1, 8))
				ctree:add(content(0, 1), string.format("Control: 0x%02x", mode))
				ctree:add(fx.sn, content(1, 8), sn)
				detail = string.format("mode=0x%02x SN=%s", mode, sn)
			elseif msg_id == 0x0a then -- Assign_Alloc-ID
				local alloc_id = content(0, 2):uint()
				local atype = content(2, 1):uint()
				ctree:add(content(0, 2), "Alloc-ID: " .. alloc_id)
				ctree:add(content(2, 1), string.format("Type: 0x%02x", atype))
				detail = string.format("Alloc-ID=%d type=0x%02x", alloc_id, atype)
			elseif msg_id == 0x0d then -- Key_Control
				local ctrl = content(0, 1):uint()
				local kidx = content(1, 1):uint()
				local klen = content(2, 1):uint()
				ctree:add(content(0, 1), string.format("Control Flag: %d (%s)", ctrl, ctrl == 0 and "New Key" or "Confirm"))
				ctree:add(content(1, 1), "Key Index: " .. kidx)
				ctree:add(content(2, 1), "Key Length: " .. klen)
				detail = string.format("ctrl=%d idx=%d len=%d", ctrl, kidx, klen)
			end
		else
			if msg_id == 0x01 then -- Serial_Number_ONU
				local sn = format_pon_sn(content(0, 8))
				local rdelay = content(8, 4):uint()
				ctree:add(fx.sn, content(0, 8), sn)
				ctree:add(content(8, 4), "Random Delay: " .. rdelay)
				detail = string.format("SN=%s delay=%u", sn, rdelay)
			elseif msg_id == 0x02 then -- Registration
				ctree:add(content(0, 36), "Registration ID: 0x" .. tostring(content(0, 36)))
				detail = "Registration_ID"
			elseif msg_id == 0x05 then -- Key_Report
				local rtype = content(0, 1):uint()
				local kidx = content(1, 1):uint()
				local frag = content(2, 1):uint()
				ctree:add(content(0, 1), string.format("Report Type: %d (%s)", rtype, rtype == 0 and "New Key" or "Existing Key"))
				ctree:add(content(1, 1), "Key Index: " .. kidx)
				ctree:add(content(2, 1), "Fragment No: " .. frag)
				ctree:add(content(3, 16), "Key Fragment: 0x" .. tostring(content(3, 16)))
				detail = string.format("type=%d idx=%d frag=%d", rtype, kidx, frag)
			elseif msg_id == 0x09 then -- Acknowledgment
				local code = content(0, 1):uint()
				ctree:add(content(0, 1), "Completion Code: " .. code)
				detail = string.format("code=%d", code)
			end
		end
	end

	local arrow = (dir == "US") and "ONU<" or "OLT>"
	local info = string.format("%s %-22s ONU=%s Seq=%d%s", arrow, msg_name, onu_str, seq_no, detail ~= "" and (" " .. detail) or "")
	pinfo.cols.info:set(info)
	subtree:append_text(", " .. info)
end

-- ============================================================================
-- EPON OAM Dissector (IEEE 802.3ah Slow Protocol 0x03)
-- ============================================================================
local epon_oam_codes = {
	[0x00] = "Information",
	[0x01] = "Event Notification",
	[0x02] = "Variable Request",
	[0x03] = "Variable Response",
	[0x04] = "Loopback Control",
	[0xfe] = "Organization Specific",
}

local fe = epon_oam.fields
fe.subtype = ProtoField.uint8("xpon_epon_oam.subtype", "Subtype", base.HEX)
fe.flags   = ProtoField.uint16("xpon_epon_oam.flags", "Flags", base.HEX)
fe.code    = ProtoField.uint8("xpon_epon_oam.code", "Code", base.HEX, epon_oam_codes)
fe.data    = ProtoField.bytes("xpon_epon_oam.data", "OAMPDU Data")

function epon_oam.dissector(buffer, pinfo, tree)
	local blen = buffer:len()
	if blen < 4 then return end
	local dir = resolve_ploam_dir(pinfo)
	local sub = buffer(0, 1):uint()
	local flg = buffer(1, 2):uint()
	local code = buffer(3, 1):uint()
	local cname = epon_oam_codes[code] or string.format("Unknown (0x%02x)", code)

	pinfo.cols.protocol = "EPON-OAM"
	local subtree = tree:add(epon_oam, buffer())
	subtree:add(fe.subtype, buffer(0, 1))
	subtree:add(fe.flags, buffer(1, 2))
	subtree:add(fe.code, buffer(3, 1))
	if blen > 4 then
		subtree:add(fe.data, buffer(4))
	end
	local arrow = (dir == "US") and "ONU<" or "OLT>"
	local info = string.format("%s %-20s Flags=0x%04x (%d B)", arrow, cname, flg, blen)
	pinfo.cols.info:set(info)
	subtree:append_text(", " .. info)
end

-- ============================================================================
-- Top-level xpon-diag Monitor Header Dissector (EtherType 0x88B5)
-- ============================================================================
local frame_types = {
	[1] = "GPON PLOAM",
	[2] = "XGS-PON PLOAM",
	[3] = "OMCI",
	[4] = "EPON OAM",
}

local fd = xpon_diag.fields
fd.magic     = ProtoField.string("xpon_diag.magic", "Magic")
fd.version   = ProtoField.uint8("xpon_diag.version", "Version", base.DEC)
fd.type      = ProtoField.uint8("xpon_diag.type", "Frame Type", base.DEC, frame_types)
fd.flags     = ProtoField.uint8("xpon_diag.flags", "Flags", base.HEX)
fd.flag_tx   = ProtoField.uint8("xpon_diag.flags.tx", "Direction", base.DEC, { [0] = "RX (Downstream)", [1] = "TX (Upstream)" }, 0x01)
fd.flag_fake = ProtoField.uint8("xpon_diag.flags.faked", "Faked Response", base.DEC, { [0] = "No", [1] = "Yes" }, 0x02)
fd.flag_ext  = ProtoField.uint8("xpon_diag.flags.extended", "Extended OMCI", base.DEC, { [0] = "No", [1] = "Yes" }, 0x04)
fd.port      = ProtoField.uint16("xpon_diag.port", "Port (ONU-ID / GEM Port / LLID)", base.DEC_HEX)
fd.device_id = ProtoField.uint32("xpon_diag.device_id", "xPON Device ID", base.DEC)

function xpon_diag.dissector(buffer, pinfo, tree)
	local blen = buffer:len()
	if blen < 8 then return end

	pinfo.private["xpon_diag.dir"] = nil
	pinfo.private["xpon_diag.faked"] = nil

	-- Check v2 header: 12 bytes starting with magic "XP" (0x58, 0x50) and version == 2
	if blen >= 12 and buffer(0, 1):uint() == 0x58 and buffer(1, 1):uint() == 0x50 and buffer(2, 1):uint() == 2 then
		local magic_r = buffer(0, 2)
		local ver_r   = buffer(2, 1)
		local typ_r   = buffer(3, 1)
		local flg_r   = buffer(4, 1)
		local port_r  = buffer(6, 2)
		local devid_r = buffer(8, 4)

		local typ   = typ_r:uint()
		local flg   = flg_r:uint()
		local port  = port_r:uint()
		local devid = devid_r:uint()
		local is_tx = (flg_r:bitfield(7, 1) == 1)
		local is_faked = (flg_r:bitfield(6, 1) == 1)

		pinfo.private["xpon_diag.dir"] = is_tx and "US" or "DS"
		pinfo.private["xpon_diag.faked"] = is_faked and "1" or "0"

		local typ_name = frame_types[typ] or string.format("Unknown (%d)", typ)
		local port_label = (typ == 3) and "GEM Port" or ((typ == 4) and "LLID" or "ONU-ID")
		local dir_str = is_tx and "TX" or "RX"

		pinfo.cols.protocol = "xPON-Diag"
		local subtree = tree:add(
			xpon_diag,
			buffer(0, 12),
			string.format("xPON Diagnostics Monitor v2, %s %s, %s: %d, DevID: %d%s",
				dir_str, typ_name, port_label, port, devid, is_faked and " [FAKED]" or "")
		)
		subtree:add(fd.magic, magic_r)
		subtree:add(fd.version, ver_r)
		subtree:add(fd.type, typ_r)
		local ftree = subtree:add(fd.flags, flg_r)
		ftree:add(fd.flag_tx, flg_r)
		ftree:add(fd.flag_fake, flg_r)
		ftree:add(fd.flag_ext, flg_r)
		subtree:add(fd.port, port_r):append_text(" (" .. port_label .. ")")
		subtree:add(fd.device_id, devid_r)

		local payload = buffer(12):tvb()
		if typ == 1 then
			gpon_ploam.dissector(payload, pinfo, tree)
		elseif typ == 2 then
			xgspon_ploam.dissector(payload, pinfo, tree)
		elseif typ == 3 then
			omciproto.dissector(payload, pinfo, tree)
		elseif typ == 4 then
			epon_oam.dissector(payload, pinfo, tree)
		else
			pinfo.cols.info:set(string.format("Unknown xpon-diag type %d (%d bytes)", typ, payload:len()))
		end
		return
	end

	-- Check legacy v1 header: version==1, type in 1..3, devid < 64
	local ver   = buffer(0, 1):uint()
	local typ   = buffer(1, 1):uint()
	local port  = buffer(2, 2):uint()
	local devid = buffer(4, 4):uint()
	if ver == 1 and typ >= 1 and typ <= 3 and devid < 64 then
		local typ_name = frame_types[typ] or string.format("Unknown (%d)", typ)
		local port_label = (typ == 3) and "GEM Port" or "ONU-ID"
		pinfo.cols.protocol = "xPON-Diag"
		local subtree = tree:add(
			xpon_diag,
			buffer(0, 8),
			string.format("xPON Diagnostics Monitor v1, Type: %s, %s: %d, DevID: %d", typ_name, port_label, port, devid)
		)
		subtree:add(fd.version, buffer(0, 1))
		subtree:add(fd.type, buffer(1, 1))
		subtree:add(fd.port, buffer(2, 2)):append_text(" (" .. port_label .. ")")
		subtree:add(fd.device_id, buffer(4, 4))

		local payload = buffer(8):tvb()
		if typ == 1 then
			gpon_ploam.dissector(payload, pinfo, tree)
		elseif typ == 2 then
			xgspon_ploam.dissector(payload, pinfo, tree)
		elseif typ == 3 then
			omciproto.dissector(payload, pinfo, tree)
		end
		return
	end

	-- Fallback: raw OMCI PDU over EtherType 0x88B5 (omcilog2pcap / omcipcap / xpon-diag pcap)
	if blen >= 10 then
		local dev_id_byte = buffer(3, 1):uint()
		if dev_id_byte == 0x0a or dev_id_byte == 0x0b then
			omciproto.dissector(buffer, pinfo, tree)
			return
		end
	end

	pinfo.cols.protocol = "xPON-Diag"
	pinfo.cols.info:set(string.format("Unrecognized 0x88B5 payload (%d bytes)", blen))
end

-- Register on EtherType 0x88B5 (ETH_P_802_EX1)
local ether_table = DissectorTable.get("ethertype")
ether_table:add(0x88b5, xpon_diag)
