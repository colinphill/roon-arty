// SPDX-License-Identifier: GPL-2.0
/*
 * ALSA driver for the Arty Z7 HDMI audio transmitter.
 *
 * One playback device: S32_LE PCM (24 significant bits) in 2, 6 or 8 channels
 * at 44.1 to 192 kHz, and native DSD64 as DSD_U32_BE in 2 or 6 channels.
 * What is offered follows the receiver's EDID.
 *
 * "modprobe roon_hdmi stub=1" registers the same device with a timer in place
 * of the hardware. It logs what an application sends and needs no board.
 *
 * Register map: docs/registers.md
 */
#include <linux/bitfield.h>
#include <linux/delay.h>
#include <linux/dma-mapping.h>
#include <linux/hrtimer.h>
#include <linux/i2c.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/version.h>
#include <linux/workqueue.h>
#include <sound/control.h>
#include <sound/core.h>
#include <sound/info.h>
#include <sound/jack.h>
#include <sound/pcm.h>
#include <sound/pcm_params.h>

#define REG_ID		0x00
#define REG_CTRL	0x08
#define  CTRL_AUDIO	BIT(0)
#define  CTRL_RUN	BIT(1)
#define  CTRL_FLUSH	BIT(2)
#define REG_STATUS	0x0c
#define  STAT_LOCKED	BIT(0)
#define  STAT_HPD	BIT(1)
#define  STAT_FLUSHED	BIT(2)
#define  STAT_BUSY	BIT(3)
#define REG_IRQ_EN	0x10
#define REG_IRQ_STAT	0x14
#define  IRQ_PERIOD	BIT(0)
#define  IRQ_HPD	BIT(1)
#define  IRQ_UNDERRUN	BIT(2)
#define  IRQ_BUS	BIT(3)
#define  IRQ_OVERFLOW	BIT(4)
#define  IRQ_ALL	GENMASK(4, 0)
#define REG_FMT		0x18
#define REG_N		0x1c
#define REG_CTS		0x20
#define REG_MODULUS	0x24
#define REG_SLOTS	0x28
#define REG_PREROLL	0x2c
#define REG_BASE	0x30
#define REG_SIZE	0x34
#define REG_PERIOD	0x38
#define REG_POS		0x3c
#define REG_LEVEL	0x40
#define REG_TARGET	0x44
#define REG_UNDERRUNS	0x48

#define HW_ID		0x52414844	/* "RAHD" */
#define BURST_BYTES	128
#define FIFO_WORDS	1024		/* 64-bit words */
#define BUFFER_MAX	(1024 * 1024)
#define PERIOD_MIN	2048
#define DSD64_RATE	88200		/* 2.8224 MHz / 32 bits */

#define ELD_MAX		128
#define EDID_BLOCK	128
#define EDID_MAX_BLOCKS	4

static bool stub;
module_param(stub, bool, 0444);
MODULE_PARM_DESC(stub, "Create a software-only device for testing applications");

static bool ignore_edid;
module_param(ignore_edid, bool, 0444);
MODULE_PARM_DESC(ignore_edid, "Offer every format whatever the receiver reports");

static uint preroll_ms = 300;
module_param(preroll_ms, uint, 0644);
MODULE_PARM_DESC(preroll_ms, "Silence sent after a format change while the receiver locks");

struct roon_mode {
	bool dsd;
	u8 channels;
	u32 rate;
};

static const struct roon_mode roon_modes[] = {
	{ false, 2, 44100 }, { false, 2, 48000 }, { false, 2, 88200 },
	{ false, 2, 96000 }, { false, 2, 176400 }, { false, 2, 192000 },
	{ false, 6, 44100 }, { false, 6, 48000 }, { false, 6, 88200 },
	{ false, 6, 96000 }, { false, 6, 176400 }, { false, 6, 192000 },
	{ false, 8, 44100 }, { false, 8, 48000 }, { false, 8, 88200 },
	{ false, 8, 96000 }, { false, 8, 176400 }, { false, 8, 192000 },
	{ true, 2, DSD64_RATE }, { true, 6, DSD64_RATE },
};

/* Everything the transmitter needs to know about a stream. */
struct roon_cfg {
	u32 fmt, n, cts, modulus, slots;
};

struct roon_hdmi {
	struct device *dev;
	void __iomem *regs;		/* NULL in stub mode */
	struct i2c_adapter *ddc;
	struct snd_card *card;
	struct snd_pcm *pcm;
	struct snd_jack *jack;
	struct snd_kcontrol *eld_ctl;
	struct delayed_work hpd_work;

	struct mutex lock;		/* eld, modes */
	u8 eld[ELD_MAX];
	int eld_len;			/* 0 when no receiver is known */
	char monitor[14];
	u32 modes;			/* bit per roon_modes[] entry */

	struct snd_pcm_substream *substream;
	struct roon_cfg cfg;		/* what the hardware is sending */
	bool cfg_live;
	u32 ctrl;

