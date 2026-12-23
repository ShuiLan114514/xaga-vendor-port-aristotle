// SPDX-License-Identifier: GPL-2.0
/*
 * Linux 7.3 native MTK FPSGO + PerfMgr + PowerHAL CPU/GPU QoS bridge for MT6895 (xaga)
 *
 * Implements:
 *  - /proc/perfmgr/perf_ioctl (40-byte struct _FPSGO_PACKAGE ABI)
 *  - /proc/perfmgr/fpsgo_other2{comp,fstb,xgf}_ioctl
 *  - /proc/perfmgr/boost_ctrl/topo_ctrl/{is_big_little,nr_clusters,cpus_per_cluster}
 *  - /proc/perfmgr/boost_ctrl/cpu_ctrl/perfserv_freq & /proc/powerhal_cpu_ctrl/perfserv_freq
 *  - /proc/perfmgr/boost_ctrl/eas_ctrl/
 *  - /proc/perfmgr_powerhal/ioctl_powerhal (dsu_cci_sport_mode etc.)
 *  - /sys/kernel/fpsgo/{common,fbt,fstb,composer,minitop}/
 *  - /sys/module/mtk_fpsgo/parameters/ (all PowerHAL powercontable.xml tunables)
 *
 * Frame-aware CPU/GPU scheduling:
 *  - Tracks active render threads from FPSGO_QUEUE / FPSGO_DEQUEUE / FPSGO_VSYNC / FPSGO_TOUCH
 *  - Drives per-cluster CPU min/max frequencies via native Linux freq_qos_update_request()
 *  - Drives GPU floor boost via gpufreq_set_limit(TARGET_DEFAULT, LIMIT_FPSGO, ...)
 *  - Auto-releases all FBT boosts within 300ms when rendering goes idle
 */

#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/types.h>
#include <linux/slab.h>
#include <linux/mutex.h>
#include <linux/spinlock.h>
#include <linux/proc_fs.h>
#include <linux/seq_file.h>
#include <linux/uaccess.h>
#include <linux/kobject.h>
#include <linux/sysfs.h>
#include <linux/cpufreq.h>
#include <linux/pm_qos.h>
#include <linux/workqueue.h>
#include <linux/ktime.h>
#include <linux/ioctl.h>
#include <linux/ctype.h>
#include <linux/string.h>
#include <linux/sched.h>
#include <linux/pid.h>
#include <linux/wait.h>

#include <gpufreq_v2.h>
#include <mtk_gpu_utility.h>

#define MTK_FPSGO_TAG "[MTK_FPSGO_73]"
#define NUM_CLUSTERS 3
#define MAX_RENDERS 16
#define RENDER_STALE_NS (500ULL * NSEC_PER_MSEC)
#define IDLE_RELEASE_MS 300
#define TOUCH_BOOST_MS 250

/* MT6895 (xaga) 3-cluster topology: policy0 (0-3), policy4 (4-6), policy7 (7) */
static const int cluster_first_cpu[NUM_CLUSTERS] = { 0, 4, 7 };
static const unsigned int cluster_cpu_mask[NUM_CLUSTERS] = { 0x0f, 0x70, 0x80 };

/* Exact 40-byte (0x28) struct _FPSGO_PACKAGE verified against libperfctl.so & libperfctl_vendor.so */
struct fpsgo_package {
	__u32 tid;
	union {
		__u32 start;
		__u32 connected_api;
		__u32 active;
		__s32 rpid;
	};
	union {
		__u64 frame_time;
		__u64 buf_id;
		__u64 vsync_time;
		__u64 time_ns;
	};
	__u64 frame_id;
	union {
		__s32 value1;
		__s32 queue_sf;
		__s32 enable;
	};
	__s32 value2;
	__u64 identifier;
};

/* Standard MTK perf_ioctl command numbers (_IOC_NR) */
enum fpsgo_ioctl_nr {
	NR_FPSGO_QUEUE = 1,
	NR_FPSGO_DEQUEUE = 3,
	NR_FPSGO_VSYNC = 5,
	NR_FPSGO_TOUCH = 10,
	NR_FPSGO_SWAP_BUFFER = 14,
	NR_FPSGO_QUEUE_CONNECT = 15,
	NR_FPSGO_BQID = 16,
	NR_FPSGO_GET_FPS = 17,
	NR_FPSGO_GET_CMD = 18,
	NR_FPSGO_GET_FSTB_ACTIVE = 20,
	NR_FPSGO_WAIT_FSTB_ACTIVE = 21,
	NR_FPSGO_SBE_RESCUE = 22,
	NR_FPSGO_ACQUIRE = 23,
	NR_FPSGO_BUFFER_COUNT = 24,
	NR_FPSGO_GET_CAM_APK_PID = 25,
	NR_FPSGO_GET_CAM_SERVER_PID = 26,
	NR_FPSGO_VSYNC_PERIOD = 29,
	NR_FPSGO_GET_ENABLE = 31,
	NR_FPSGO_PRODUCER_INFO = 32,
};

struct render_slot {
	bool used;
	u32 tid;
	u32 tgid;
	u64 buf_id;
	u64 last_enq_start_ns;
	u64 last_enq_end_ns;
	u64 last_deq_start_ns;
	u64 last_q2q_ns;
	u64 avg_q2q_ns;
	u64 last_seen_ns;
	int cur_fps;
	int target_fps;
};

static DEFINE_SPINLOCK(fpsgo_lock);
static DEFINE_MUTEX(qos_lock);

static struct render_slot renders[MAX_RENDERS];
static u64 g_vsync_period_ns = 16666667ULL;
static u64 g_last_activity_ns;
static u64 g_touch_until_ns;

/* Frame-aware boost state (0..100 scale) */
static int g_fbt_boost_pct;
static int g_cur_fbt_min[NUM_CLUSTERS];
static int g_cur_fbt_gpu_floor = GPUPPM_RESET_IDX;
static int g_gpu_opp_num = 40;
static unsigned int g_gpu_load_ema;
static bool g_gpu_bound;

/* PowerHAL explicit frequency requests (-1 = unconstrained) */
static int g_ph_req_min[NUM_CLUSTERS] = { -1, -1, -1 };
static int g_ph_req_max[NUM_CLUSTERS] = { -1, -1, -1 };

/* Native Linux 7.3 cpufreq QoS handles */
static bool g_qos_ready;
static struct freq_qos_request g_ph_min_req[NUM_CLUSTERS];
static struct freq_qos_request g_ph_max_req[NUM_CLUSTERS];
static struct freq_qos_request g_fbt_min_req[NUM_CLUSTERS];
static struct freq_qos_request g_fbt_max_req[NUM_CLUSTERS];
static unsigned int g_cluster_min_khz[NUM_CLUSTERS] = { 450000, 200000, 500000 };
static unsigned int g_cluster_max_khz[NUM_CLUSTERS] = { 2000000, 2850000, 2850000 };

static struct work_struct g_apply_work;
static struct delayed_work g_idle_work;
static struct delayed_work g_init_qos_work;
static bool g_exiting;

/* Blocking event waitqueues for xgfGetFPS / xgfGetCmd / xgfWaitFstbActive */
static DECLARE_WAIT_QUEUE_HEAD(g_fps_wq);
static DECLARE_WAIT_QUEUE_HEAD(g_cmd_wq);
static DECLARE_WAIT_QUEUE_HEAD(g_active_wq);
static u32 g_fps_seq;
static u32 g_active_seq;
static u32 g_fstb_active;
static u32 g_pub_pid;
static int g_pub_fps;
static u64 g_last_pub_ns;

