// SPDX-License-Identifier: GPL-2.0-only
#include <linux/kernel_stat.h>
#include <linux/math64.h>
#include <linux/module.h>
#include <linux/proc_fs.h>
#include <linux/seq_file.h>

static DEFINE_SPINLOCK(sample_lock);
static u64 prev_busy, prev_total;
static unsigned int last_load;

static unsigned int sample_load(void)
{
	u64 busy = 0, idle = 0, total;
	unsigned int cpu, load;

	spin_lock(&sample_lock);
	for_each_possible_cpu(cpu) {
		const u64 *t = kcpustat_cpu(cpu).cpustat;

		busy += READ_ONCE(t[CPUTIME_USER]) + READ_ONCE(t[CPUTIME_NICE]) +
			READ_ONCE(t[CPUTIME_SYSTEM]) + READ_ONCE(t[CPUTIME_IRQ]) +
			READ_ONCE(t[CPUTIME_SOFTIRQ]) + READ_ONCE(t[CPUTIME_STEAL]);
		idle += READ_ONCE(t[CPUTIME_IDLE]) + READ_ONCE(t[CPUTIME_IOWAIT]);
	}
	total = busy + idle;
	if (total > prev_total && busy >= prev_busy)
		last_load = min_t(u64, 100, div64_u64((busy - prev_busy) * 100,
						     total - prev_total));
	prev_total = total;
	prev_busy = busy;
	load = last_load;
	spin_unlock(&sample_lock);
	return load;
}

static int loading_show(struct seq_file *m, void *unused)
{
	seq_printf(m, "cur_cpuloading: %u\ncur_cpu_ctrl: true\n"
		   "cur_cpu_logon: false\ncur_cpu_trig: false\n", sample_load());
	return 0;
}

static struct proc_dir_entry *health;

static int __init health_init(void)
{
	health = proc_mkdir("oplus_healthinfo", NULL);
	if (!health)
		return -ENOMEM;
	sample_load();
	if (!proc_create_single("cpu_loading", 0444, health, loading_show)) {
		proc_remove(health);
		return -ENOMEM;
	}
	return 0;
}

static void __exit health_exit(void)
{
	proc_remove(health);
}
module_init(health_init);
module_exit(health_exit);
MODULE_LICENSE("GPL");