	/* stub mode */
	struct hrtimer timer;
	ktime_t start;
	u64 base_frames;
	ktime_t period_time;
	bool running;
	bool logged;
	u8 active;			/* channels seen carrying a signal */
};

static u32 rh_read(struct roon_hdmi *rh, u32 reg)
{
	return readl(rh->regs + reg);
}

static void rh_write(struct roon_hdmi *rh, u32 reg, u32 val)
{
	writel(val, rh->regs + reg);
}

static void rh_ctrl(struct roon_hdmi *rh, u32 val)
{
	rh->ctrl = val;
	rh_write(rh, REG_CTRL, val);
}

/* ---- Receiver capabilities ---------------------------------------------- */

/* Short Audio Descriptor: format, max channels, rate mask */
static bool sad_allows(const u8 *sad, const struct roon_mode *m)
{
	static const u32 rates[] = { 32000, 44100, 48000, 88200, 96000, 176400, 192000 };
	u32 fs = m->dsd ? m->rate / 2 : m->rate;	/* DSD rate is given as fs = bits / 64 */
	int i;

	if (((sad[0] >> 3) & 0xf) != (m->dsd ? 9 : 1))
		return false;
	if ((sad[0] & 7) + 1 < m->channels)
		return false;
	for (i = 0; i < ARRAY_SIZE(rates); i++)
		if (rates[i] == fs)
			return sad[1] & BIT(i);
	return false;
}

static u32 modes_from_sads(const u8 *sads, int count, bool basic_audio)
{
	u32 modes = 0;
	int i, j;

	for (i = 0; i < ARRAY_SIZE(roon_modes); i++) {
		const struct roon_mode *m = &roon_modes[i];

		for (j = 0; j < count; j++)
			if (sad_allows(sads + 3 * j, m))
				modes |= BIT(i);
		if (basic_audio && !m->dsd && m->channels == 2 && m->rate <= 48000)
			modes |= BIT(i);
	}
	return modes;
}

/* Turn an EDID into ELD bytes and a mode mask. */
static void parse_edid(struct roon_hdmi *rh, const u8 *edid, int blocks)
{
	u8 *eld = rh->eld;
	u8 sads[3 * 15];
	int nsad = 0, spk = 0, len, b, i;
	bool basic = false, hdmi = false;
	char name[14] = "";

	for (i = 54; i <= 108; i += 18) {
		const u8 *d = edid + i;

		if (!d[0] && !d[1] && !d[2] && d[3] == 0xfc) {
			strscpy(name, d + 5, sizeof(name));
			name[strcspn(name, "\n")] = 0;
			strim(name);
		}
	}

	for (b = 1; b < blocks; b++) {
		const u8 *ext = edid + b * EDID_BLOCK;
		int end = min_t(int, ext[2], 127);

		if (ext[0] != 0x02 || ext[1] < 3)
			continue;
		basic |= ext[3] & BIT(6);
		for (i = 4; i < end; i += 1 + (ext[i] & 0x1f)) {
			int tag = ext[i] >> 5, n = ext[i] & 0x1f;

			if (i + n >= end)
				break;
			if (tag == 1) {
				int k = min(n / 3, 15 - nsad);

				memcpy(sads + 3 * nsad, ext + i + 1, 3 * k);
				nsad += k;
			} else if (tag == 4 && n >= 1) {
				spk = ext[i + 1];
			} else if (tag == 3 && n >= 3 && ext[i + 1] == 0x03 &&
				   ext[i + 2] == 0x0c && ext[i + 3] == 0x00) {
				hdmi = true;
			}
		}
	}

	len = strlen(name);
	memset(eld, 0, ELD_MAX);
	eld[0] = 2 << 3;			/* ELD version 2 */
	eld[2] = DIV_ROUND_UP(16 + len + 3 * nsad, 4);
	eld[4] = (3 << 5) | len;		/* CEA-861-B or later, name length */
	eld[5] = nsad << 4;			/* connection type HDMI */
	eld[7] = spk;
	memcpy(eld + 16, edid + 8, 4);		/* manufacturer and product */
	memcpy(eld + 20, name, len);
	memcpy(eld + 20 + len, sads, 3 * nsad);
	rh->eld_len = 4 + 4 * eld[2];
	strscpy(rh->monitor, name, sizeof(rh->monitor));
	rh->modes = hdmi ? modes_from_sads(sads, nsad, basic) : 0;

	dev_info(rh->dev, "receiver \"%s\": %d audio descriptors, mode mask %#x%s\n",
		 name, nsad, rh->modes, hdmi ? "" : " (not HDMI, no audio)");
}