/* --- Module parameters (matching /vendor/etc/powercontable.xml) --- */
static int floor_bound = 2;
static int kmin = 10;
static int bhr_opp = 1;
static int bhr = 5;
static int rescue_enhance_f = 50;
static int rescue_percent = 85;
static int rescue_opp_c = 15;
static int rescue_second_enable = 1;
static int rescue_second_time = 16;
static int rescue_second_group = 1;
static int rescue_opp_f = 5;
static int short_rescue_ns = 2000000;
static int min_rescue_percent = 33;
static int cfp_onoff = 1;
static int loading_th = 60;
static int xgf_dep_frames = 10;
static int xgf_sp_name_id;
static int xgf_spid_sub;
static int xgf_spid_ck_period = 1000000000;
static int xgf_extra_sub;
static int xgf_ema_dividend = 5;
static int xgf_stddev_multi = 2;
static int cm_big_cap = 70;
static int cm_tdiff = 4;
static int boost_affinity = 1;
static int boost_LR = 1;
static int xgf_cfg_spid;
static int qr_t2wnt_x = 1;
static int qr_t2wnt_y_p = 100;
static int qr_t2wnt_y_n = 100;
static int gcc_enq_bound_thrs = 10;
static int gcc_enq_bound_quota = 20;
static int gcc_deq_bound_thrs = 10;
static int gcc_deq_bound_quota = 20;
static int gcc_fps_margin = 2;
static int gcc_up_sec_pct = 2;
static int gcc_down_sec_pct = 1;
static int gcc_hwui_hint = 1;
static int adjust_loading_hwui_hint = 1;
static int gcc_up_step = 4;
static int gcc_down_step = 4;
static int gcc_upper_clamp = 15;
static int gcc_reserved_up_quota_pct = 10;
static int gcc_reserved_down_quota_pct = 10;
static int xgf_ema2_enable;
static int fstb_consider_deq;
static int gpu_bound_th = 85;
static int gpu_bound_cpu_pct = 55;
static int cpu_bound_mid_cap_pct = 75;
static int cpu_bound_big_cap_pct = 85;

#define FPSGO_PARAM(name) module_param(name, int, 0664)
FPSGO_PARAM(floor_bound);
FPSGO_PARAM(kmin);
FPSGO_PARAM(bhr_opp);
FPSGO_PARAM(bhr);
FPSGO_PARAM(rescue_enhance_f);
FPSGO_PARAM(rescue_percent);
FPSGO_PARAM(rescue_opp_c);
FPSGO_PARAM(rescue_second_enable);
FPSGO_PARAM(rescue_second_time);
FPSGO_PARAM(rescue_second_group);
FPSGO_PARAM(rescue_opp_f);
FPSGO_PARAM(short_rescue_ns);
FPSGO_PARAM(min_rescue_percent);
FPSGO_PARAM(cfp_onoff);
FPSGO_PARAM(loading_th);
FPSGO_PARAM(xgf_dep_frames);
FPSGO_PARAM(xgf_sp_name_id);
FPSGO_PARAM(xgf_spid_sub);
FPSGO_PARAM(xgf_spid_ck_period);
FPSGO_PARAM(xgf_extra_sub);
FPSGO_PARAM(xgf_ema_dividend);
FPSGO_PARAM(xgf_stddev_multi);
FPSGO_PARAM(cm_big_cap);
FPSGO_PARAM(cm_tdiff);
FPSGO_PARAM(boost_affinity);
FPSGO_PARAM(boost_LR);
FPSGO_PARAM(xgf_cfg_spid);
FPSGO_PARAM(qr_t2wnt_x);
FPSGO_PARAM(qr_t2wnt_y_p);
FPSGO_PARAM(qr_t2wnt_y_n);
FPSGO_PARAM(gcc_enq_bound_thrs);
FPSGO_PARAM(gcc_enq_bound_quota);
FPSGO_PARAM(gcc_deq_bound_thrs);
FPSGO_PARAM(gcc_deq_bound_quota);
FPSGO_PARAM(gcc_fps_margin);
FPSGO_PARAM(gcc_up_sec_pct);
FPSGO_PARAM(gcc_down_sec_pct);
FPSGO_PARAM(gcc_hwui_hint);
FPSGO_PARAM(adjust_loading_hwui_hint);
FPSGO_PARAM(gcc_up_step);
FPSGO_PARAM(gcc_down_step);
FPSGO_PARAM(gcc_upper_clamp);
FPSGO_PARAM(gcc_reserved_up_quota_pct);
FPSGO_PARAM(gcc_reserved_down_quota_pct);
FPSGO_PARAM(xgf_ema2_enable);
FPSGO_PARAM(fstb_consider_deq);
FPSGO_PARAM(gpu_bound_th);
FPSGO_PARAM(gpu_bound_cpu_pct);
FPSGO_PARAM(cpu_bound_mid_cap_pct);
FPSGO_PARAM(cpu_bound_big_cap_pct);

/* --- Sysfs tunable state (/sys/kernel/fpsgo/) --- */
static int g_fpsgo_enable = 1;
static int g_force_onoff = 2; /* 2 = auto */
static int g_stop_boost;
static int g_gpu_block_boost;
static int g_boost_ta;
static int g_ultra_rescue = 1;
static int g_llf_task_policy;
static int g_light_loading_policy;
static int g_switch_idleprefer = 1;
static int g_thrm_temp_th = 65000;
static int g_thrm_limit_cpu = -1;
static int g_thrm_sub_cpu = -1;
static int g_thrm_enable;
static int g_limit_cfreq = -1;
static int g_limit_rfreq = -1;
static int g_limit_cfreq_m = -1;
static int g_limit_rfreq_m = -1;
static int g_enable_ceiling = 1;
static int g_minitop_enable;
static int g_jump_check_q_pct = 33;
static int g_margin_mode;
static int g_margin_mode_gpu;
static int g_margin_mode_dbnc_a = 9;
static int g_margin_mode_dbnc_b = 1;
static int g_fstb_self_ctrl_fps_enable;
static int g_tfps_to_powerhal_enable;
static int g_fpsgo_control = 1;
static int g_dsu_sport_mode;
static int g_fstb_target_fps; /* 0 = auto */

/* --- QoS Setup & Application --- */
static int ensure_qos_init_locked(void)
{
	int c, ret;

	if (g_qos_ready)
		return 0;

	for (c = 0; c < NUM_CLUSTERS; c++) {
		struct cpufreq_policy *pol = cpufreq_cpu_get(cluster_first_cpu[c]);

		if (!pol) {
			while (--c >= 0) {
				freq_qos_remove_request(&g_ph_min_req[c]);
				freq_qos_remove_request(&g_ph_max_req[c]);
				freq_qos_remove_request(&g_fbt_min_req[c]);
				freq_qos_remove_request(&g_fbt_max_req[c]);
			}
			return -EPROBE_DEFER;
		}
		g_cluster_min_khz[c] = pol->cpuinfo.min_freq;
		g_cluster_max_khz[c] = pol->cpuinfo.max_freq;

		ret = freq_qos_add_request(&pol->constraints, &g_ph_min_req[c],
					   FREQ_QOS_MIN, FREQ_QOS_MIN_DEFAULT_VALUE);
		if (ret >= 0)
			ret = freq_qos_add_request(&pol->constraints, &g_ph_max_req[c],
						   FREQ_QOS_MAX, FREQ_QOS_MAX_DEFAULT_VALUE);
		if (ret >= 0)
			ret = freq_qos_add_request(&pol->constraints, &g_fbt_min_req[c],
						   FREQ_QOS_MIN, FREQ_QOS_MIN_DEFAULT_VALUE);
		if (ret >= 0)
			ret = freq_qos_add_request(&pol->constraints, &g_fbt_max_req[c],
						   FREQ_QOS_MAX, FREQ_QOS_MAX_DEFAULT_VALUE);
		cpufreq_cpu_put(pol);
		if (ret < 0) {
			pr_warn(MTK_FPSGO_TAG " freq_qos_add_request cluster %d failed: %d\n", c, ret);
			return ret;
		}
	}

	g_gpu_opp_num = gpufreq_get_opp_num(TARGET_DEFAULT);
	if (g_gpu_opp_num <= 0)
		g_gpu_opp_num = 40;

	g_qos_ready = true;
	pr_info(MTK_FPSGO_TAG " freq_qos ready: c0=[%u..%u] c1=[%u..%u] c2=[%u..%u] gpu_opps=%d\n",
		g_cluster_min_khz[0], g_cluster_max_khz[0],
		g_cluster_min_khz[1], g_cluster_max_khz[1],
		g_cluster_min_khz[2], g_cluster_max_khz[2],
		g_gpu_opp_num);
	return 0;
}

