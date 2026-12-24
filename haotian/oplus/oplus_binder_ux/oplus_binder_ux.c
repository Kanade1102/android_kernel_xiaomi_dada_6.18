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
#define ALLOW_CURRENT_TASK_PID 1
#include "../oplus_sched_assist/task_flags.h"

/*
 * Matches libSchedAssistExtImpl.so binderSetThreadUxFlagByIoctl().
 * The command encodes size 0x7a, but the caller only initializes two s32
 * fields (tid, flag) on the stack, so copy strictly sizeof(req).
 */
#define BINDER_UX_IOCTL_SET_FLAG 0x407a6900U
#define BINDER_UX_IOCTL_FLAG_MAX 2

struct binder_ux_ioctl_arg {
	s32 tid;
	s32 flag;
};

static long binder_ux_ioctl(struct file *file, unsigned int cmd, unsigned long arg)
{
	struct binder_ux_ioctl_arg req;

	if (cmd != BINDER_UX_IOCTL_SET_FLAG)
		return -ENOTTY;
	if (copy_from_user(&req, (const void __user *)arg, sizeof(req)))
		return -EFAULT;
	if (req.flag < 0 || req.flag > BINDER_UX_IOCTL_FLAG_MAX)
		return -EINVAL;
	return apply_task_flag(file, req.tid, req.flag, true);
}

static const struct proc_ops binder_ux_ops = {
	.proc_read = flag_read,
	.proc_write = flag_write,
	.proc_ioctl = binder_ux_ioctl,
#ifdef CONFIG_COMPAT
	.proc_compat_ioctl = binder_ux_ioctl,
#endif
	.proc_lseek = default_llseek,
};

static struct proc_dir_entry *binder_dir;

static int __init binder_ux_init(void)
{
	binder_dir = proc_mkdir("oplus_binder", NULL);
	if (!binder_dir)
		return -ENOMEM;
	if (!proc_create("ux_flag", 0666, binder_dir, &binder_ux_ops)) {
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