static int read_edid(struct roon_hdmi *rh, u8 *edid)
{
	int b, i, blocks = 1;

	for (b = 0; b < blocks; b++) {
		u8 seg = b / 2, off = (b & 1) * EDID_BLOCK, sum = 0;
		struct i2c_msg msgs[] = {
			{ .addr = 0x30, .flags = 0, .len = 1, .buf = &seg },
			{ .addr = 0x50, .flags = 0, .len = 1, .buf = &off },
			{ .addr = 0x50, .flags = I2C_M_RD, .len = EDID_BLOCK,
			  .buf = edid + b * EDID_BLOCK },
		};
		int first = seg ? 0 : 1, ret;	/* segment pointer only when needed */

		ret = i2c_transfer(rh->ddc, msgs + first, 3 - first);
		if (ret != 3 - first)
			return ret < 0 ? ret : -EIO;
		for (i = 0; i < EDID_BLOCK; i++)
			sum += edid[b * EDID_BLOCK + i];
		if (sum)
			return -EBADMSG;
		if (!b) {
			if (memcmp(edid, "\x00\xff\xff\xff\xff\xff\xff\x00", 8))
				return -EBADMSG;
			blocks = min(1 + edid[126], EDID_MAX_BLOCKS);
		}
	}
	return blocks;
}

static void rh_update_sink(struct roon_hdmi *rh, bool present)
{
	u8 *edid = NULL;
	int blocks = -ENODEV, tries;

	if (present && rh->ddc) {
		edid = kzalloc(EDID_BLOCK * EDID_MAX_BLOCKS, GFP_KERNEL);
		for (tries = 0; edid && tries < 4 && blocks < 0; tries++) {
			if (tries)
				msleep(100);
			blocks = read_edid(rh, edid);
		}
	}

	mutex_lock(&rh->lock);
	rh->eld_len = 0;
	rh->monitor[0] = 0;
	rh->modes = GENMASK(ARRAY_SIZE(roon_modes) - 1, 0);
	if (blocks > 0) {
		parse_edid(rh, edid, blocks);
		if (ignore_edid)
			rh->modes = GENMASK(ARRAY_SIZE(roon_modes) - 1, 0);
	} else if (present) {
		dev_warn(rh->dev, "cannot read EDID (%d), offering every format\n", blocks);
	}
	mutex_unlock(&rh->lock);
	kfree(edid);

	snd_jack_report(rh->jack, present ? SND_JACK_AVOUT : 0);
	snd_ctl_notify(rh->card, SNDRV_CTL_EVENT_MASK_VALUE | SNDRV_CTL_EVENT_MASK_INFO,
		       &rh->eld_ctl->id);
}

static void rh_hpd_work(struct work_struct *work)
{
	struct roon_hdmi *rh = container_of(work, struct roon_hdmi, hpd_work.work);

	rh_update_sink(rh, rh_read(rh, REG_STATUS) & STAT_HPD);
}

static int eld_info(struct snd_kcontrol *kc, struct snd_ctl_elem_info *info)
{
	struct roon_hdmi *rh = snd_kcontrol_chip(kc);

	info->type = SNDRV_CTL_ELEM_TYPE_BYTES;
	mutex_lock(&rh->lock);
	info->count = rh->eld_len;
	mutex_unlock(&rh->lock);
	return 0;
}

static int eld_get(struct snd_kcontrol *kc, struct snd_ctl_elem_value *v)
{
	struct roon_hdmi *rh = snd_kcontrol_chip(kc);

	mutex_lock(&rh->lock);
	memset(v->value.bytes.data, 0, sizeof(v->value.bytes.data));
	memcpy(v->value.bytes.data, rh->eld, rh->eld_len);
	mutex_unlock(&rh->lock);
	return 0;
}

static const struct snd_kcontrol_new eld_control = {
	.iface = SNDRV_CTL_ELEM_IFACE_PCM,
	.name = "ELD",
	.access = SNDRV_CTL_ELEM_ACCESS_READ | SNDRV_CTL_ELEM_ACCESS_VOLATILE,
	.info = eld_info,
	.get = eld_get,
};

/* Same file name and field names as the HD-audio driver, which players parse. */
static void eld_proc(struct snd_info_entry *entry, struct snd_info_buffer *buf)
{
	struct roon_hdmi *rh = entry->private_data;
	const u8 *sad;
	int i, n;

	mutex_lock(&rh->lock);
	snd_iprintf(buf, "monitor_present\t\t%d\n", rh->eld_len > 0);
	snd_iprintf(buf, "eld_valid\t\t%d\n", rh->eld_len > 0);
	if (rh->eld_len > 0) {
		n = rh->eld[5] >> 4;
		snd_iprintf(buf, "monitor_name\t\t%s\n", rh->monitor);
		snd_iprintf(buf, "connection_type\t\tHDMI\n");
		snd_iprintf(buf, "speakers\t\t[0x%x]\n", rh->eld[7]);
		snd_iprintf(buf, "sad_count\t\t%d\n", n);
		sad = rh->eld + 20 + (rh->eld[4] & 0x1f);
		for (i = 0; i < n; i++, sad += 3) {
			snd_iprintf(buf, "sad%d_coding_type\t[0x%x]\n", i, (sad[0] >> 3) & 0xf);
			snd_iprintf(buf, "sad%d_channels\t\t%d\n", i, (sad[0] & 7) + 1);
			snd_iprintf(buf, "sad%d_rates\t\t[0x%x]\n", i, sad[1] & 0x7f);
		}
	}
	mutex_unlock(&rh->lock);
}