static void apply_powerhal_qos_locked(void)
{
	int c;

	if (!g_qos_ready && ensure_qos_init_locked() < 0)
		return;

	for (c = 0; c < NUM_CLUSTERS; c++) {
		s32 mn = (g_ph_req_min[c] > 0) ? g_ph_req_min[c] : FREQ_QOS_MIN_DEFAULT_VALUE;
		s32 mx = (g_ph_req_max[c] > 0) ? g_ph_req_max[c] : FREQ_QOS_MAX_DEFAULT_VALUE;

		freq_qos_update_request(&g_ph_min_req[c], mn);
		freq_qos_update_request(&g_ph_max_req[c], mx);
	}
}

static void apply_fbt_qos_work_fn(struct work_struct *work)
{
	unsigned long flags;
	int pct, c, enabled, stopped;
	int target_min[NUM_CLUSTERS] = { 0, 0, 0 };
	int target_gpu_floor = GPUPPM_RESET_IDX;
	u64 now = ktime_get_ns();
	bool touch_active;

	if (g_exiting)
		return;

	spin_lock_irqsave(&fpsgo_lock, flags);
	pct = g_fbt_boost_pct;
	enabled = g_fpsgo_enable;
	stopped = g_stop_boost;
	touch_active = (now < g_touch_until_ns);
	spin_unlock_irqrestore(&fpsgo_lock, flags);

	mutex_lock(&qos_lock);
	if (!g_qos_ready && ensure_qos_init_locked() < 0) {
		mutex_unlock(&qos_lock);
		return;
	}

	if (!enabled || stopped) {
		pct = 0;
		touch_active = false;
	}

	if (pct > 0) {
		unsigned int gpu_load = 0;
		int th = clamp(gpu_bound_th, 50, 100);
		int c1_pct, c2_pct;
		bool gpu_bound;

		mtk_get_gpu_loading(&gpu_load);
		if (gpu_load > 100)
			gpu_load = 100;
		if (g_gpu_load_ema == 0)
			g_gpu_load_ema = gpu_load;
		else
			g_gpu_load_ema = (g_gpu_load_ema * 3 + gpu_load) >> 2;

		gpu_bound = (gpu_load >= (unsigned int)th || g_gpu_load_ema >= (unsigned int)th);
		g_gpu_bound = gpu_bound;

		if (gpu_bound) {
			/*
			 * GPU-bound regime (e.g. 95-100% Mali load):
			 * Keep GPU floor maxed, but cap FBT CPU floor so idle/medium A78 cores
			 * are NOT pinned at 2.85 GHz wasting power & thermal headroom.
			 * schedutil (1.5ms rate_limit) still bursts busy threads to 2.85 GHz on demand.
			 */
			int cap = clamp(gpu_bound_cpu_pct, 0, 100);
			c1_pct = min(pct, cap);
			c2_pct = min(pct, cap);
			/* Little cluster left free for schedutil under GPU-bound load */
			target_min[0] = 0;
		} else {
			int mid_cap = clamp(cpu_bound_mid_cap_pct, 0, 100);
			int big_cap = clamp(cpu_bound_big_cap_pct, 0, 100);

			if (pct >= 60)
				target_min[0] = g_cluster_min_khz[0] +
					((g_cluster_max_khz[0] - g_cluster_min_khz[0]) * min(pct - 35, 50)) / 100;
			c1_pct = min(pct, mid_cap);
			c2_pct = min(pct, big_cap);
		}

		target_min[1] = g_cluster_min_khz[1] +
			((g_cluster_max_khz[1] - g_cluster_min_khz[1]) * c1_pct) / 100;
		target_min[2] = g_cluster_min_khz[2] +
			((g_cluster_max_khz[2] - g_cluster_min_khz[2]) * c2_pct) / 100;

		/* Respect explicit FBT floor/ceiling knobs if set by PowerHAL */
		if (g_limit_rfreq > 0 && target_min[1] > g_limit_rfreq)
			target_min[1] = g_limit_rfreq;
		if (g_limit_rfreq > 0 && target_min[2] > g_limit_rfreq)
			target_min[2] = g_limit_rfreq;

		/* GPU floor assist when missing frame budget and GPU is heavily loaded */
		if (pct >= 65 && g_gpu_opp_num > 4 &&
		    (gpu_load >= 75 || g_gpu_load_ema >= 75 || g_gpu_block_boost > 0)) {
			if (gpu_bound) {
				target_gpu_floor = 0;
			} else {
				int max_idx = g_gpu_opp_num - 1;
				int floor_idx = max_idx - ((max_idx * pct) / 100);
				if (floor_idx < 0)
					floor_idx = 0;
				if (floor_idx > max_idx)
					floor_idx = max_idx;
				target_gpu_floor = floor_idx;
			}
		}
	} else {
		g_gpu_load_ema = 0;
		g_gpu_bound = false;
	}

	if (touch_active) {
		if (target_min[1] < 1600000)
			target_min[1] = 1600000;
		if (target_min[2] < 1600000)
			target_min[2] = 1600000;
	}

	for (c = 0; c < NUM_CLUSTERS; c++) {
		if (target_min[c] != g_cur_fbt_min[c]) {
			s32 val = target_min[c] > 0 ? target_min[c] : FREQ_QOS_MIN_DEFAULT_VALUE;
			freq_qos_update_request(&g_fbt_min_req[c], val);
			g_cur_fbt_min[c] = target_min[c];
		}
	}

	if (target_gpu_floor != g_cur_fbt_gpu_floor) {
		gpufreq_set_limit(TARGET_DEFAULT, LIMIT_FPSGO, GPUPPM_KEEP_IDX, target_gpu_floor);
		g_cur_fbt_gpu_floor = target_gpu_floor;
	}

	mutex_unlock(&qos_lock);
}

