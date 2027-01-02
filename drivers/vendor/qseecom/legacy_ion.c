// SPDX-License-Identifier: GPL-2.0-only
#include <linux/compat.h>
#include <linux/dma-buf.h>
#include <linux/atomic.h>
#include <linux/dma-heap.h>
#include <linux/file.h>
#include <linux/fs_struct.h>
#include <linux/miscdevice.h>
#include <linux/mnt_idmapping.h>
#include <linux/module.h>
#include <linux/namei.h>
#include <linux/printk.h>
#include <linux/munch_secure.h>
#include "ion.h"
#include "msm_ion.h"

/* Downstream tries the highest matching heap ID first. */
static const struct ion_heap_data heaps[] = {
	{ "qsecom", ION_HEAP_TYPE_DMA, ION_QSECOM_HEAP_ID },
	{ "user_contig", ION_HEAP_TYPE_DMA, ION_USER_CONTIG_HEAP_ID },
	{ "system", ION_HEAP_TYPE_SYSTEM, ION_SYSTEM_HEAP_ID },
	{ "camera", ION_HEAP_TYPE_CAMERA, ION_CAMERA_HEAP_ID },
	{ "qsecom_ta", ION_HEAP_TYPE_DMA, ION_QSECOM_TA_HEAP_ID },
#ifdef CONFIG_MUNCH_SECURE_PLAYBACK
	{ "secure_heap", ION_HEAP_TYPE_SYSTEM_SECURE, ION_SECURE_HEAP_ID },
#endif
};

static int ion_alloc_legacy(void __user *arg)
{
	struct ion_allocation_data a;
	struct dma_buf *buf;
	struct dma_heap *heap;
	int fd, ret = -ENODEV;
	unsigned int i;

	if (copy_from_user(&a, arg, sizeof(a)))
		return -EFAULT;
	if (!a.len || a.len > SIZE_MAX - (PAGE_SIZE - 1))
		return -EINVAL;
	if (a.flags & (ION_FLAG_SECURE | ION_FLAGS_CP_MASK)) {
		u32 cp = a.flags & ION_FLAGS_CP_MASK;

		if (!IS_ENABLED(CONFIG_MUNCH_SECURE_PLAYBACK) ||
		    !(a.heap_id_mask & BIT(ION_SECURE_HEAP_ID)) ||
		    (a.flags & ~(ION_FLAG_SECURE | ION_FLAG_CACHED | ION_FLAG_ALLOW_NON_CONTIG |
				 ION_FLAG_POOL_FORCE_ALLOC | ION_FLAG_CP_BITSTREAM |
				 ION_FLAG_CP_PIXEL | ION_FLAG_CP_NON_PIXEL)))
			return -EOPNOTSUPP;
		if (!is_power_of_2(cp))
			return -EINVAL;
		buf = munch_alloc_secure(a.len, MUNCH_BITSTREAM + __ffs(cp) -
					 __ffs(ION_FLAG_CP_BITSTREAM));
		if (IS_ERR(buf))
			return PTR_ERR(buf);
		goto install;
	}

	for (i = 0; i < ARRAY_SIZE(heaps); i++) {
		const char *name = heaps[i].name;

		if (!(a.heap_id_mask & BIT(heaps[i].heap_id)))
			continue;
		if (heaps[i].heap_id == ION_SECURE_HEAP_ID)
			return -EINVAL;
		/* Non-secure camera buffers use ordinary page-backed memory. */
		if (heaps[i].heap_id == ION_SYSTEM_HEAP_ID ||
		    heaps[i].heap_id == ION_CAMERA_HEAP_ID)
			name = a.flags & ION_FLAG_CACHED ? "system" : "system-uncached";
		if (IS_ENABLED(CONFIG_MUNCH_SECURE_PLAYBACK) &&
		    heaps[i].heap_id == ION_QSECOM_HEAP_ID &&
		    !(a.flags & ION_FLAG_CACHED))
			name = "qsecom-uncached";
		heap = dma_heap_find(name);
		if (!heap)
			continue;
		buf = dma_heap_buffer_alloc(heap, a.len, O_RDWR | O_CLOEXEC, 0);
		dma_heap_put(heap);
		if (IS_ERR(buf)) {
			ret = PTR_ERR(buf);
			continue;
		}
		goto install;
	}
	pr_err_ratelimited("ion alloc failed len=%zu mask=%#x flags=%#x ret=%d by %s\n",
			   a.len, a.heap_id_mask, a.flags, ret, current->comm);
	return ret;

install:
	fd = get_unused_fd_flags(O_CLOEXEC);
	if (fd < 0) {
		dma_buf_put(buf);
		return fd;
	}
	a.fd = fd;
	if (copy_to_user(arg, &a, sizeof(a))) {
		put_unused_fd(fd);
		dma_buf_put(buf);
		return -EFAULT;
	}
	fd_install(fd, buf->file);
	return 0;
}