/* ---- PCM ---------------------------------------------------------------- */

static const struct snd_pcm_hardware roon_hw = {
	.info = SNDRV_PCM_INFO_MMAP | SNDRV_PCM_INFO_MMAP_VALID |
		SNDRV_PCM_INFO_INTERLEAVED | SNDRV_PCM_INFO_BLOCK_TRANSFER |
		SNDRV_PCM_INFO_PAUSE,
	.formats = SNDRV_PCM_FMTBIT_S32_LE | SNDRV_PCM_FMTBIT_DSD_U32_BE,
	.rates = SNDRV_PCM_RATE_44100 | SNDRV_PCM_RATE_48000 | SNDRV_PCM_RATE_88200 |
		 SNDRV_PCM_RATE_96000 | SNDRV_PCM_RATE_176400 | SNDRV_PCM_RATE_192000,
	.rate_min = 44100,
	.rate_max = 192000,
	.channels_min = 2,
	.channels_max = 8,
	.buffer_bytes_max = BUFFER_MAX,
	.period_bytes_min = PERIOD_MIN,
	.period_bytes_max = BUFFER_MAX / 2,
	.periods_min = 2,
	.periods_max = BUFFER_MAX / PERIOD_MIN,
	.fifo_size = FIFO_WORDS * 8,
};

/* Keep format, channels and rate consistent with the modes on offer. */
static int roon_rule(struct snd_pcm_hw_params *p, struct snd_pcm_hw_rule *rule)
{
	u32 modes = (u32)(uintptr_t)rule->private;
	struct snd_mask *fmt = hw_param_mask(p, SNDRV_PCM_HW_PARAM_FORMAT);
	struct snd_interval *ch = hw_param_interval(p, SNDRV_PCM_HW_PARAM_CHANNELS);
	struct snd_interval *rate = hw_param_interval(p, SNDRV_PCM_HW_PARAM_RATE);
	unsigned int list[ARRAY_SIZE(roon_modes)];
	struct snd_mask allowed;
	int i, n = 0;

	snd_mask_none(&allowed);
	for (i = 0; i < ARRAY_SIZE(roon_modes); i++) {
		const struct roon_mode *m = &roon_modes[i];
		snd_pcm_format_t f = m->dsd ? SNDRV_PCM_FORMAT_DSD_U32_BE :
					      SNDRV_PCM_FORMAT_S32_LE;

		if (!(modes & BIT(i)) || !snd_mask_test_format(fmt, f) ||
		    !snd_interval_test(ch, m->channels) || !snd_interval_test(rate, m->rate))
			continue;
		snd_mask_set_format(&allowed, f);
		list[n++] = rule->var == SNDRV_PCM_HW_PARAM_RATE ? m->rate : m->channels;
	}

	if (rule->var == SNDRV_PCM_HW_PARAM_FORMAT)
		return snd_mask_refine(fmt, &allowed);
	return snd_interval_list(rule->var == SNDRV_PCM_HW_PARAM_RATE ? rate : ch, n, list, 0);
}

static int roon_open(struct snd_pcm_substream *ss)
{
	struct roon_hdmi *rh = snd_pcm_substream_chip(ss);
	struct snd_pcm_runtime *rt = ss->runtime;
	static const int vars[] = {
		SNDRV_PCM_HW_PARAM_FORMAT, SNDRV_PCM_HW_PARAM_CHANNELS, SNDRV_PCM_HW_PARAM_RATE,
	};
	u32 modes;
	int i, ret;

	mutex_lock(&rh->lock);
	modes = rh->modes;
	mutex_unlock(&rh->lock);
	if (!modes)
		return -ENODEV;

	rt->hw = roon_hw;
	for (i = 0; i < ARRAY_SIZE(vars); i++) {
		ret = snd_pcm_hw_rule_add(rt, 0, vars[i], roon_rule, (void *)(uintptr_t)modes,
					  vars[(i + 1) % 3], vars[(i + 2) % 3], -1);
		if (ret < 0)
			return ret;
	}
	/* The DMA works in whole 128-byte bursts. */
	ret = snd_pcm_hw_constraint_step(rt, 0, SNDRV_PCM_HW_PARAM_PERIOD_BYTES, BURST_BYTES);
	if (ret < 0)
		return ret;
	ret = snd_pcm_hw_constraint_integer(rt, SNDRV_PCM_HW_PARAM_PERIODS);
	if (ret < 0)
		return ret;
	snd_pcm_hw_constraint_msbits(rt, 0, 32, 24);
	return 0;
}

