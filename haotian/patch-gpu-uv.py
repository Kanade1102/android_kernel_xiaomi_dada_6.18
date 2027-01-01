from pathlib import Path
from subprocess import run

sources = sorted(Path('/k/port/src').rglob('graphics-kernel/adreno.c'))
if not sources:
    raise SystemExit('Missing KGSL adreno.c')
parser = 'static int adreno_of_parse_pwrlevels(struct adreno_device *adreno_dev,'
opp = '\tadreno_build_opp_table(&device->pdev->dev, pwr);'
param = '''static unsigned int gpu_uv_steps = 1;
module_param(gpu_uv_steps, uint, 0444);
MODULE_PARM_DESC(gpu_uv_steps, "Shift GPU RPMh voltage corners down by N steps");

'''
shift = '''\tif (gpu_uv_steps && pwr->num_pwrlevels > 1) {
\t\tu32 i, last = pwr->num_pwrlevels - 1;

\t\tfor (i = 0; i < last; i++) {
\t\t\tu32 dst = i + min(gpu_uv_steps, last - i);
\t\t\tu32 new_v = pwr->pwrlevels[dst].voltage_level;

\t\t\tif (new_v && new_v < pwr->pwrlevels[i].voltage_level)
\t\t\t\tpwr->pwrlevels[i].voltage_level = new_v;
\t\t}
\t\tdev_info(device->dev, "dada GPU undervolt: shifted %u corner step(s)\\n",
\t\t\tgpu_uv_steps);
\t}

'''
for src in sources:
    text = src.read_text()
    if text.count(parser) != 1 or text.count(opp) != 1 or not (
            text.index(parser) < text.index(opp) < text.index('\n}', text.index(parser))):
        raise SystemExit(f'Unexpected power level parser in {src}')
    if 'gpu_uv_steps' not in text:
        src.write_text(text.replace(parser, param + parser).replace(opp, shift + opp))
    elif param + parser not in text or shift + opp not in text:
        raise SystemExit(f'Conflicting GPU undervolt patch in {src}')
    run(['grep', '-Fq', 'dada GPU undervolt:', src], check=True)