static void idle_watchdog_work_fn(struct work_struct *work)
{
	unsigned long flags;
	u64 now = ktime_get_ns();
	bool still_active = false;
	bool wake_fps = false;
	bool wake_active = false;
	int i;

	if (g_exiting)
		return;

	spin_lock_irqsave(&fpsgo_lock, flags);
	for (i = 0; i < MAX_RENDERS; i++) {
		if (!renders[i].used)
			continue;
		if (now - renders[i].last_seen_ns > RENDER_STALE_NS) {
			renders[i].used = false;
		} else {
			still_active = true;
		}
	}
	if (!still_active) {
		if (g_fstb_active) {
			g_fstb_active = 0;
			WRITE_ONCE(g_active_seq, g_active_seq + 1);
			wake_active = true;
		}
		if (g_pub_fps != 0) {
			g_pub_pid = 0;
			g_pub_fps = 0;
			g_last_pub_ns = now;
			WRITE_ONCE(g_fps_seq, g_fps_seq + 1);
			wake_fps = true;
		}
		if (now >= g_touch_until_ns)
			g_fbt_boost_pct = 0;
	}
	spin_unlock_irqrestore(&fpsgo_lock, flags);

	if (wake_fps)
		wake_up_interruptible(&g_fps_wq);
	if (wake_active)
		wake_up_interruptible(&g_active_wq);

	if (!still_active && now >= g_touch_until_ns) {
		schedule_work(&g_apply_work);
	} else {
		schedule_delayed_work(&g_idle_work, msecs_to_jiffies(IDLE_RELEASE_MS));
	}
}

static void init_qos_work_fn(struct work_struct *work)
{
	if (g_exiting)
		return;
	mutex_lock(&qos_lock);
	if (ensure_qos_init_locked() == -EPROBE_DEFER)
		schedule_delayed_work(&g_init_qos_work, msecs_to_jiffies(1000));
	mutex_unlock(&qos_lock);
}

/* --- Frame tracking & adaptive FBT policy --- */
static int infer_target_fps(int cur_fps)
{
	if (g_fstb_target_fps > 0)
		return g_fstb_target_fps;
	if (g_vsync_period_ns > 0 && g_vsync_period_ns <= 20000000ULL) {
		int vsync_fps = (int)div_u64(NSEC_PER_SEC + g_vsync_period_ns / 2, g_vsync_period_ns);
		if (cur_fps <= 32)
			return min(60, vsync_fps);
		if (cur_fps <= 64)
			return min(60, vsync_fps);
		if (cur_fps <= 94)
			return min(90, vsync_fps);
		return min(120, vsync_fps);
	}
	if (cur_fps <= 64)
		return 60;
	if (cur_fps <= 94)
		return 90;
	return 120;
}

static struct render_slot *find_or_alloc_render_locked(u32 tid, u64 buf_id, u64 now)
{
	int i, free_idx = -1, oldest_idx = 0;
	u64 oldest_ts = U64_MAX;

	for (i = 0; i < MAX_RENDERS; i++) {
		if (renders[i].used && renders[i].tid == tid &&
		    (buf_id == 0 || renders[i].buf_id == 0 || renders[i].buf_id == buf_id)) {
			if (buf_id)
				renders[i].buf_id = buf_id;
			return &renders[i];
		}
		if (!renders[i].used && free_idx < 0)
			free_idx = i;
		if (renders[i].used && renders[i].last_seen_ns < oldest_ts) {
			oldest_ts = renders[i].last_seen_ns;
			oldest_idx = i;
		}
	}

	i = (free_idx >= 0) ? free_idx : oldest_idx;
	memset(&renders[i], 0, sizeof(renders[i]));
	renders[i].used = true;
	renders[i].tid = tid;
	renders[i].tgid = current->tgid;
	renders[i].buf_id = buf_id;
	renders[i].last_seen_ns = now;
	renders[i].target_fps = 60;
	return &renders[i];
}

static void fpsgo_on_queue_locked(u32 tid, u32 start, u64 buf_id, u64 now,
				  bool *wake_fps, bool *wake_active)
{
	struct render_slot *r = find_or_alloc_render_locked(tid, buf_id, now);
	u64 q2q, target_ns;
	int r_pct;

	r->last_seen_ns = now;
	g_last_activity_ns = now;

	if (!g_fstb_active) {
		g_fstb_active = 1;
		WRITE_ONCE(g_active_seq, g_active_seq + 1);
		*wake_active = true;
	}

	if (start) {
		if (r->last_enq_start_ns > 0 && now > r->last_enq_start_ns) {
			q2q = now - r->last_enq_start_ns;
			if (q2q >= 2000000ULL && q2q <= 250000000ULL) {
				r->last_q2q_ns = q2q;
				if (r->avg_q2q_ns == 0)
					r->avg_q2q_ns = q2q;
				else
					r->avg_q2q_ns = (r->avg_q2q_ns * 3 + q2q) >> 2;

				r->cur_fps = (int)div_u64(NSEC_PER_SEC, r->avg_q2q_ns);
				r->target_fps = infer_target_fps(r->cur_fps);
				target_ns = div_u64(NSEC_PER_SEC, max(r->target_fps, 30));

				/* Throttled <= 1 Hz FPS event publish for xgfGetFPS */
				if (r->cur_fps > 0 &&
				    (now - g_last_pub_ns >= NSEC_PER_SEC) &&
				    (r->tgid != g_pub_pid || abs(r->cur_fps - g_pub_fps) >= 3)) {
					g_pub_pid = r->tgid;
					g_pub_fps = r->cur_fps;
					g_last_pub_ns = now;
					WRITE_ONCE(g_fps_seq, g_fps_seq + 1);
					*wake_fps = true;
				}

				r_pct = clamp(rescue_percent, 50, 110);
				if (q2q > div_u64(target_ns * 125ULL, 100ULL)) {
					/* Severe frame drop -> rapid rescue */
					g_fbt_boost_pct = min(100, g_fbt_boost_pct + (g_ultra_rescue ? 35 : 25));
				} else if (q2q > div_u64(target_ns * (u64)r_pct, 100ULL)) {
					/* Approaching or missing budget -> ramp up */
					g_fbt_boost_pct = min(100, g_fbt_boost_pct + 18);
				} else if (q2q < div_u64(target_ns * 80ULL, 100ULL)) {
					/* Comfortable headroom -> ease down gently */
					g_fbt_boost_pct = max(0, g_fbt_boost_pct - 5);
				}
			}
		}
		r->last_enq_start_ns = now;
	} else {
		r->last_enq_end_ns = now;
	}
}