static int rh_wait(struct roon_hdmi *rh, u32 mask, u32 want)
{
	u32 v;
	int ret = readl_poll_timeout(rh->regs + REG_STATUS, v, (v & mask) == want, 5, 20000);

	if (ret)
		dev_err(rh->dev, "transmitter not responding, status %#x\n", v);
	return ret;
}

/* Stop fetching and wait for the burst in flight. */
static int rh_stop_dma(struct roon_hdmi *rh)
{
	rh_ctrl(rh, rh->ctrl & ~CTRL_RUN);
	return rh_wait(rh, STAT_BUSY, 0);
}

static int roon_close(struct snd_pcm_substream *ss)
{
	return 0;
}

static int roon_sync_stop(struct snd_pcm_substream *ss)
{
	struct roon_hdmi *rh = snd_pcm_substream_chip(ss);

	if (!rh->regs) {
		hrtimer_cancel(&rh->timer);
		return 0;
	}
	synchronize_irq(ss->pcm->card->sync_irq);
	return rh_stop_dma(rh);
}

static void roon_make_cfg(struct snd_pcm_runtime *rt, struct roon_cfg *c)
{
	bool dsd = rt->format == SNDRV_PCM_FORMAT_DSD_U32_BE;
	u32 fs = dsd ? rt->rate / 2 : rt->rate;
	bool f48 = fs % 48000 == 0;
	u32 mult = fs / (f48 ? 48000 : 44100);
	u32 sf, csfreq, sp, ca;

	/* CEA-861 code for the InfoFrame; IEC 60958 code for channel status */
	switch (fs) {
	case 44100:	sf = 2; csfreq = 0x0; break;
	case 48000:	sf = 3; csfreq = 0x2; break;
	case 88200:	sf = 4; csfreq = 0x8; break;
	case 96000:	sf = 5; csfreq = 0xa; break;
	case 176400:	sf = 6; csfreq = 0xc; break;
	default:	sf = 7; csfreq = 0xe; break;
	}

	/*
	 * HDMI slots 1..8 are FL FR LFE FC, side/surround pair, rear pair.
	 * ALSA order is FL FR RL RR FC LFE SL SR; in 5.1 RL/RR is the only
	 * surround pair. One nibble per slot, 8 = silent.
	 */
	switch (rt->channels) {
	case 2:
		sp = 0x1; ca = 0x00; c->slots = 0x88888810;
		break;
	case 6:
		sp = 0x7; ca = 0x0b; c->slots = 0x88324510;
		break;
	default:
		sp = 0xf; ca = 0x13; c->slots = 0x32764510;
		break;
	}

	c->n = (f48 ? 6144 : 6272) * mult;
	c->cts = f48 ? 74250 : 82500;
	c->modulus = c->cts * (dsd ? 56 : 128);
	c->fmt = dsd | (rt->channels > 2) << 1 | sp << 2 | rt->channels << 6 |
		 (rt->channels - 1) << 10 | (dsd ? sf : 0) << 13 | csfreq << 16 | ca << 20;
}

static int roon_prepare(struct snd_pcm_substream *ss)
{
	struct roon_hdmi *rh = snd_pcm_substream_chip(ss);
	struct snd_pcm_runtime *rt = ss->runtime;
	u32 period = snd_pcm_lib_period_bytes(ss);
	struct roon_cfg cfg = {};
	u32 target, packets;
	bool same;
	int ret;

	if (!rh->regs) {
		rh->base_frames = 0;
		rh->active = 0;
		rh->logged = false;
		rh->period_time = ns_to_ktime(div_u64((u64)rt->period_size * NSEC_PER_SEC, rt->rate));
		dev_info(rh->dev, "stream: %s, %u channels, %u frames/s, period %lu, buffer %lu\n",
			 snd_pcm_format_name(rt->format), rt->channels, rt->rate,
			 rt->period_size, rt->buffer_size);
		return 0;
	}

	roon_make_cfg(rt, &cfg);
	same = rh->cfg_live && !memcmp(&cfg, &rh->cfg, sizeof(cfg));

	ret = rh_stop_dma(rh);
	if (ret)
		return ret;
	/* With the format unchanged the link keeps running and the receiver stays locked. */
	rh->cfg_live = false;
	rh_ctrl(rh, CTRL_FLUSH | (same ? CTRL_AUDIO : 0));
	ret = rh_wait(rh, STAT_FLUSHED, STAT_FLUSHED);
	if (ret)
		return ret;

	if (!same) {
		packets = rt->format == SNDRV_PCM_FORMAT_DSD_U32_BE ? 100800 : rt->rate;
		usleep_range(50, 100);		/* the last packets of the old stream leave */
		rh_write(rh, REG_FMT, cfg.fmt);
		rh_write(rh, REG_N, cfg.n);
		rh_write(rh, REG_CTS, cfg.cts);
		rh_write(rh, REG_MODULUS, cfg.modulus);
		rh_write(rh, REG_SLOTS, cfg.slots);
		rh_write(rh, REG_PREROLL, min_t(u64, div_u64((u64)packets * preroll_ms, 1000), 0xfffff));
	}

	/* Keep about 2 ms in the FIFO, and never read ahead by more than a period. */
	target = rt->rate / 500 * (frames_to_bytes(rt, 1) / 8);
	target = clamp_t(u32, min(target, period / 8), 32, FIFO_WORDS - 32);

	rh_write(rh, REG_BASE, rt->dma_addr);
	rh_write(rh, REG_SIZE, snd_pcm_lib_buffer_bytes(ss));
	rh_write(rh, REG_PERIOD, period);
	rh_write(rh, REG_TARGET, target);
	rh_write(rh, REG_IRQ_STAT, IRQ_PERIOD | IRQ_UNDERRUN);
	rh_ctrl(rh, CTRL_AUDIO);
	ret = rh_wait(rh, STAT_FLUSHED, 0);
	if (ret)
		return ret;

	rh->cfg = cfg;
	rh->cfg_live = true;
	return 0;
}

