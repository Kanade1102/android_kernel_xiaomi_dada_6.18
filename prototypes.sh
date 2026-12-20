#!/usr/bin/env bash
set -eu
# Keep declarations beside their definitions, inside the same vendor #if guards.
perl -0777 -i -pe '
    s{^((?:unsigned int|int|void|bool|u32|long) (?:\*|__init |__exit )?(?:rsmc_\w+|smc_\w+|spi_read_data_valid|regist_model_x801|spi_recv_data_proc|sta|soc_\w+|sia91xx_\w+|sipa_\w+|get_one_available_chip_type|fs19xx_\w+|fsm_\w+|millet_\w+|judge_millet_freeze_switch|register_millet_hook|unregister_millet_hook|init_millet_subsystem|pkg_stat_show|find_and_clear_piduid|is_abnormal_powerup|camlog_send_message)\([^;{}#]*?\))([\t \r\n]*\{)}{
        my ($signature, $start, $offset) = ($1, $2, $-[0]);
        my $decl = "$signature;\n";
        my $before = substr($_, 0, $offset);
        ($before =~ /\Q$decl\E\z/ ? "" : $decl) . $signature . $start
    }gme;
' "$@"