/* --- /proc/perfmgr/perf_ioctl --- */
static long perf_ioctl_handler(struct file *filp, unsigned int cmd, unsigned long arg)
{
	unsigned int nr = _IOC_NR(cmd);
	unsigned int sz = _IOC_SIZE(cmd);
	struct fpsgo_package pkg;
	unsigned long flags;
	u64 now;
	bool need_work = false;
	bool copy_back = false;
	bool wake_fps = false;
	bool wake_active = false;

	if (sz == sizeof(pkg)) {
		if (copy_from_user(&pkg, (void __user *)arg, sizeof(pkg)))
			return -EFAULT;
	} else {
		memset(&pkg, 0, sizeof(pkg));
	}

	now = ktime_get_ns();

	switch (nr) {
	case NR_FPSGO_QUEUE:
		spin_lock_irqsave(&fpsgo_lock, flags);
		fpsgo_on_queue_locked(pkg.tid ? pkg.tid : current->pid,
				      pkg.start, pkg.identifier ? pkg.identifier : pkg.buf_id,
				      now, &wake_fps, &wake_active);
		need_work = true;
		spin_unlock_irqrestore(&fpsgo_lock, flags);
		break;

	case NR_FPSGO_DEQUEUE:
		spin_lock_irqsave(&fpsgo_lock, flags);
		if (pkg.start) {
			struct render_slot *r = find_or_alloc_render_locked(
				pkg.tid ? pkg.tid : current->pid,
				pkg.identifier ? pkg.identifier : pkg.buf_id, now);
			r->last_deq_start_ns = now;
			r->last_seen_ns = now;
		}
		spin_unlock_irqrestore(&fpsgo_lock, flags);
		break;

	case NR_FPSGO_SWAP_BUFFER:
		spin_lock_irqsave(&fpsgo_lock, flags);
		fpsgo_on_queue_locked(pkg.tid ? pkg.tid : current->pid, 1, pkg.buf_id,
				      now, &wake_fps, &wake_active);
		need_work = true;
		spin_unlock_irqrestore(&fpsgo_lock, flags);
		break;

	case NR_FPSGO_VSYNC:
	case NR_FPSGO_VSYNC_PERIOD:
		if (pkg.frame_time >= 4000000ULL && pkg.frame_time <= 50000000ULL) {
			spin_lock_irqsave(&fpsgo_lock, flags);
			g_vsync_period_ns = pkg.frame_time;
			spin_unlock_irqrestore(&fpsgo_lock, flags);
		}
		break;

	case NR_FPSGO_TOUCH:
		if (pkg.start) {
			spin_lock_irqsave(&fpsgo_lock, flags);
			g_touch_until_ns = now + (u64)TOUCH_BOOST_MS * NSEC_PER_MSEC;
			need_work = true;
			spin_unlock_irqrestore(&fpsgo_lock, flags);
		}
		break;

	case NR_FPSGO_QUEUE_CONNECT:
		if (pkg.connected_api == 0) {
			int i;
			spin_lock_irqsave(&fpsgo_lock, flags);
			for (i = 0; i < MAX_RENDERS; i++) {
				if (renders[i].used && renders[i].tid == pkg.tid)
					renders[i].used = false;
			}
			spin_unlock_irqrestore(&fpsgo_lock, flags);
		}
		break;

	case NR_FPSGO_GET_ENABLE:
		pkg.enable = g_fpsgo_enable;
		copy_back = true;
		break;

	case NR_FPSGO_GET_FPS: {
		/*
		 * Blocking event wait used by mtkpower_applist-service (APPListFPS).
		 * libperfctl_vendor.so xgfGetFPS reads:
		 *   *pid = pkg.tid   (offset 0)
		 *   *fps = pkg.start (offset 4)
		 */
		u32 seq = READ_ONCE(g_fps_seq);
		int ret;

		ret = wait_event_interruptible(g_fps_wq,
					       g_exiting || READ_ONCE(g_fps_seq) != seq);
		if (ret)
			return ret;
		if (g_exiting)
			return -ENODEV;

		spin_lock_irqsave(&fpsgo_lock, flags);
		pkg.tid = g_pub_pid;
		pkg.start = (u32)g_pub_fps;
		pkg.value1 = g_pub_fps;
		spin_unlock_irqrestore(&fpsgo_lock, flags);
		copy_back = true;
		break;
	}

	case NR_FPSGO_GET_FSTB_ACTIVE: {
		int i, active = 0;

		spin_lock_irqsave(&fpsgo_lock, flags);
		for (i = 0; i < MAX_RENDERS; i++) {
			if (renders[i].used && (now - renders[i].last_seen_ns) <= RENDER_STALE_NS) {
				active = 1;
				break;
			}
		}
		spin_unlock_irqrestore(&fpsgo_lock, flags);
		pkg.active = active;
		copy_back = true;
		break;
	}

	case NR_FPSGO_WAIT_FSTB_ACTIVE: {
		u32 seq = READ_ONCE(g_active_seq);
		int ret;

		ret = wait_event_interruptible(g_active_wq,
					       g_exiting || READ_ONCE(g_active_seq) != seq);
		if (ret)
			return ret;
		if (g_exiting)
			return -ENODEV;

		spin_lock_irqsave(&fpsgo_lock, flags);
		pkg.active = g_fstb_active;
		spin_unlock_irqrestore(&fpsgo_lock, flags);
		copy_back = true;
		break;
	}

	case NR_FPSGO_GET_CMD: {
		/* Blocking event wait used by xgfGetCmd */
		int ret = wait_event_interruptible(g_cmd_wq, g_exiting);
		if (ret)
			return ret;
		return -ENODEV;
	}

	default:
		/* Gracefully accept BQID, ACQUIRE, BUFFER_COUNT, PRODUCER_INFO, SBE_RESCUE, etc. */
		break;
	}

	if (wake_fps)
		wake_up_interruptible(&g_fps_wq);
	if (wake_active)
		wake_up_interruptible(&g_active_wq);

	if (need_work && !g_exiting) {
		schedule_work(&g_apply_work);
		mod_delayed_work(system_wq, &g_idle_work, msecs_to_jiffies(IDLE_RELEASE_MS));
	}

	if (copy_back && sz == sizeof(pkg)) {
		if (copy_to_user((void __user *)arg, &pkg, sizeof(pkg)))
			return -EFAULT;
	}
	return 0;
}

static long other_ioctl_handler(struct file *filp, unsigned int cmd, unsigned long arg)
{
	return 0;
}

static long powerhal_ioctl_handler(struct file *filp, unsigned int cmd, unsigned long arg)
{
	unsigned int nr = _IOC_NR(cmd);
	int val = 0;

	if (nr == 3 && _IOC_SIZE(cmd) == sizeof(int)) {
		if (!copy_from_user(&val, (void __user *)arg, sizeof(val)))
			g_dsu_sport_mode = val;
	}
	return 0;
}

static int dummy_proc_open(struct inode *inode, struct file *file)
{
	return 0;
}

static const struct proc_ops perf_ioctl_fops = {
	.proc_open = dummy_proc_open,
	.proc_ioctl = perf_ioctl_handler,
	.proc_compat_ioctl = perf_ioctl_handler,
};

static const struct proc_ops other_ioctl_fops = {
	.proc_open = dummy_proc_open,
	.proc_ioctl = other_ioctl_handler,
	.proc_compat_ioctl = other_ioctl_handler,
};

static const struct proc_ops powerhal_ioctl_fops = {
	.proc_open = dummy_proc_open,
	.proc_ioctl = powerhal_ioctl_handler,
	.proc_compat_ioctl = powerhal_ioctl_handler,
};

/* --- /proc/perfmgr/boost_ctrl/topo_ctrl/ --- */
static int topo_is_bl_show(struct seq_file *m, void *v)
{
	seq_puts(m, "1\n");
	return 0;
}

static int topo_nr_clusters_show(struct seq_file *m, void *v)
{
	seq_printf(m, "%d\n", NUM_CLUSTERS);
	return 0;
}

static int topo_cpus_per_cluster_show(struct seq_file *m, void *v)
{
	int c;

	/* Exact format verified in libpowerhal.so get_cputopo_cpu_info: strtok(" ") + base-10 bitmask */
	for (c = 0; c < NUM_CLUSTERS; c++)
		seq_printf(m, "cluster%d %u\n", c, cluster_cpu_mask[c]);
	return 0;
}

static int topo_is_bl_open(struct inode *i, struct file *f) { return single_open(f, topo_is_bl_show, NULL); }
static int topo_nr_open(struct inode *i, struct file *f) { return single_open(f, topo_nr_clusters_show, NULL); }
static int topo_cpus_open(struct inode *i, struct file *f) { return single_open(f, topo_cpus_per_cluster_show, NULL); }

