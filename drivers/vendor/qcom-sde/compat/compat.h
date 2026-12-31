/* SPDX-License-Identifier: GPL-2.0-only */
#define CONFIG_DRM_MSM_DSI 1
#define CONFIG_DRM_SDE_WB 1
#define CONFIG_DRM_SDE_EXPO 1
#define CONFIG_DSI_PARSER 1
#include <drm/drmP.h>
#include <drm/drm_mipi_dsi.h>
#include "include/uapi/drm/msm_drm.h"
#define DRM_FORMAT_MOD_QCOM_DX fourcc_mod_code(QCOM, 0x2)
#define DRM_FORMAT_MOD_QCOM_TIGHT fourcc_mod_code(QCOM, 0x4)
#define DRM_FORMAT_MOD_QCOM_TILE fourcc_mod_code(QCOM, 0x8)
#define DRM_MODE_FLAG_SUPPORTS_RGB BIT(23)
#define DRM_MODE_FLAG_SUPPORTS_YUV BIT(24)
#define DRM_MODE_FLAG_VID_MODE_PANEL BIT(29)
#define DRM_MODE_FLAG_CMD_MODE_PANEL BIT(30)
#define DRM_MODE_FLAG_SEAMLESS BIT(31)
#define DRM_MODE_FB_SECURE BIT(2)
#define MIPI_DSI_MSG_UNICAST BIT(2)
#ifndef MIPI_DSI_MSG_LASTCOMMAND
#define MIPI_DSI_MSG_LASTCOMMAND BIT(3)
#endif
#define MIPI_DSI_MODE_VIDEO_BLLP BIT(12)
#define MIPI_DSI_MODE_VIDEO_EOF_BLLP BIT(13)

#define DRM_PANEL_EVENT_BLANK 1
#define DRM_PANEL_EARLY_EVENT_BLANK 2
enum {
	DRM_PANEL_BLANK_UNBLANK,
	DRM_PANEL_BLANK_POWERDOWN,
	DRM_PANEL_BLANK_LP,
	DRM_PANEL_BLANK_FPS_CHANGE,
};

struct drm_panel_notifier {
	int refresh_rate;
	void *data;
	u32 id;
};

#define drm_panel_notifier_register(panel, nb) \
	blocking_notifier_chain_register(&(panel)->nh, nb)
#define drm_panel_notifier_unregister(panel, nb) \
	blocking_notifier_chain_unregister(&(panel)->nh, nb)
#define drm_panel_notifier_call_chain(panel, ev, data) \
	blocking_notifier_call_chain(&(panel)->nh, ev, data)

#include <linux/input.h>
#include <linux/vmalloc.h>
#include <linux/pinctrl/consumer.h>
#include <linux/platform_device.h>
#include <linux/dma-resv.h>
#include <drm/drm_blend.h>
#include <drm/drm_gem_atomic_helper.h>

#define DRM_DEBUG_DRIVER_RATELIMITED DRM_DEBUG_DRIVER
#define DRM_UNLOCKED 0
#define drm_format_num_planes(fmt) (drm_format_info(fmt)->num_planes)
#define drm_format_plane_cpp(fmt, i) (drm_format_info(fmt)->cpp[i])
#define drm_format_horz_chroma_subsampling(fmt) (drm_format_info(fmt)->hsub)
#define drm_format_vert_chroma_subsampling(fmt) (drm_format_info(fmt)->vsub)

/* 7.4 renamed drm_atomic_state to drm_atomic_commit. */
#define drm_atomic_state drm_atomic_commit
#define drm_atomic_state_alloc drm_atomic_commit_alloc
#define drm_atomic_state_clear drm_atomic_commit_clear
#define drm_atomic_state_default_clear drm_atomic_commit_default_clear
#define drm_atomic_state_default_release drm_atomic_commit_default_release
#define drm_atomic_state_get drm_atomic_commit_get
#define drm_atomic_state_init drm_atomic_commit_init
#define drm_atomic_state_put drm_atomic_commit_put
#define drm_atomic_get_existing_crtc_state(state, crtc) \
	drm_atomic_get_new_crtc_state(state, crtc)
#define drm_wait_one_vblank(dev, pipe) \
	drm_crtc_wait_one_vblank(drm_crtc_from_index(dev, pipe))
