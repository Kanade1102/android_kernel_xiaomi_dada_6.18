import sys
from pathlib import Path

root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path('/k/port/src')

panel_headers = sorted(root.rglob('display-drivers/msm/dsi/dsi_panel.h'))
panel_sources = sorted(root.rglob('display-drivers/msm/dsi/dsi_panel.c'))
display_sources = sorted(root.rglob('display-drivers/msm/dsi/dsi_display.c'))
if not panel_headers or not panel_sources or not display_sources:
    raise SystemExit(f'Missing display-drivers DSI sources under {root}')

# 1. dsi_panel.h: add mi_status_offset_cmd / mi_status_after_cmd and tx helper prototype.
h_field_anchor = '\tstruct dsi_panel_cmd_set status_cmd;\n'
h_field_add = (
    '\tstruct dsi_panel_cmd_set status_cmd;\n'
    '\tstruct dsi_panel_cmd_set mi_status_offset_cmd;\n'
    '\tstruct dsi_panel_cmd_set mi_status_after_cmd;\n'
)
h_proto_anchor = '#endif /* _DSI_PANEL_H_ */'
h_proto_add = (
    'int dsi_panel_tx_esd_cmd_set(struct dsi_panel *panel,\n'
    '\t\tstruct dsi_panel_cmd_set *cmd_set);\n'
    '#endif /* _DSI_PANEL_H_ */'
)
for path in panel_headers:
    text = path.read_text(encoding='utf-8')
    if 'mi_status_offset_cmd' in text:
        continue
    if text.count(h_field_anchor) != 1 or text.count(h_proto_anchor) != 1:
        raise SystemExit(f'Unexpected dsi_panel.h anchors in {path}')
    text = text.replace(h_field_anchor, h_field_add, 1)
    text = text.replace(h_proto_anchor, h_proto_add, 1)
    path.write_text(text, encoding='utf-8')

# 2. dsi_panel.c: parse optional mi,mdss-dsi-panel-status-{offset,after}-command and add tx helper.
c_func_anchor = 'int dsi_panel_parse_esd_reg_read_configs(struct dsi_panel *panel)\n'
c_helpers = '''static void dsi_panel_parse_mi_esd_cmd_set(struct dsi_panel_cmd_set *cmd,
\t\tconst char *prop, const char *state_prop,
\t\tstruct dsi_parser_utils *utils)
{
\tu32 length = 0, packet_count = 0;
\tconst char *data, *state;

\tdata = utils->get_property(utils->data, prop, &length);
\tif (!data || !length)
\t\treturn;

\tif (dsi_panel_get_cmd_pkt_count(data, length, &packet_count) || !packet_count)
\t\treturn;

\tif (dsi_panel_alloc_cmd_packets(cmd, packet_count))
\t\treturn;

\tif (dsi_panel_create_cmd_packets(data, length, packet_count, cmd->cmds)) {
\t\tdsi_panel_dealloc_cmd_packets(cmd);
\t\tcmd->count = 0;
\t\treturn;
\t}

\tstate = utils->get_property(utils->data, state_prop, NULL);
\tif (state && !strcmp(state, "dsi_hs_mode"))
\t\tcmd->state = DSI_CMD_SET_STATE_HS;
\telse
\t\tcmd->state = DSI_CMD_SET_STATE_LP;
}

int dsi_panel_tx_esd_cmd_set(struct dsi_panel *panel,
\t\tstruct dsi_panel_cmd_set *cmd_set)
{
\tint i;
\tssize_t len;
\tstruct dsi_cmd_desc *cmds;

\tif (!panel || !cmd_set || !cmd_set->count)
\t\treturn 0;

\tcmds = cmd_set->cmds;
\tfor (i = 0; i < cmd_set->count; i++, cmds++) {
\t\tcmds->ctrl_flags = 0;
\t\tif (cmd_set->state == DSI_CMD_SET_STATE_LP)
\t\t\tcmds->msg.flags |= MIPI_DSI_MSG_USE_LPM;
\t\tlen = dsi_host_transfer_sub(panel->host, cmds, false);
\t\tif (len < 0) {
\t\t\tDSI_ERR("failed to set mi esd cmds, rc=%zd\\n", len);
\t\t\treturn (int)len;
\t\t}
\t\tif (cmds->post_wait_ms)
\t\t\tusleep_range(cmds->post_wait_ms * 1000,
\t\t\t\t     (cmds->post_wait_ms * 1000) + 10);
\t}
\treturn 0;
}

'''
c_parse_anchor = (
    '\tdsi_panel_parse_cmd_sets_sub(&esd_config->status_cmd,\n'
    '\t\t\t\tDSI_CMD_SET_PANEL_STATUS, utils);\n'
)
c_parse_add = (
    c_parse_anchor
    + '\tdsi_panel_parse_mi_esd_cmd_set(&esd_config->mi_status_offset_cmd,\n'
    + '\t\t\t"mi,mdss-dsi-panel-status-offset-command",\n'
    + '\t\t\t"mi,mdss-dsi-panel-status-offset-command-state", utils);\n'
    + '\tdsi_panel_parse_mi_esd_cmd_set(&esd_config->mi_status_after_cmd,\n'
    + '\t\t\t"mi,mdss-dsi-panel-status-after-command",\n'
    + '\t\t\t"mi,mdss-dsi-panel-status-after-command-state", utils);\n'
)
for path in panel_sources:
    text = path.read_text(encoding='utf-8')
    if 'dsi_panel_parse_mi_esd_cmd_set' in text:
        continue
    if text.count(c_func_anchor) != 1 or text.count(c_parse_anchor) != 1:
        raise SystemExit(f'Unexpected dsi_panel.c anchors in {path}')
    text = text.replace(c_func_anchor, c_helpers + c_func_anchor, 1)
    text = text.replace(c_parse_anchor, c_parse_add, 1)
    path.write_text(text, encoding='utf-8')