static const struct proc_ops topo_is_bl_fops = { .proc_open = topo_is_bl_open, .proc_read = seq_read, .proc_lseek = seq_lseek, .proc_release = single_release };
static const struct proc_ops topo_nr_fops = { .proc_open = topo_nr_open, .proc_read = seq_read, .proc_lseek = seq_lseek, .proc_release = single_release };
static const struct proc_ops topo_cpus_fops = { .proc_open = topo_cpus_open, .proc_read = seq_read, .proc_lseek = seq_lseek, .proc_release = single_release };

/* --- /proc/powerhal_cpu_ctrl/perfserv_freq & /proc/perfmgr/boost_ctrl/cpu_ctrl/perfserv_freq --- */
static int perfserv_freq_show(struct seq_file *m, void *v)
{
	int c;

	mutex_lock(&qos_lock);
	for (c = 0; c < NUM_CLUSTERS; c++)
		seq_printf(m, "cluster%d: ph_min=%d ph_max=%d fbt_min=%d\n",
			   c, g_ph_req_min[c], g_ph_req_max[c], g_cur_fbt_min[c]);
	mutex_unlock(&qos_lock);
	return 0;
}

static ssize_t perfserv_freq_write(struct file *filp, const char __user *ubuf, size_t cnt, loff_t *ppos)
{
	char buf[128];
	int vals[12];
	int n = 0;
	char *p, *tok;

	if (cnt == 0 || cnt >= sizeof(buf))
		return -EINVAL;
	if (copy_from_user(buf, ubuf, cnt))
		return -EFAULT;
	buf[cnt] = '\0';

	p = buf;
	while ((tok = strsep(&p, " \t\r\n")) != NULL && n < ARRAY_SIZE(vals)) {
		int v;
		if (!*tok)
			continue;
		if (kstrtoint(tok, 10, &v) == 0)
			vals[n++] = v;
	}

	if (n == 0)
		return cnt;

	mutex_lock(&qos_lock);
	if (n % 3 == 0 && (n == 3 || n == 6 || n == 9)) {
		/* PowerHAL format: "cluster min max [cluster min max ...]" */
		int i;
		for (i = 0; i + 2 < n; i += 3) {
			int cid = vals[i];
			if (cid >= 0 && cid < NUM_CLUSTERS) {
				g_ph_req_min[cid] = vals[i + 1];
				g_ph_req_max[cid] = vals[i + 2];
			}
		}
		apply_powerhal_qos_locked();
	} else if (n == NUM_CLUSTERS * 2) {
		/* Legacy format: "min0 max0 min1 max1 min2 max2" */
		int c;
		for (c = 0; c < NUM_CLUSTERS; c++) {
			g_ph_req_min[c] = vals[c * 2];
			g_ph_req_max[c] = vals[c * 2 + 1];
		}
		apply_powerhal_qos_locked();
	}
	mutex_unlock(&qos_lock);
	return cnt;
}

static int perfserv_freq_open(struct inode *i, struct file *f) { return single_open(f, perfserv_freq_show, NULL); }

static const struct proc_ops perfserv_freq_fops = {
	.proc_open = perfserv_freq_open,
	.proc_read = seq_read,
	.proc_write = perfserv_freq_write,
	.proc_lseek = seq_lseek,
	.proc_release = single_release,
};

/* Simple generic int proc sink for eas_ctrl nodes */
static int eas_dummy_show(struct seq_file *m, void *v) { seq_puts(m, "0\n"); return 0; }
static ssize_t eas_dummy_write(struct file *f, const char __user *b, size_t c, loff_t *p) { return c; }
static int eas_dummy_open(struct inode *i, struct file *f) { return single_open(f, eas_dummy_show, NULL); }
static const struct proc_ops eas_dummy_fops = {
	.proc_open = eas_dummy_open,
	.proc_read = seq_read,
	.proc_write = eas_dummy_write,
	.proc_lseek = seq_lseek,
	.proc_release = single_release,
};

/* --- /sys/kernel/fpsgo/{common,fbt,fstb,composer,minitop}/ --- */
#define FPSGO_INT_ATTR(_name, _var, _trigger) \
static ssize_t _name##_show(struct kobject *kobj, struct kobj_attribute *attr, char *buf) \
{ return scnprintf(buf, PAGE_SIZE, "%d\n", _var); } \
static ssize_t _name##_store(struct kobject *kobj, struct kobj_attribute *attr, const char *buf, size_t count) \
{ int v; if (kstrtoint(buf, 10, &v) == 0) { _var = v; if (_trigger && !g_exiting) schedule_work(&g_apply_work); } return count; } \
static struct kobj_attribute attr_##_name = __ATTR(_name, 0664, _name##_show, _name##_store)

#define FPSGO_STR_SINK_ATTR(_name) \
static ssize_t _name##_show(struct kobject *kobj, struct kobj_attribute *attr, char *buf) \
{ return scnprintf(buf, PAGE_SIZE, "\n"); } \
static ssize_t _name##_store(struct kobject *kobj, struct kobj_attribute *attr, const char *buf, size_t count) \
{ return count; } \
static struct kobj_attribute attr_##_name = __ATTR(_name, 0664, _name##_show, _name##_store)

/* common */
FPSGO_INT_ATTR(fpsgo_enable, g_fpsgo_enable, 1);
FPSGO_INT_ATTR(force_onoff, g_force_onoff, 0);
FPSGO_INT_ATTR(stop_boost, g_stop_boost, 1);
FPSGO_INT_ATTR(gpu_block_boost, g_gpu_block_boost, 1);

static struct attribute *common_attrs[] = {
	&attr_fpsgo_enable.attr,
	&attr_force_onoff.attr,
	&attr_stop_boost.attr,
	&attr_gpu_block_boost.attr,
	NULL,
};
static const struct attribute_group common_group = { .attrs = common_attrs };

/* fbt */
FPSGO_INT_ATTR(boost_ta, g_boost_ta, 0);
FPSGO_INT_ATTR(ultra_rescue, g_ultra_rescue, 0);
FPSGO_INT_ATTR(llf_task_policy, g_llf_task_policy, 0);
FPSGO_INT_ATTR(light_loading_policy, g_light_loading_policy, 0);
FPSGO_INT_ATTR(switch_idleprefer, g_switch_idleprefer, 0);
FPSGO_INT_ATTR(thrm_temp_th, g_thrm_temp_th, 0);
FPSGO_INT_ATTR(thrm_limit_cpu, g_thrm_limit_cpu, 0);
FPSGO_INT_ATTR(thrm_sub_cpu, g_thrm_sub_cpu, 0);
FPSGO_INT_ATTR(thrm_enable, g_thrm_enable, 0);
FPSGO_INT_ATTR(limit_cfreq, g_limit_cfreq, 1);
FPSGO_INT_ATTR(limit_rfreq, g_limit_rfreq, 1);
FPSGO_INT_ATTR(limit_cfreq_m, g_limit_cfreq_m, 0);
FPSGO_INT_ATTR(limit_rfreq_m, g_limit_rfreq_m, 0);
FPSGO_INT_ATTR(enable_ceiling, g_enable_ceiling, 0);
FPSGO_STR_SINK_ATTR(fbt_attr_by_pid);
FPSGO_STR_SINK_ATTR(fbt_attr_by_tid);

static struct attribute *fbt_attrs[] = {
	&attr_boost_ta.attr,
	&attr_ultra_rescue.attr,
	&attr_llf_task_policy.attr,
	&attr_light_loading_policy.attr,
	&attr_switch_idleprefer.attr,
	&attr_thrm_temp_th.attr,
	&attr_thrm_limit_cpu.attr,
	&attr_thrm_sub_cpu.attr,
	&attr_thrm_enable.attr,
	&attr_limit_cfreq.attr,
	&attr_limit_rfreq.attr,
	&attr_limit_cfreq_m.attr,
	&attr_limit_rfreq_m.attr,
	&attr_enable_ceiling.attr,
	&attr_fbt_attr_by_pid.attr,
	&attr_fbt_attr_by_tid.attr,
	NULL,
};
static const struct attribute_group fbt_group = { .attrs = fbt_attrs };

