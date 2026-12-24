/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef DADA_TASK_FLAGS_H
#define DADA_TASK_FLAGS_H
#include <linux/cred.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/pid.h>
#include <linux/proc_fs.h>
#include <linux/sched/signal.h>
#include <linux/sched/task.h>
#include <linux/threads.h>

/* Private to each module; never claim Xiaomi's task or Binder OEM fields. */
struct flag_entry {
	pid_t tid;
	u64 start;
	unsigned long value;
};
static struct flag_entry flags[256];
static DEFINE_MUTEX(flag_lock);
static unsigned int next_slot;
static pid_t selected;
static u64 selected_start;


static struct task_struct *lookup_thread(int tid)
{
	struct task_struct *task;

	rcu_read_lock();
	task = find_task_by_vpid(tid);
	if (task)
		get_task_struct(task);
	rcu_read_unlock();
	return task;
}

static struct flag_entry *find_entry(struct task_struct *task)
{
	unsigned int i;

	for (i = 0; i < ARRAY_SIZE(flags); i++)
		if (flags[i].tid == task->pid && flags[i].start == task->start_boottime)
			return &flags[i];
	return NULL;
}

static bool can_access_task(struct file *file, struct task_struct *task)
{
	if (task->tgid == current->tgid)
		return true;
	if (pde_data(file_inode(file)))
		return false;
	return uid_eq(current_euid(), GLOBAL_ROOT_UID) ||
		uid_eq(current_euid(), KUIDT_INIT(1000));
}

static int apply_task_flag(struct file *file, int tid, int value, bool set)
{
	struct task_struct *task;
	struct flag_entry *entry;

#ifdef ALLOW_CURRENT_TASK_PID
	if (tid == -1) {
		task = current;
		get_task_struct(task);
	} else
#endif
	{
		if (tid <= 0 || tid > PID_MAX_DEFAULT)
			return -EINVAL;
		task = lookup_thread(tid);
		if (!task)
			return -ESRCH;
	}
	if (set && !valid_flag(value)) {
		put_task_struct(task);
		return -EINVAL;
	}
	if ((task->flags & PF_KTHREAD) ||
	    !can_access_task(file, task)) {
		put_task_struct(task);
		return -EPERM;
	}
	mutex_lock(&flag_lock);
	if (set) {
		entry = find_entry(task);
		if (!entry) {
			entry = &flags[next_slot++ % ARRAY_SIZE(flags)];
			*entry = (struct flag_entry){ .tid = task->pid, .start = task->start_boottime };
		}
		entry->value = update_flag(entry->value, value);
	} else {
		selected = task->pid;
		selected_start = task->start_boottime;
	}
	mutex_unlock(&flag_lock);
	put_task_struct(task);
	return 0;
}

static ssize_t flag_write(struct file *file, const char __user *buf,
			  size_t count, loff_t *pos)
{
	char input[64], *args, *arg;
	int tid, value = 0, ret;
	bool set;

	if (!count || count >= sizeof(input))
		return -EINVAL;
	if (copy_from_user(input, buf, count))
		return -EFAULT;
	if (memchr(input, 0, count))
		return -EINVAL;
	input[count] = 0;
	args = strim(input);
	set = args[0] == 'p';
	if ((!set && args[0] != 'r') || args[1] != ' ')
		return -EINVAL;
	args = skip_spaces(args + 2);
	arg = strsep(&args, " \t");
	if (kstrtoint(arg, 10, &tid))
		return -EINVAL;
	if (set && (!args || kstrtoint(skip_spaces(args), 10, &value)))
		return -EINVAL;
	if (!set && args)
		return -EINVAL;
	ret = apply_task_flag(file, tid, value, set);
	if (ret)
		return ret;
	return count;
}

static ssize_t flag_read(struct file *file, char __user *buf, size_t count, loff_t *pos)
{
	struct task_struct *task;
	struct flag_entry *entry;
	char output[128], comm[TASK_COMM_LEN];
	int len;

	mutex_lock(&flag_lock);
	task = lookup_thread(selected);
	if (!task || task->start_boottime != selected_start ||
	    !can_access_task(file, task)) {
		len = scnprintf(output, sizeof(output), "%s", MISSING_TASK);
	} else {
		entry = find_entry(task);
		get_task_comm(comm, task);
		len = scnprintf(output, sizeof(output), "comm=%s pid=%d tgid=%d " FLAG_FORMAT "\n",
				comm, task->pid, task->tgid, FLAG_VALUE(entry ? entry->value : 0UL));
	}
	if (task)
		put_task_struct(task);
	mutex_unlock(&flag_lock);
	return simple_read_from_buffer(buf, count, pos, output, len);
}

static const struct proc_ops __maybe_unused flag_ops = {
	.proc_read = flag_read,
	.proc_write = flag_write,
	.proc_lseek = default_llseek,
};

static inline bool system_node(struct proc_dir_entry *dir, const char *name, const struct proc_ops *ops)
{
	struct proc_dir_entry *node = proc_create(name, 0664, dir, ops);

	if (!node)
		return false;
	proc_set_user(node, KUIDT_INIT(1000), KGIDT_INIT(1000));
	return true;
}
#endif