static u64 stub_frames(struct roon_hdmi *rh)
{
	u64 ns = rh->running ? ktime_to_ns(ktime_sub(ktime_get(), rh->start)) : 0;

	return rh->base_frames + mul_u64_u64_div_u64(ns, rh->substream->runtime->rate, NSEC_PER_SEC);
}

static int roon_trigger(struct snd_pcm_substream *ss, int cmd)
{
	struct roon_hdmi *rh = snd_pcm_substream_chip(ss);

	switch (cmd) {
	case SNDRV_PCM_TRIGGER_START:
	case SNDRV_PCM_TRIGGER_PAUSE_RELEASE:
		rh->substream = ss;
		if (rh->regs) {
			rh_ctrl(rh, rh->ctrl | CTRL_RUN);
		} else {
			rh->start = ktime_get();
			rh->running = true;
			hrtimer_start(&rh->timer, rh->period_time, HRTIMER_MODE_REL_SOFT);
		}
		return 0;
	case SNDRV_PCM_TRIGGER_STOP:
	case SNDRV_PCM_TRIGGER_PAUSE_PUSH:
		if (rh->regs) {
			/* what is already in the FIFO still plays */
			rh_ctrl(rh, rh->ctrl & ~CTRL_RUN);
		} else {
			rh->base_frames = stub_frames(rh);
			rh->running = false;
			hrtimer_try_to_cancel(&rh->timer);
			dev_info(rh->dev, "stopped after %llu frames, channels with signal: %#x\n",
				 rh->base_frames, rh->active);
		}
		return 0;
	}
	return -EINVAL;
}

static snd_pcm_uframes_t roon_pointer(struct snd_pcm_substream *ss)
{
	struct roon_hdmi *rh = snd_pcm_substream_chip(ss);
	struct snd_pcm_runtime *rt = ss->runtime;
	u64 frames;
	u32 rem;

	if (rh->regs) {
		rt->delay = bytes_to_frames(rt, rh_read(rh, REG_LEVEL) * 8);
		return bytes_to_frames(rt, rh_read(rh, REG_POS));
	}
	rh->substream = ss;
	frames = stub_frames(rh);
	div_u64_rem(frames, rt->buffer_size, &rem);
	return rem;
}

static const struct snd_pcm_ops roon_ops = {
	.open = roon_open,
	.close = roon_close,
	.prepare = roon_prepare,
	.trigger = roon_trigger,
	.sync_stop = roon_sync_stop,
	.pointer = roon_pointer,
};

/* Which channels carry something other than silence in the current period? */
static void stub_inspect(struct roon_hdmi *rh)
{
	struct snd_pcm_runtime *rt = rh->substream->runtime;
	bool dsd = rt->format == SNDRV_PCM_FORMAT_DSD_U32_BE;
	const u32 *buf = (const u32 *)rt->dma_area;
	u32 words = min_t(u32, rt->buffer_size * rt->channels, 4096 / 4 * rt->channels), i;

	if (!buf)
		return;
	for (i = rt->channels; i < words; i++) {
		/* DSD silence is a repeating byte pattern, PCM silence is zero */
		if (dsd ? buf[i] != buf[i - rt->channels] : buf[i] != 0)
			rh->active |= BIT(i % rt->channels);
	}
	if (rh->active && !rh->logged) {
		rh->logged = true;
		dev_info(rh->dev, "signal present, first frame %*ph\n",
			 min_t(int, 4 * rt->channels, 32), buf);
	}
}

static enum hrtimer_restart stub_timer(struct hrtimer *t)
{
	struct roon_hdmi *rh = container_of(t, struct roon_hdmi, timer);