/* fstb */
FPSGO_INT_ATTR(jump_check_q_pct, g_jump_check_q_pct, 0);
FPSGO_INT_ATTR(margin_mode, g_margin_mode, 0);
FPSGO_INT_ATTR(margin_mode_gpu, g_margin_mode_gpu, 0);
FPSGO_INT_ATTR(margin_mode_dbnc_a, g_margin_mode_dbnc_a, 0);
FPSGO_INT_ATTR(margin_mode_dbnc_b, g_margin_mode_dbnc_b, 0);
FPSGO_INT_ATTR(fstb_self_ctrl_fps_enable, g_fstb_self_ctrl_fps_enable, 0);
FPSGO_INT_ATTR(tfps_to_powerhal_enable, g_tfps_to_powerhal_enable, 0);
FPSGO_INT_ATTR(fstb_level, g_fstb_target_fps, 0);
FPSGO_STR_SINK_ATTR(fstb_fps_list);
FPSGO_STR_SINK_ATTR(fstb_soft_level);
FPSGO_STR_SINK_ATTR(clear_video_pid);
FPSGO_STR_SINK_ATTR(fstb_self_ctrl_fps_enable_by_pid);
FPSGO_STR_SINK_ATTR(fstb_target_fps_detect_enable_by_render);
FPSGO_STR_SINK_ATTR(fstb_target_fps_policy_enable_by_process);

static ssize_t fpsgo_status_show(struct kobject *kobj, struct kobj_attribute *attr, char *buf)
{
	unsigned long flags;
	u64 now = ktime_get_ns();
	int i, len = 0;

	len += scnprintf(buf + len, PAGE_SIZE - len,
			 "enable=%d boost_pct=%d gpu_load=%u gpu_bound=%d fbt_min=[%d,%d,%d] ph_min=[%d,%d,%d] gpu_floor=%d vsync_ns=%llu\n",
			 g_fpsgo_enable, g_fbt_boost_pct, g_gpu_load_ema, g_gpu_bound ? 1 : 0,
			 g_cur_fbt_min[0], g_cur_fbt_min[1], g_cur_fbt_min[2],
			 g_ph_req_min[0], g_ph_req_min[1], g_ph_req_min[2],
			 g_cur_fbt_gpu_floor, g_vsync_period_ns);

	spin_lock_irqsave(&fpsgo_lock, flags);
	for (i = 0; i < MAX_RENDERS; i++) {
		if (!renders[i].used || (now - renders[i].last_seen_ns) > RENDER_STALE_NS)
			continue;
		len += scnprintf(buf + len, PAGE_SIZE - len,
				 "tid=%u tgid=%u fps=%d target=%d q2q_us=%llu avg_q2q_us=%llu\n",
				 renders[i].tid, renders[i].tgid,
				 renders[i].cur_fps, renders[i].target_fps,
				 div_u64(renders[i].last_q2q_ns, 1000),
				 div_u64(renders[i].avg_q2q_ns, 1000));
	}
	spin_unlock_irqrestore(&fpsgo_lock, flags);
	return len;
}
static struct kobj_attribute attr_fpsgo_status = __ATTR_RO(fpsgo_status);

static struct attribute *fstb_attrs[] = {
	&attr_jump_check_q_pct.attr,
	&attr_margin_mode.attr,
	&attr_margin_mode_gpu.attr,
	&attr_margin_mode_dbnc_a.attr,
	&attr_margin_mode_dbnc_b.attr,
	&attr_fstb_self_ctrl_fps_enable.attr,
	&attr_tfps_to_powerhal_enable.attr,
	&attr_fstb_level.attr,
	&attr_fstb_fps_list.attr,
	&attr_fstb_soft_level.attr,
	&attr_clear_video_pid.attr,
	&attr_fstb_self_ctrl_fps_enable_by_pid.attr,
	&attr_fstb_target_fps_detect_enable_by_render.attr,
	&attr_fstb_target_fps_policy_enable_by_process.attr,
	&attr_fpsgo_status.attr,
	NULL,
};
static const struct attribute_group fstb_group = { .attrs = fstb_attrs };

/* composer */
FPSGO_INT_ATTR(fpsgo_control, g_fpsgo_control, 0);
FPSGO_STR_SINK_ATTR(fpsgo_control_by_process);
FPSGO_STR_SINK_ATTR(fpsgo_control_by_render);
FPSGO_STR_SINK_ATTR(fpsgo_no_boost_by_process);
FPSGO_STR_SINK_ATTR(fpsgo_no_boost_by_thread);
FPSGO_STR_SINK_ATTR(set_ui_ctrl);
FPSGO_STR_SINK_ATTR(bypass_non_SF_by_pid);
FPSGO_STR_SINK_ATTR(control_api_mask_by_pid);
FPSGO_STR_SINK_ATTR(control_hwui_by_pid);
FPSGO_STR_SINK_ATTR(dep_loading_thr_by_pid);
FPSGO_STR_SINK_ATTR(app_cam_fps_align_margin_by_pid);
FPSGO_STR_SINK_ATTR(app_cam_time_align_ratio_by_pid);
FPSGO_STR_SINK_ATTR(cam_bypass_window_ms_by_pid);

static struct attribute *composer_attrs[] = {
	&attr_fpsgo_control.attr,
	&attr_fpsgo_control_by_process.attr,
	&attr_fpsgo_control_by_render.attr,
	&attr_fpsgo_no_boost_by_process.attr,
	&attr_fpsgo_no_boost_by_thread.attr,
	&attr_set_ui_ctrl.attr,
	&attr_bypass_non_SF_by_pid.attr,
	&attr_control_api_mask_by_pid.attr,
	&attr_control_hwui_by_pid.attr,
	&attr_dep_loading_thr_by_pid.attr,
	&attr_app_cam_fps_align_margin_by_pid.attr,
	&attr_app_cam_time_align_ratio_by_pid.attr,
	&attr_cam_bypass_window_ms_by_pid.attr,
	NULL,
};
static const struct attribute_group composer_group = { .attrs = composer_attrs };

/* minitop */
FPSGO_INT_ATTR(enable, g_minitop_enable, 0);
static struct attribute *minitop_attrs[] = { &attr_enable.attr, NULL };
static const struct attribute_group minitop_group = { .attrs = minitop_attrs };

/* Kobjects & proc directories */
static struct kobject *fpsgo_kobj;
static struct kobject *common_kobj, *fbt_kobj, *fstb_kobj, *composer_kobj, *minitop_kobj;
static struct proc_dir_entry *perfmgr_dir, *boost_ctrl_dir, *topo_ctrl_dir, *cpu_ctrl_dir, *eas_ctrl_dir;
static struct proc_dir_entry *powerhal_cpu_dir, *perfmgr_powerhal_dir;

static const char *const eas_ctrl_nodes[] = {
	"perfserv_uclamp_min", "perfserv_fg_uclamp_min", "perfserv_bg_uclamp_min",
	"perfserv_ta_uclamp_min", "perf_uclamp_min", "perf_fg_uclamp_min",
	"perf_bg_uclamp_min", "perf_ta_uclamp_min", "sched_boost", "cpu_prefer",
};