# 3. dsi_display.c: wrap dsi_display_status_reg_read with optional Xiaomi offset/after commands,
# send mi_status_after_cmd before i==1 (0x70) and accept actual < expected on byte 0 (0xf9) for o3_42_0d_0a.
d_helper_anchor = '#ifndef OPLUS_FEATURE_DISPLAY\nstatic bool dsi_display_validate_reg_read(struct dsi_panel *panel)\n'
d_helper_add = '''static inline bool dsi_panel_is_mi_o3_42_0d_0a(struct dsi_panel *panel)
{
\treturn panel && panel->panel_of_node &&
\t\tof_node_name_eq(panel->panel_of_node, "qcom,mdss_dsi_o3_42_0d_0a_dsc_cmd");
}

'''
d_val_anchor = (
    '\tfor (j = 0; j < config->groups; ++j) {\n'
    '\t\tfor (i = 0; i < len; ++i) {\n'
    '\t\t\tif (config->return_buf[i] !=\n'
    '\t\t\t\tconfig->status_value[group + i]) {\n'
)
d_val_replace = (
    '\tbool is_o3 = dsi_panel_is_mi_o3_42_0d_0a(panel);\n'
    '\tfor (j = 0; j < config->groups; ++j) {\n'
    '\t\tfor (i = 0; i < len; ++i) {\n'
    '\t\t\tbool bad = (is_o3 && i == 0)\n'
    '\t\t\t\t? (config->return_buf[i] >= config->status_value[group + i])\n'
    '\t\t\t\t: (config->return_buf[i] != config->status_value[group + i]);\n'
    '\t\t\tif (bad) {\n'
)
d_read_anchor = (
    '\tfor (i = 0; i < count; ++i) {\n'
    '\t\tmemset(config->status_buf, 0x0, SZ_4K);\n'
)
d_read_replace = (
    '\tfor (i = 0; i < count; ++i) {\n'
    '\t\tif (i == 1 && dsi_panel_is_mi_o3_42_0d_0a(panel) &&\n'
    '\t\t\tconfig->mi_status_after_cmd.count) {\n'
    '\t\t\trc = dsi_panel_tx_esd_cmd_set(panel, &config->mi_status_after_cmd);\n'
    '\t\t\tif (rc)\n'
    '\t\t\t\treturn rc;\n'
    '\t\t}\n'
    '\t\tmemset(config->status_buf, 0x0, SZ_4K);\n'
)
d_anchor = (
    '\tif (status_mode == ESD_MODE_REG_READ) {\n'
    '\t\trc = dsi_display_status_reg_read(dsi_display);\n'
)
d_replace = (
    '\tif (status_mode == ESD_MODE_REG_READ) {\n'
    '\t\tif (panel->esd_config.mi_status_offset_cmd.count)\n'
    '\t\t\tdsi_panel_tx_esd_cmd_set(panel, &panel->esd_config.mi_status_offset_cmd);\n'
    '\t\trc = dsi_display_status_reg_read(dsi_display);\n'
    '\t\tif (panel->esd_config.mi_status_after_cmd.count)\n'
    '\t\t\tdsi_panel_tx_esd_cmd_set(panel, &panel->esd_config.mi_status_after_cmd);\n'
)
for path in display_sources:
    text = path.read_text(encoding='utf-8')
    if 'dsi_panel_is_mi_o3_42_0d_0a' in text:
        continue
    if (text.count(d_helper_anchor) != 1 or text.count(d_val_anchor) != 1 or
            text.count(d_read_anchor) != 1 or text.count(d_anchor) != 1):
        raise SystemExit(f'Unexpected dsi_display.c anchors in {path}')
    text = text.replace(d_helper_anchor, d_helper_add + d_helper_anchor, 1)
    text = text.replace(d_val_anchor, d_val_replace, 1)
    text = text.replace(d_read_anchor, d_read_replace, 1)
    text = text.replace(d_anchor, d_replace, 1)
    path.write_text(text, encoding='utf-8')

print(f'Patched Xiaomi ESD offset/after cmd support in {len(display_sources)} display tree(s)')
