/* SPDX-License-Identifier: GPL-2.0-only */
/* OnePlus SM8850 sa_sysfs.c UX hints, scoped to ART's shared descriptor.
 * Only the observed system_server GC request reaches Xiaomi VIP.
 */
#define UX_SET 0x80
#define UX_RESET 0x100
#define UX_PRIO_SET 0x200
#define UX_LISTPICK 8
#define UX_SWIFT 0x4000
#define UX_TYPES (UX_SWIFT | 0xf)
#define UX_PRIO 0xff000000U

static int ux_parse(const char *s, int args[3])
{
	int i;

	if (*s++ != 'p' || *s++ != ' ')
		return -EINVAL;
	for (i = 0; i < 3; i++) {
		int n = 0;

		if (*s < '0' || *s > '9')
			return -EINVAL;
		do {
			int digit = *s++ - '0';

			if (n > (INT_MAX - digit) / 10)
				return -EINVAL;
			n = n * 10 + digit;
		} while (*s >= '0' && *s <= '9');
		args[i] = n;
		if (i < 2 && *s++ != ' ')
			return -EINVAL;
	}
	return *s && (*s != '\n' || s[1]) ? -EINVAL : 0;
}

static int ux_update(int old, int cmd)
{
	int types = cmd & UX_TYPES, priority = old & UX_PRIO;

	if (cmd < 0 || cmd & ~(UX_TYPES | UX_PRIO | UX_SET | UX_RESET | UX_PRIO_SET) ||
	    ((cmd & UX_SET) && (cmd & UX_RESET)))
		return -EINVAL;
	if (cmd & UX_PRIO_SET)
		priority = cmd & UX_PRIO;
	if (!(cmd & UX_RESET)) {
		if (cmd & UX_SET)
			types = types ? types | (old & UX_TYPES) : 0;
		else if (cmd & UX_PRIO_SET) {
			if (!(old & UX_TYPES))
				return -EINVAL;
			types = old & UX_TYPES;
		} else if (types) {
			types = old & UX_TYPES & ~types;
		}
	}
	return types | priority | (old & UX_SWIFT);
}

#ifdef __KERNEL__
#include <linux/compat.h>
#include <linux/slab.h>
#include <linux/uaccess.h>
#include <linux/workqueue.h>

extern int dada_art_gc_hint(struct task_struct *p, bool enable);

#define UX_GET _IOR(0x27, 0, int[2])
#define UX_PUT _IOW(0x27, 1, int[3])

struct ux_session {
	struct pid *owner;
	struct mutex lock;
	struct flag_entry hints[64];
	struct task_struct *gc;
	struct delayed_work expiry;
};

/* Serialize the one ART GC owner across descriptors. */
static DEFINE_MUTEX(gc_lock);
static struct ux_session *gc_owner;

static void ux_gc_end(struct ux_session *session)
{
	if (gc_owner != session)
		return;
	dada_art_gc_hint(session->gc, false);
	put_task_struct(session->gc);
	WRITE_ONCE(session->gc, NULL);
	gc_owner = NULL;
}

static void ux_gc_expire(struct work_struct *work)
{
	struct ux_session *session = container_of(to_delayed_work(work),
						  struct ux_session, expiry);

	mutex_lock(&gc_lock);
	ux_gc_end(session);
	mutex_unlock(&gc_lock);
}

static int ux_gc_apply(struct ux_session *session, struct task_struct *task,
		       int cmd, int state)
{
	char name[TASK_COMM_LEN];
	int ret = 0;

	if (!uid_eq(current_euid(), KUIDT_INIT(1000)) ||
	    !uid_eq(current_uid(), KUIDT_INIT(1000)))
		return 0;
	if (!(state & UX_LISTPICK)) {
		if (READ_ONCE(session->gc) == task) {
			cancel_delayed_work_sync(&session->expiry);
			mutex_lock(&gc_lock);
			ux_gc_end(session);
			mutex_unlock(&gc_lock);
		}
		return 0;
	}
	if (cmd != (UX_SET | UX_LISTPICK) || task != current)
		return 0;
	get_task_comm(name, current->group_leader);
	if (strcmp(name, "system_server"))
		return 0;
	get_task_comm(name, current);
	if (strcmp(name, "HeapTaskDaemon"))
		return 0;
	mutex_lock(&gc_lock);
	if (!gc_owner) {
		ret = dada_art_gc_hint(task, true);
		if (!ret) {
			get_task_struct(task);
			WRITE_ONCE(session->gc, task);
			gc_owner = session;
			/* Fall back to delayed release if ART misses CancelUx. */
			if (!schedule_delayed_work(&session->expiry, msecs_to_jiffies(16)))
				ux_gc_end(session);
		}
	}
	mutex_unlock(&gc_lock);
	return ret;
}