static long ion_ioctl(struct file *file, unsigned int cmd, unsigned long addr)
{
	void __user *arg = (void __user *)addr;
	struct ion_heap_query q;

	switch (cmd) {
	case ION_IOC_ALLOC:
		return ion_alloc_legacy(arg);
	case ION_IOC_HEAP_QUERY:
		if (copy_from_user(&q, arg, sizeof(q)))
			return -EFAULT;
		if (q.reserved0 || q.reserved1 || q.reserved2)
			return -EINVAL;
		if (!q.heaps) {
			q.cnt = ARRAY_SIZE(heaps);
		} else {
			if (!q.cnt)
				return -EINVAL;
			q.cnt = min_t(u32, q.cnt, ARRAY_SIZE(heaps));
			if (copy_to_user(u64_to_user_ptr(q.heaps), heaps,
					 q.cnt * sizeof(heaps[0])))
				return -EFAULT;
		}
		return copy_to_user(arg, &q, sizeof(q)) ? -EFAULT : 0;
	case ION_IOC_PREFETCH:
	case ION_IOC_DRAIN:
		return -EOPNOTSUPP;
	default:
		return -ENOTTY;
	}
}

static atomic_t ion_open_count = ATOMIC_INIT(0);

int munch_ion_open_count(void)
{
	return atomic_read(&ion_open_count);
}

static int ion_open(struct inode *inode, struct file *file)
{
	atomic_inc(&ion_open_count);
	pr_err_ratelimited("ion open by %s pid %d\n", current->comm,
			   current->pid);
	return 0;
}

static const struct file_operations ion_fops = {
	.owner = THIS_MODULE,
	.open = ion_open,
	.unlocked_ioctl = ion_ioctl,
	.compat_ioctl = compat_ptr_ioctl,
};

static struct miscdevice ion_dev = {
	.minor = MISC_DYNAMIC_MINOR,
	.name = "ion",
	.fops = &ion_fops,
};
module_misc_device(ion_dev);

#ifdef CONFIG_MUNCH_SECURE_PLAYBACK
bool munch_ion_ready(void)
{
	return !IS_ERR_OR_NULL(ion_dev.this_device);
}
#endif

#ifdef CONFIG_MUNCH_QSEECOM_NODE_DEBUG
/*
 * Force-create /dev/<name> from the kernel. Android's ueventd never
 * (re)created the built-in qseecom/smcinvoke nodes on munch (opens
 * stayed 0 through REMOVE+ADD uevents), so once userspace is up the
 * diag work unlinks whatever stale node exists and mknods a fresh
 * 0666 chardev with the right devno directly in the /dev tmpfs.
 *
 * The diag work runs on a workqueue kthread, whose fs is the nullfs:
 * a plain kern_path("/dev") there resolves against no root at all
 * and fails silently, which is exactly what the first version did
 * (no force devnode line ever reached the console, opens stayed 0).
 * Borrow PID 1's fs so /dev is Android's tmpfs, and log every
 * failure instead of returning it quietly.
 */
int munch_force_devnode(const char *name, dev_t devno)
{
	struct path parent;
	struct dentry *dentry;
	struct inode *dir;
	int rc;

	scoped_with_init_fs() {
		rc = kern_path("/dev", LOOKUP_DIRECTORY, &parent);
		if (rc) {
			pr_err("force devnode /dev/%s %u:%u kern_path rc=%d\n",
			       name, MAJOR(devno), MINOR(devno), rc);
			return rc;
		}
		dir = d_inode(parent.dentry);
		inode_lock(dir);
		dentry = lookup_noperm(&QSTR(name), parent.dentry);
		if (IS_ERR(dentry)) {
			rc = PTR_ERR(dentry);
			goto out;
		}
		if (d_is_positive(dentry)) {
			struct inode *node = d_inode(dentry);

			pr_err("force devnode /dev/%s existing mode=%#o dev=%u:%u\n",
			       name, node->i_mode,
			       MAJOR(node->i_rdev), MINOR(node->i_rdev));
			if (S_ISCHR(node->i_mode) && node->i_rdev == devno) {
				dput(dentry);
				rc = 0;
				goto out;
			}
			rc = vfs_unlink(mnt_idmap(parent.mnt), dir, dentry,
					NULL);
			if (rc) {
				dput(dentry);
				goto out;
			}
		}
		rc = vfs_mknod(mnt_idmap(parent.mnt), dir, dentry,
			       S_IFCHR | 0666, devno, NULL);
		dput(dentry);
out:
		inode_unlock(dir);
		path_put(&parent);
	}
	pr_err("force devnode /dev/%s %u:%u rc=%d\n", name,
	       MAJOR(devno), MINOR(devno), rc);
	return rc;
}
#endif