	if (!READ_ONCE(rh->running))
		return HRTIMER_NORESTART;
	stub_inspect(rh);
	snd_pcm_period_elapsed(rh->substream);
	if (!READ_ONCE(rh->running))
		return HRTIMER_NORESTART;
	hrtimer_forward_now(t, rh->period_time);
	return HRTIMER_RESTART;
}

static irqreturn_t roon_irq(int irq, void *data)
{
	struct roon_hdmi *rh = data;
	u32 stat = rh_read(rh, REG_IRQ_STAT) & IRQ_ALL;

	if (!stat)
		return IRQ_NONE;
	rh_write(rh, REG_IRQ_STAT, stat);

	if ((stat & IRQ_PERIOD) && rh->substream && (rh->ctrl & CTRL_RUN))
		snd_pcm_period_elapsed(rh->substream);
	if (stat & IRQ_HPD)
		mod_delayed_work(system_wq, &rh->hpd_work, msecs_to_jiffies(200));
	if (stat & (IRQ_UNDERRUN | IRQ_BUS | IRQ_OVERFLOW))
		dev_warn_ratelimited(rh->dev, "transfer fault %#x, %u underruns so far\n",
				     stat, rh_read(rh, REG_UNDERRUNS));
	return IRQ_HANDLED;
}

/* ---- Probe -------------------------------------------------------------- */

static const struct snd_pcm_chmap_elem roon_chmaps[] = {
	{ .channels = 2, .map = { SNDRV_CHMAP_FL, SNDRV_CHMAP_FR } },
	{ .channels = 6, .map = { SNDRV_CHMAP_FL, SNDRV_CHMAP_FR, SNDRV_CHMAP_RL,
				  SNDRV_CHMAP_RR, SNDRV_CHMAP_FC, SNDRV_CHMAP_LFE } },
	{ .channels = 8, .map = { SNDRV_CHMAP_FL, SNDRV_CHMAP_FR, SNDRV_CHMAP_RL,
				  SNDRV_CHMAP_RR, SNDRV_CHMAP_FC, SNDRV_CHMAP_LFE,
				  SNDRV_CHMAP_SL, SNDRV_CHMAP_SR } },
	{ }
};

/*
 * Stub mode presents the EDID of a typical receiver: 7.1 PCM to 192 kHz / 24
 * bits, 5.1 DSD64, and two compressed formats this driver ignores.
 */
static void stub_sink(struct roon_hdmi *rh)
{
	static const u8 name[] = "\x00\x00\x00\xfc\x00Stub AVR\n    ";
	static const u8 cea[] = {
		0x02, 0x03, 0x23, 0x40,		/* CEA-861 block, basic audio */
		0x2c, 0x09, 0x7f, 0x07, 0x0f, 0x7f, 0x07, 0x15, 0x07, 0x50, 0x4d, 0x02, 0x00,
		0x83, 0x4f, 0x00, 0x00,		/* speakers */
		0x65, 0x03, 0x0c, 0x00, 0x10, 0x00,	/* HDMI */
		0x47, 0x84, 0x10, 0x1f, 0x05, 0x14, 0x20, 0x21,	/* video */
	};
	u8 *edid = kzalloc(2 * EDID_BLOCK, GFP_KERNEL);

	if (!edid)
		return;
	memcpy(edid + 72, name, 18);
	memcpy(edid + EDID_BLOCK, cea, sizeof(cea));
	mutex_lock(&rh->lock);
	parse_edid(rh, edid, 2);
	mutex_unlock(&rh->lock);
	kfree(edid);
}

static void rh_quiesce(void *data)
{
	struct roon_hdmi *rh = data;

	if (rh->regs) {
		rh_write(rh, REG_IRQ_EN, 0);
		rh_ctrl(rh, CTRL_FLUSH);
	}
	cancel_delayed_work_sync(&rh->hpd_work);
}

static void put_ddc(void *data)
{
	i2c_put_adapter(data);
}