static bool ux_client(void)
{
	unsigned int app = __kuid_val(current_uid()) % 100000;

	return app == 1000 || (app >= 10000 && app <= 19999);
}

static int ux_open(struct inode *inode, struct file *file)
{
	struct ux_session *session;

	if (!ux_client())
		return -EPERM;
	session = kzalloc(sizeof(*session), GFP_KERNEL_ACCOUNT);
	if (!session)
		return -ENOMEM;
	session->owner = get_pid(task_tgid(current));
	mutex_init(&session->lock);
	INIT_DELAYED_WORK(&session->expiry, ux_gc_expire);
	file->private_data = session;
	return 0;
}

static int ux_release(struct inode *inode, struct file *file)
{
	struct ux_session *session = file->private_data;

	cancel_delayed_work_sync(&session->expiry);
	mutex_lock(&gc_lock);
	ux_gc_end(session);
	mutex_unlock(&gc_lock);
	put_pid(session->owner);
	kfree(session);
	return 0;
}

static int ux_access(struct file *file, int args[3], bool set)
{
	struct ux_session *session = file->private_data;
	struct flag_entry *slot = NULL;
	struct task_struct *task;
	int ret = -EPERM, old = 0;
	unsigned int i;

	if (!ux_client() || session->owner != task_tgid(current))
		return -EPERM;
	if (args[0] != task_tgid_vnr(current) || args[1] <= 0)
		return -EINVAL;
	task = lookup_thread(args[1]);
	if (!task)
		return -ESRCH;
	if ((task->flags & PF_KTHREAD) || !same_thread_group(current, task) ||
	    !uid_eq(task_uid(task), current_uid()))
		goto out;
	mutex_lock(&session->lock);
	for (i = 0; i < ARRAY_SIZE(session->hints); i++) {
		struct flag_entry *entry = &session->hints[i];

		if (entry->tid == task->pid) {
			slot = entry;
			if (entry->start == task->start_boottime)
				old = entry->value;
			break;
		}
		if (!entry->value)
			slot = entry;
	}
	ret = set ? ux_update(old, args[2]) : old;
	if (set && ret >= 0) {
		if (slot) {
			int err = ux_gc_apply(session, task, args[2], ret);

			if (err)
				ret = err;
			else
				*slot = (struct flag_entry){ task->pid, task->start_boottime, ret };
		} else if (ret)
			ret = -ENOSPC;
	}
	mutex_unlock(&session->lock);
out:
	put_task_struct(task);
	return ret;
}

static ssize_t ux_write(struct file *file, const char __user *buf, size_t count, loff_t *pos)
{
	char text[40];
	int args[3], ret;

	if (!count || count >= sizeof(text))
		return -EINVAL;
	if (copy_from_user(text, buf, count))
		return -EFAULT;
	text[count] = 0;
	if (memchr(text, 0, count) || ux_parse(text, args))
		return -EINVAL;
	ret = ux_access(file, args, true);
	if (ret < 0)
		return ret;
	return count;
}

static long ux_ioctl(struct file *file, unsigned int cmd, unsigned long arg)
{
	int args[3] = {};

	if (cmd != UX_GET && cmd != UX_PUT)
		return -ENOTTY;
	if (copy_from_user(args, (void __user *)arg, _IOC_SIZE(cmd)))
		return -EFAULT;
	return ux_access(file, args, cmd == UX_PUT);
}

#ifdef CONFIG_COMPAT
static long ux_compat_ioctl(struct file *file, unsigned int cmd, unsigned long arg)
{
	return ux_ioctl(file, cmd, (unsigned long)compat_ptr(arg));
}
#endif

static const struct proc_ops ux_ops = {
	.proc_open = ux_open,
	.proc_release = ux_release,
	.proc_write = ux_write,
	.proc_ioctl = ux_ioctl,
#ifdef CONFIG_COMPAT
	.proc_compat_ioctl = ux_compat_ioctl,
#endif
};
#endif