static int __init mtk_fpsgo_73_init(void)
{
	int i, ret;

	INIT_WORK(&g_apply_work, apply_fbt_qos_work_fn);
	INIT_DELAYED_WORK(&g_idle_work, idle_watchdog_work_fn);
	INIT_DELAYED_WORK(&g_init_qos_work, init_qos_work_fn);

	/* 1. /proc/perfmgr tree */
	perfmgr_dir = proc_mkdir("perfmgr", NULL);
	if (perfmgr_dir) {
		proc_create("perf_ioctl", 0666, perfmgr_dir, &perf_ioctl_fops);
		proc_create("fpsgo_other2comp_ioctl", 0666, perfmgr_dir, &other_ioctl_fops);
		proc_create("fpsgo_other2fstb_ioctl", 0666, perfmgr_dir, &other_ioctl_fops);
		proc_create("fpsgo_other2xgf_ioctl", 0666, perfmgr_dir, &other_ioctl_fops);

		boost_ctrl_dir = proc_mkdir("boost_ctrl", perfmgr_dir);
		if (boost_ctrl_dir) {
			topo_ctrl_dir = proc_mkdir("topo_ctrl", boost_ctrl_dir);
			if (topo_ctrl_dir) {
				proc_create("is_big_little", 0444, topo_ctrl_dir, &topo_is_bl_fops);
				proc_create("nr_clusters", 0444, topo_ctrl_dir, &topo_nr_fops);
				proc_create("cpus_per_cluster", 0444, topo_ctrl_dir, &topo_cpus_fops);
			}
			cpu_ctrl_dir = proc_mkdir("cpu_ctrl", boost_ctrl_dir);
			if (cpu_ctrl_dir)
				proc_create("perfserv_freq", 0664, cpu_ctrl_dir, &perfserv_freq_fops);

			eas_ctrl_dir = proc_mkdir("eas_ctrl", boost_ctrl_dir);
			if (eas_ctrl_dir) {
				for (i = 0; i < ARRAY_SIZE(eas_ctrl_nodes); i++)
					proc_create(eas_ctrl_nodes[i], 0664, eas_ctrl_dir, &eas_dummy_fops);
			}
		}
	}

	/* 2. /proc/powerhal_cpu_ctrl & /proc/perfmgr_powerhal */
	powerhal_cpu_dir = proc_mkdir("powerhal_cpu_ctrl", NULL);
	if (powerhal_cpu_dir)
		proc_create("perfserv_freq", 0664, powerhal_cpu_dir, &perfserv_freq_fops);

	perfmgr_powerhal_dir = proc_mkdir("perfmgr_powerhal", NULL);
	if (perfmgr_powerhal_dir)
		proc_create("ioctl_powerhal", 0666, perfmgr_powerhal_dir, &powerhal_ioctl_fops);

	/* 3. /sys/kernel/fpsgo tree */
	fpsgo_kobj = kobject_create_and_add("fpsgo", kernel_kobj);
	if (fpsgo_kobj) {
		common_kobj = kobject_create_and_add("common", fpsgo_kobj);
		if (common_kobj) {
			ret = sysfs_create_group(common_kobj, &common_group);
			if (ret) pr_warn(MTK_FPSGO_TAG " common sysfs err %d\n", ret);
		}
		fbt_kobj = kobject_create_and_add("fbt", fpsgo_kobj);
		if (fbt_kobj) {
			ret = sysfs_create_group(fbt_kobj, &fbt_group);
			if (ret) pr_warn(MTK_FPSGO_TAG " fbt sysfs err %d\n", ret);
		}
		fstb_kobj = kobject_create_and_add("fstb", fpsgo_kobj);
		if (fstb_kobj) {
			ret = sysfs_create_group(fstb_kobj, &fstb_group);
			if (ret) pr_warn(MTK_FPSGO_TAG " fstb sysfs err %d\n", ret);
		}
		composer_kobj = kobject_create_and_add("composer", fpsgo_kobj);
		if (composer_kobj) {
			ret = sysfs_create_group(composer_kobj, &composer_group);
			if (ret) pr_warn(MTK_FPSGO_TAG " composer sysfs err %d\n", ret);
		}
		minitop_kobj = kobject_create_and_add("minitop", fpsgo_kobj);
		if (minitop_kobj) {
			ret = sysfs_create_group(minitop_kobj, &minitop_group);
			if (ret) pr_warn(MTK_FPSGO_TAG " minitop sysfs err %d\n", ret);
		}
	}

	/* Initialize freq_qos (retry asynchronously if cpufreq policies aren't ready yet) */
	mutex_lock(&qos_lock);
	if (ensure_qos_init_locked() == -EPROBE_DEFER)
		schedule_delayed_work(&g_init_qos_work, msecs_to_jiffies(1000));
	mutex_unlock(&qos_lock);

	pr_info(MTK_FPSGO_TAG " initialized (perfmgr + fpsgo sysfs + freq_qos + gpufreq LIMIT_FPSGO)\n");
	return 0;
}

static void __exit mtk_fpsgo_73_exit(void)
{
	int c;

	g_exiting = true;
	wake_up_interruptible_all(&g_fps_wq);
	wake_up_interruptible_all(&g_cmd_wq);
	wake_up_interruptible_all(&g_active_wq);
	cancel_delayed_work_sync(&g_init_qos_work);
	cancel_delayed_work_sync(&g_idle_work);
	cancel_work_sync(&g_apply_work);

	mutex_lock(&qos_lock);
	if (g_cur_fbt_gpu_floor != GPUPPM_RESET_IDX) {
		gpufreq_set_limit(TARGET_DEFAULT, LIMIT_FPSGO, GPUPPM_KEEP_IDX, GPUPPM_RESET_IDX);
		g_cur_fbt_gpu_floor = GPUPPM_RESET_IDX;
	}
	if (g_qos_ready) {
		for (c = 0; c < NUM_CLUSTERS; c++) {
			freq_qos_remove_request(&g_ph_min_req[c]);
			freq_qos_remove_request(&g_ph_max_req[c]);
			freq_qos_remove_request(&g_fbt_min_req[c]);
			freq_qos_remove_request(&g_fbt_max_req[c]);
		}
		g_qos_ready = false;
	}
	mutex_unlock(&qos_lock);

	if (minitop_kobj) { sysfs_remove_group(minitop_kobj, &minitop_group); kobject_put(minitop_kobj); }
	if (composer_kobj) { sysfs_remove_group(composer_kobj, &composer_group); kobject_put(composer_kobj); }
	if (fstb_kobj) { sysfs_remove_group(fstb_kobj, &fstb_group); kobject_put(fstb_kobj); }
	if (fbt_kobj) { sysfs_remove_group(fbt_kobj, &fbt_group); kobject_put(fbt_kobj); }
	if (common_kobj) { sysfs_remove_group(common_kobj, &common_group); kobject_put(common_kobj); }
	if (fpsgo_kobj) kobject_put(fpsgo_kobj);

	if (perfmgr_powerhal_dir) remove_proc_subtree("perfmgr_powerhal", NULL);
	if (powerhal_cpu_dir) remove_proc_subtree("powerhal_cpu_ctrl", NULL);
	if (perfmgr_dir) remove_proc_subtree("perfmgr", NULL);
}

module_init(mtk_fpsgo_73_init);
module_exit(mtk_fpsgo_73_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("xaga-vendor-port");
MODULE_DESCRIPTION("Linux 7.3 MTK FPSGO, PerfMgr & PowerHAL CPU/GPU QoS bridge for MT6895");
