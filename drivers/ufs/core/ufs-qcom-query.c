// SPDX-License-Identifier: GPL-2.0-only
/*
 * Read-only subset of the Qualcomm UFS query ABI for SM8250.
 * Based on olzhas0986's munch port for Android 6.18.
 */

#include <linux/build_bug.h>
#include <linux/device.h>
#include <linux/minmax.h>
#include <linux/of.h>
#include <linux/sched.h>
#include <linux/uaccess.h>

#include "ufshcd-priv.h"

#define UFS_IOCTL_QUERY		0x5388

/* The payload follows this fixed-width header for both ARM and arm64. */
struct ufs_ioctl_query_data {
	__u32 opcode;
	__u8 idn;
	__u8 reserved;
	__u16 buf_size;
};

static_assert(sizeof(struct ufs_ioctl_query_data) == 8);

union ufs_query_result {
	u8 desc[QUERY_DESC_MAX_SIZE];
	u32 attr;
	bool flag;
};

static int ufshcd_read_query(struct ufs_hba *hba, u8 lun,
			     struct ufs_ioctl_query_data *req,
			     union ufs_query_result *result)
{
	u8 index = 0;
	int length;
	int err;

	switch (req->opcode) {
	case UPIU_QUERY_OPCODE_READ_DESC:
		switch (req->idn) {
		case QUERY_DESC_IDN_DEVICE:
		case QUERY_DESC_IDN_CONFIGURATION:
		case QUERY_DESC_IDN_INTERCONNECT:
		case QUERY_DESC_IDN_GEOMETRY:
		case QUERY_DESC_IDN_POWER:
			break;
		case QUERY_DESC_IDN_UNIT:
			if (!ufs_is_valid_unit_desc_lun(&hba->dev_info, lun))
				return -EINVAL;
			index = lun;
			break;
		default:
			return -EINVAL;
		}
		if (req->buf_size < QUERY_DESC_MIN_SIZE)
			return -EINVAL;
		length = min_t(int, req->buf_size, QUERY_DESC_MAX_SIZE);
		err = ufshcd_query_descriptor_retry(hba, req->opcode, req->idn,
						    index, 0, result->desc, &length);
		if (err)
			return err;
		if (length < QUERY_DESC_MIN_SIZE || length > QUERY_DESC_MAX_SIZE)
			return -EIO;
		req->buf_size = min_t(int, req->buf_size, length);
		return 0;
	case UPIU_QUERY_OPCODE_READ_ATTR:
		switch (req->idn) {
		case QUERY_ATTR_IDN_BOOT_LU_EN:
		case QUERY_ATTR_IDN_POWER_MODE:
		case QUERY_ATTR_IDN_ACTIVE_ICC_LVL:
		case QUERY_ATTR_IDN_OOO_DATA_EN:
		case QUERY_ATTR_IDN_BKOPS_STATUS:
		case QUERY_ATTR_IDN_PURGE_STATUS:
		case QUERY_ATTR_IDN_MAX_DATA_IN:
		case QUERY_ATTR_IDN_MAX_DATA_OUT:
		case QUERY_ATTR_IDN_REF_CLK_FREQ:
		case QUERY_ATTR_IDN_CONF_DESC_LOCK:
		case QUERY_ATTR_IDN_MAX_NUM_OF_RTT:
		case QUERY_ATTR_IDN_EE_CONTROL:
		case QUERY_ATTR_IDN_EE_STATUS:
		case QUERY_ATTR_IDN_SECONDS_PASSED:
			break;
		case QUERY_ATTR_IDN_DYN_CAP_NEEDED:
		case QUERY_ATTR_IDN_CORR_PRG_BLK_NUM:
			index = lun;
			break;
		default:
			return -EINVAL;
		}
		if (req->buf_size < sizeof(result->attr))
			return -EINVAL;
		req->buf_size = sizeof(result->attr);
		return ufshcd_query_attr(hba, req->opcode, req->idn, index, 0,
					 &result->attr);
	case UPIU_QUERY_OPCODE_READ_FLAG:
		switch (req->idn) {
		case QUERY_FLAG_IDN_FDEVICEINIT:
		case QUERY_FLAG_IDN_PERMANENT_WPE:
		case QUERY_FLAG_IDN_PWR_ON_WPE:
		case QUERY_FLAG_IDN_BKOPS_EN:
		case QUERY_FLAG_IDN_PURGE_ENABLE:
		case QUERY_FLAG_IDN_FPHYRESOURCEREMOVAL:
		case QUERY_FLAG_IDN_BUSY_RTC:
			break;
		default:
			return -EINVAL;
		}
		if (req->buf_size < sizeof(result->flag))
			return -EINVAL;
		req->buf_size = sizeof(result->flag);
		return ufshcd_query_flag(hba, req->opcode, req->idn, 0,
					 &result->flag);
	default:
		return -EINVAL;
	}
}

int ufshcd_qcom_ioctl(struct scsi_device *sdev, unsigned int cmd,
		      void __user *arg)
{
	struct ufs_hba *hba = shost_priv(sdev->host);
	union ufs_query_result result = { };
	struct ufs_ioctl_query_data req;
	u8 lun = ufshcd_scsi_to_upiu_lun(sdev->lun);
	int err;

	if (cmd != UFS_IOCTL_QUERY ||
	    !of_device_is_compatible(hba->dev->of_node, "qcom,sm8250-ufshc"))
		return -ENOIOCTLCMD;
	if (copy_from_user(&req, arg, sizeof(req)))
		return -EFAULT;

	/* Keep user memory accesses outside the host's suspend exclusion. */
	down(&hba->host_sem);
	if (!ufshcd_is_user_access_allowed(hba) || !hba->ufs_device_wlun) {
		err = -EBUSY;
		goto out;
	}

	err = ufshcd_rpm_resume_and_get(hba);
	if (err)
		goto out;

	err = ufshcd_read_query(hba, lun, &req, &result);
	ufshcd_rpm_put_sync(hba);
out:
	up(&hba->host_sem);
	if (err)
		return err > 0 ? -EIO : err;

	if (copy_to_user(arg, &req, sizeof(req)) ||
	    copy_to_user(arg + sizeof(req), &result, req.buf_size))
		return -EFAULT;

	if (lun == UFS_UPIU_RPMB_WLUN && req.opcode == UPIU_QUERY_OPCODE_READ_DESC &&
	    req.idn == QUERY_DESC_IDN_UNIT)
		dev_info_once(hba->dev, "RPMB: UFS_IOCTL_QUERY unit descriptor read by %s\n",
			      current->comm);

	return 0;
}
