/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef _LINUX_MUNCH_SECURE_H
#define _LINUX_MUNCH_SECURE_H

#include <linux/err.h>
#include <linux/types.h>

struct sg_table;
struct dma_buf;
struct device;

int munch_ion_open_count(void);
#ifdef CONFIG_MUNCH_QSEECOM_NODE_DEBUG
int munch_force_devnode(const char *name, dev_t devno);
#endif

enum munch_vmid {
	MUNCH_HLOS = 3,
	MUNCH_BITSTREAM = 9,
	MUNCH_PIXEL = 10,
	MUNCH_NON_PIXEL = 11,
};

#ifdef CONFIG_MUNCH_SECURE_PLAYBACK
int hyp_assign_phys(phys_addr_t addr, u64 size, const int *src, int nsrc,
		    const int *dst, const int *perm, int ndst);
/* -EADDRNOTAVAIL means the entire backing allocation must be retained. */
int hyp_assign_table(struct sg_table *table, const int *src, int nsrc,
		     const int *dst, const int *perm, int ndst);
bool munch_ion_ready(void);
bool munch_gpu_ready(struct device *dev);
#endif

#ifdef CONFIG_MUNCH_SECURE_PLAYBACK
struct sg_table *munch_pixel_sg(struct dma_buf *buf, struct device *gpu);
bool munch_secure_domain(struct device *dev, enum munch_vmid vmid);
struct dma_buf *munch_alloc_secure(size_t size, enum munch_vmid vmid);
bool munch_secure_buffer(struct dma_buf *buf, enum munch_vmid vmid);
#else
/* Secure playback is not ported: fail closed instead of linking
 * against a provider that does not exist in this tree. */
static inline struct sg_table *munch_pixel_sg(struct dma_buf *buf,
					      struct device *gpu)
{
	return ERR_PTR(-EOPNOTSUPP);
}

static inline bool munch_secure_domain(struct device *dev,
				       enum munch_vmid vmid)
{
	return false;
}

static inline bool munch_secure_buffer(struct dma_buf *buf,
				       enum munch_vmid vmid)
{
	return false;
}

static inline struct dma_buf *munch_alloc_secure(size_t size,
						 enum munch_vmid vmid)
{
	return ERR_PTR(-EOPNOTSUPP);
}
#endif

#endif
