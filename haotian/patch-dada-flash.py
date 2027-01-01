from pathlib import Path
import sys

p = Path(sys.argv[1])
src = p.read_text()
if 'MCA_BATTERY_RESISTANCE_UOHM' in src:
    sys.exit(0)
start = src.index('int qti_battery_charger_get_prop(const char *name,')
end = src.index('EXPORT_SYMBOL(qti_battery_charger_get_prop);', start)
fn = src[start:end]
anchor = '\tbcdev = power_supply_get_drvdata(psy);'
if fn.count(anchor) != 1:
    raise SystemExit('Unexpected QTI battery getter')
decl = '''#define MCA_BATTERY_RESISTANCE_UOHM 100000
static const struct power_supply_desc batt_psy_desc;

'''
guard = '''\t/* MCA owns battery; its drvdata is not a battery_chg_dev. */
\tif (prop_id == BATTERY_RESISTANCE && !strcmp(name, "battery") &&
\t    psy->desc != &batt_psy_desc) {
\t\trc = -ENODEV;
\t\tif (psy->dev.parent && of_device_is_compatible(
\t\t\t    psy->dev.parent->of_node, "mca,business_battery")) {
\t\t\t*val = MCA_BATTERY_RESISTANCE_UOHM;
\t\t\trc = 0;
\t\t}
\t\tpower_supply_put(psy);
\t\treturn rc;
\t}

'''
fn = fn.replace('if (prop_id >=', 'if (!name || !val || prop_id >=', 1)
p.write_text(src[:start] + decl + fn.replace(anchor, guard + anchor) + src[end:])
