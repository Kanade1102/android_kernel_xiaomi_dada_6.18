// SPDX-License-Identifier: GPL-2.0-only
#include <linux/types.h>
#define FLAG_FORMAT "ux_flag=%d"
#define FLAG_VALUE(v) ((int)(v))
#define MISSING_TASK "Task not found\n"

static bool valid_flag(int v)
{
	return v >= 0;
}

static unsigned long update_flag(unsigned long old, int v)
{
	return v;
}
#include "../oplus_sched_assist/task_flags.h"

static struct proc_dir_entry *binder_dir;

static int __init binder_ux_init(void)
{
	binder_dir = proc_mkdir("oplus_binder", NULL);
	if (!binder_dir)
		return -ENOMEM;
	if (!proc_create("ux_flag", 0666, binder_dir, &flag_ops)) {
		proc_remove(binder_dir);
		return -ENOMEM;
	}
	return 0;
}

static void __exit binder_ux_exit(void)
{
	proc_remove(binder_dir);
}
module_init(binder_ux_init);
module_exit(binder_ux_exit);
MODULE_LICENSE("GPL");
