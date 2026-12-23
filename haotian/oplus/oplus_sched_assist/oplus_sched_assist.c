// SPDX-License-Identifier: GPL-2.0-only
#include <linux/bitops.h>
#define IM_FLAG_CLEAR 64
#define FLAG_FORMAT "im_flag=0x%08lx"
#define FLAG_VALUE(v) (v)
#define MISSING_TASK "Can not find task\n"

static bool valid_flag(int v)
{
	return (v >= 0 && v < 32) || (v >= IM_FLAG_CLEAR && v < IM_FLAG_CLEAR + 32);
}

static unsigned long update_flag(unsigned long old, int v)
{
	if (!v || v == IM_FLAG_CLEAR)
		return 0;
	if (v > IM_FLAG_CLEAR)
		return old & ~BIT(v - IM_FLAG_CLEAR);
	return old | BIT(v);
}
#include "task_flags.h"

#define SA_SCENE_OPT_SET BIT(7)
static atomic_t scene = ATOMIC_INIT(0);
static struct proc_dir_entry *scheduler_dir;
static bool own_group = true;

static ssize_t scene_write(struct file *file, const char __user *buf, size_t count, loff_t *pos)
{
	int val;

	if (!count || count > 12 || kstrtoint_from_user(buf, count, 10, &val) || val < 0)
		return -EINVAL;
	if (!val)
		atomic_set(&scene, 0);
	else if (val & SA_SCENE_OPT_SET)
		atomic_or(val & ~SA_SCENE_OPT_SET, &scene);
	else
		atomic_andnot(val, &scene);
	return count;
}

static ssize_t scene_read(struct file *file, char __user *buf, size_t count, loff_t *pos)
{
	char output[32];
	int len = scnprintf(output, sizeof(output), "scene=%d\n", atomic_read(&scene));

	return simple_read_from_buffer(buf, count, pos, output, len);
}

static const struct proc_ops scene_ops = {
	.proc_read = scene_read,
	.proc_write = scene_write,
	.proc_lseek = default_llseek,
};

static int __init assist_init(void)
{
	struct proc_dir_entry *dir;

	scheduler_dir = proc_mkdir("oplus_scheduler", NULL);
	if (!scheduler_dir)
		return -ENOMEM;
	dir = proc_mkdir("sched_assist", scheduler_dir);
	if (!dir || !system_node(dir, "sched_assist_scene", &scene_ops) ||
	    !system_node(dir, "im_flag", &flag_ops) ||
	    !proc_create_data("im_flag_app", 0666, dir, &flag_ops, &own_group)) {
		proc_remove(scheduler_dir);
		return -ENOMEM;
	}
	return 0;
}

static void __exit assist_exit(void)
{
	proc_remove(scheduler_dir);
}
module_init(assist_init);
module_exit(assist_exit);
MODULE_LICENSE("GPL");