static int roon_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct roon_hdmi *rh;
	struct snd_card *card;
	struct snd_pcm *pcm;
	bool is_stub = !dev->of_node;
	int irq = 0, ret;

	if (stub && !is_stub)
		return -ENODEV;		/* the stub takes the place of the hardware */

	ret = snd_devm_card_new(dev, -1, "ArtyHDMI", THIS_MODULE,
				sizeof(*rh), &card);
	if (ret)
		return ret;
	rh = card->private_data;
	rh->dev = dev;
	rh->card = card;
	mutex_init(&rh->lock);
	INIT_DELAYED_WORK(&rh->hpd_work, rh_hpd_work);
	platform_set_drvdata(pdev, rh);

	if (!is_stub) {
		struct device_node *np;

		rh->regs = devm_platform_ioremap_resource(pdev, 0);
		if (IS_ERR(rh->regs))
			return PTR_ERR(rh->regs);
		irq = platform_get_irq(pdev, 0);
		if (irq < 0)
			return irq;
		if (rh_read(rh, REG_ID) != HW_ID)
			return dev_err_probe(dev, -ENODEV, "no transmitter found, ID %#x\n",
					     rh_read(rh, REG_ID));
		ret = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(32));
		if (ret)
			return ret;

		np = of_parse_phandle(dev->of_node, "ddc-i2c-bus", 0);
		if (np) {
			rh->ddc = of_get_i2c_adapter_by_node(np);
			of_node_put(np);
			if (!rh->ddc)
				return -EPROBE_DEFER;
			ret = devm_add_action_or_reset(dev, put_ddc, rh->ddc);
			if (ret)
				return ret;
		}
		rh_write(rh, REG_IRQ_EN, 0);
		rh_ctrl(rh, CTRL_FLUSH);
	}

	strscpy(card->driver, "roon-hdmi", sizeof(card->driver));
	strscpy(card->shortname, "Arty HDMI", sizeof(card->shortname));
	snprintf(card->longname, sizeof(card->longname), "Arty Z7 HDMI audio%s",
		 is_stub ? " (stub)" : "");

	ret = snd_pcm_new(card, "HDMI", 0, 1, 0, &pcm);
	if (ret)
		return ret;
	rh->pcm = pcm;
	pcm->private_data = rh;
	strscpy(pcm->name, "HDMI 0", sizeof(pcm->name));
	snd_pcm_set_ops(pcm, SNDRV_PCM_STREAM_PLAYBACK, &roon_ops);
	snd_pcm_set_managed_buffer_all(pcm, is_stub ? SNDRV_DMA_TYPE_VMALLOC : SNDRV_DMA_TYPE_DEV,
				       is_stub ? NULL : dev, BUFFER_MAX, BUFFER_MAX);

	ret = snd_pcm_add_chmap_ctls(pcm, SNDRV_PCM_STREAM_PLAYBACK, roon_chmaps, 8, 0, NULL);
	if (ret)
		return ret;
	rh->eld_ctl = snd_ctl_new1(&eld_control, rh);
	ret = snd_ctl_add(card, rh->eld_ctl);
	if (ret)
		return ret;
	ret = snd_jack_new(card, "HDMI/DP,pcm=0", SND_JACK_AVOUT, &rh->jack, true, false);
	if (ret)
		return ret;
	ret = snd_card_ro_proc_new(card, "eld#0.0", rh, eld_proc);
	if (ret)
		return ret;

	if (is_stub) {
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 13, 0)
		hrtimer_setup(&rh->timer, stub_timer, CLOCK_MONOTONIC, HRTIMER_MODE_REL_SOFT);
#else
		hrtimer_init(&rh->timer, CLOCK_MONOTONIC, HRTIMER_MODE_REL_SOFT);
		rh->timer.function = stub_timer;
#endif
		stub_sink(rh);
		snd_jack_report(rh->jack, SND_JACK_AVOUT);
	} else {
		rh_update_sink(rh, rh_read(rh, REG_STATUS) & STAT_HPD);
		ret = devm_request_irq(dev, irq, roon_irq, 0, "roon-hdmi", rh);
		if (ret)
			return ret;
		card->sync_irq = irq;
		ret = devm_add_action_or_reset(dev, rh_quiesce, rh);
		if (ret)
			return ret;
		rh_write(rh, REG_IRQ_STAT, IRQ_ALL);
		rh_write(rh, REG_IRQ_EN, IRQ_ALL);
	}

	ret = snd_card_register(card);
	if (ret)
		return ret;
	dev_info(dev, "%s ready%s\n", card->longname,
		 is_stub || (rh_read(rh, REG_STATUS) & STAT_LOCKED) ? "" : ", clocks NOT locked");
	return 0;
}

static const struct of_device_id roon_of_match[] = {
	{ .compatible = "roon-arty,hdmi-audio-1.0" },
	{ }
};
MODULE_DEVICE_TABLE(of, roon_of_match);

static struct platform_driver roon_driver = {
	.probe = roon_probe,
	.driver = {
		.name = "roon-hdmi",
		.of_match_table = roon_of_match,
	},
};

static struct platform_device *stub_dev;

static int __init roon_init(void)
{
	int ret = platform_driver_register(&roon_driver);

	if (ret || !stub)
		return ret;
	stub_dev = platform_device_register_simple("roon-hdmi", PLATFORM_DEVID_NONE, NULL, 0);
	if (IS_ERR(stub_dev)) {
		platform_driver_unregister(&roon_driver);
		return PTR_ERR(stub_dev);
	}
	return 0;
}
module_init(roon_init);

static void __exit roon_exit(void)
{
	platform_device_unregister(stub_dev);
	platform_driver_unregister(&roon_driver);
}
module_exit(roon_exit);

MODULE_DESCRIPTION("Arty Z7 HDMI audio transmitter (PCM and native DSD)");
MODULE_LICENSE("GPL");
