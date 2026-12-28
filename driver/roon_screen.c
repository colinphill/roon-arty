// SPDX-License-Identifier: GPL-2.0
/*
 * Framebuffer for the now-playing screen of the Arty Z7 Roon endpoint.
 *
 * Two 1280x720 XRGB8888 pictures. FBIOPAN_DISPLAY to yoffset 0 or 720 returns
 * once the hardware has let go of the other picture, so it is then free to
 * draw in. Starts blanked: the output is black and memory is not read.
 * Separate from the audio driver; loading or removing it does not disturb sound.
 */
#include <linux/dma-mapping.h>
#include <linux/fb.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/wait.h>

#define XRES	1280
#define YRES	720
#define STRIDE	(XRES * 4)
#define FB_SIZE	PAGE_ALIGN(STRIDE * YRES * 2)

#define REG_ID		0x00
#define  HW_ID		0x52415343	/* "RASC" */
#define REG_CTRL	0x08
#define  CTRL_ENABLE	BIT(0)
#define REG_STATUS	0x0c
#define  STAT_LOCKED	BIT(0)
#define  STAT_PENDING	BIT(1)
#define  STAT_BUSY	BIT(2)
#define REG_IRQ_EN	0x10
#define REG_IRQ_STAT	0x14
#define  IRQ_FRAME	BIT(0)
#define  IRQ_LATE	BIT(1)
#define  IRQ_BUS_ERROR	BIT(2)
#define REG_BASE	0x18
#define REG_LATE	0x1c

struct roon_screen {
	struct device *dev;
	void __iomem *regs;
	void *virt;
	dma_addr_t dma;
	wait_queue_head_t wait;
	unsigned int frames;		/* frame interrupts seen */
	u32 palette[16];
	bool stuck;			/* hardware never confirmed it stopped */
};

static irqreturn_t rs_irq(int irq, void *data)
{
	struct roon_screen *rs = data;
	u32 stat = readl(rs->regs + REG_IRQ_STAT) & readl(rs->regs + REG_IRQ_EN);

	if (!stat)
		return IRQ_NONE;
	writel(stat, rs->regs + REG_IRQ_STAT);
	if (stat & IRQ_BUS_ERROR)
		dev_err_ratelimited(rs->dev, "bus error reading the picture\n");
	if (stat & IRQ_FRAME) {
		WRITE_ONCE(rs->frames, rs->frames + 1);
		wake_up_all(&rs->wait);
	}
	return IRQ_HANDLED;
}

/* Wait for the next frame, or for a flip to be taken up. Called under the fb lock. */
static int rs_wait(struct roon_screen *rs, bool flip)
{
	unsigned int start;
	long left;

	writel(IRQ_FRAME, rs->regs + REG_IRQ_STAT);
	start = READ_ONCE(rs->frames);
	writel(IRQ_FRAME | IRQ_BUS_ERROR, rs->regs + REG_IRQ_EN);
	left = wait_event_timeout(rs->wait,
				  flip ? !(readl(rs->regs + REG_STATUS) & STAT_PENDING)
				       : READ_ONCE(rs->frames) != start,
				  msecs_to_jiffies(200));
	writel(IRQ_BUS_ERROR, rs->regs + REG_IRQ_EN);
	return left ? 0 : -ETIMEDOUT;	/* the pixel clock has stopped */
}

static int rs_check_var(struct fb_var_screeninfo *var, struct fb_info *info)
{
	struct fb_var_screeninfo want = info->var;

	if (var->xres > XRES || var->yres > YRES || var->xres_virtual > XRES ||
	    var->yres_virtual > 2 * YRES || var->bits_per_pixel > 32 ||
	    var->yoffset + YRES > 2 * YRES)
		return -EINVAL;
	want.xoffset = 0;
	want.yoffset = var->yoffset;
	want.activate = var->activate;
	*var = want;			/* there is only one mode */
	return 0;
}

static int rs_pan(struct fb_var_screeninfo *var, struct fb_info *info)
{
	struct roon_screen *rs = info->par;

	wmb();				/* the picture, before its address */
	writel(rs->dma + var->yoffset * STRIDE, rs->regs + REG_BASE);
	return rs_wait(rs, true);
}

static int rs_blank(int blank, struct fb_info *info)
{
	struct roon_screen *rs = info->par;

	writel(blank == FB_BLANK_UNBLANK ? CTRL_ENABLE : 0, rs->regs + REG_CTRL);
	return 0;
}

static int rs_ioctl(struct fb_info *info, unsigned int cmd, unsigned long arg)
{
	return cmd == FBIO_WAITFORVSYNC ? rs_wait(info->par, false) : -ENOTTY;
}

static int rs_mmap(struct fb_info *info, struct vm_area_struct *vma)
{
	struct roon_screen *rs = info->par;

	return dma_mmap_wc(rs->dev, vma, rs->virt, rs->dma, FB_SIZE);
}

static ssize_t rs_read(struct fb_info *info, char __user *buf, size_t count, loff_t *ppos)
{
	struct roon_screen *rs = info->par;

	return simple_read_from_buffer(buf, count, ppos, rs->virt, FB_SIZE);
}

static ssize_t rs_write(struct fb_info *info, const char __user *buf, size_t count, loff_t *ppos)
{
	struct roon_screen *rs = info->par;

	if (*ppos >= FB_SIZE)
		return count ? -ENOSPC : 0;
	return simple_write_to_buffer(rs->virt, FB_SIZE, ppos, buf, count);
}

static int rs_setcolreg(unsigned int reg, unsigned int r, unsigned int g, unsigned int b,
			unsigned int transp, struct fb_info *info)
{
	if (reg >= 16)
		return -EINVAL;
	((u32 *)info->pseudo_palette)[reg] = (r >> 8) << 16 | (g >> 8) << 8 | b >> 8;
	return 0;
}

/* Stop reading memory. False if the hardware does not confirm it. */
static bool rs_stop(struct roon_screen *rs)
{
	u32 v;

	writel(0, rs->regs + REG_CTRL);
	writel(0, rs->regs + REG_IRQ_EN);
	return !readl_poll_timeout(rs->regs + REG_STATUS, v, !(v & STAT_BUSY), 10, 100000);
}

/* Runs when the last user has closed the device */
static void rs_destroy(struct fb_info *info)
{
	struct roon_screen *rs = info->par;

	if (!rs->stuck)
		dma_free_wc(rs->dev, FB_SIZE, rs->virt, rs->dma);
	framebuffer_release(info);
}

static const struct fb_ops rs_ops = {
	.owner = THIS_MODULE,
	.fb_read = rs_read,
	.fb_write = rs_write,
	.fb_check_var = rs_check_var,
	.fb_setcolreg = rs_setcolreg,
	.fb_blank = rs_blank,
	.fb_pan_display = rs_pan,
	.fb_ioctl = rs_ioctl,
	.fb_mmap = rs_mmap,
	.fb_destroy = rs_destroy,
};

static ssize_t late_frames_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct fb_info *info = dev_get_drvdata(dev);
	struct roon_screen *rs = info->par;

	return sysfs_emit(buf, "%u\n", readl(rs->regs + REG_LATE));
}
static DEVICE_ATTR_RO(late_frames);
static struct attribute *rs_attrs[] = { &dev_attr_late_frames.attr, NULL };
ATTRIBUTE_GROUPS(rs);

static int rs_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct roon_screen *rs;
	struct fb_info *info;
	void __iomem *regs;
	int irq, ret;

	regs = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(regs))
		return PTR_ERR(regs);
	irq = platform_get_irq(pdev, 0);
	if (irq < 0)
		return irq;
	if (readl(regs + REG_ID) != HW_ID)
		return dev_err_probe(dev, -ENODEV, "no screen hardware found, ID %#x\n",
				     readl(regs + REG_ID));
	ret = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(32));
	if (ret)
		return ret;

	info = framebuffer_alloc(sizeof(*rs), dev);
	if (!info)
		return -ENOMEM;
	rs = info->par;
	rs->dev = dev;
	rs->regs = regs;
	init_waitqueue_head(&rs->wait);
	if (!rs_stop(rs)) {
		ret = -EBUSY;
		goto free_info;
	}
	rs->virt = dma_alloc_wc(dev, FB_SIZE, &rs->dma, GFP_KERNEL);	/* zeroed: black */
	if (!rs->virt) {
		ret = -ENOMEM;
		goto free_info;
	}
	writel(rs->dma, regs + REG_BASE);

	strscpy(info->fix.id, "roon-screen", sizeof(info->fix.id));
	info->fix.type = FB_TYPE_PACKED_PIXELS;
	info->fix.visual = FB_VISUAL_TRUECOLOR;
	info->fix.accel = FB_ACCEL_NONE;
	info->fix.ypanstep = YRES;
	info->fix.line_length = STRIDE;
	info->fix.smem_start = rs->dma;
	info->fix.smem_len = FB_SIZE;
	info->var = (struct fb_var_screeninfo) {
		.xres = XRES, .yres = YRES, .xres_virtual = XRES, .yres_virtual = 2 * YRES,
		.bits_per_pixel = 32,
		.red = { 16, 8 }, .green = { 8, 8 }, .blue = { 0, 8 },
		.activate = FB_ACTIVATE_NOW, .vmode = FB_VMODE_NONINTERLACED,
		.pixclock = 13468,
		.left_margin = 220, .right_margin = 110, .hsync_len = 40,
		.upper_margin = 20, .lower_margin = 5, .vsync_len = 5,
		.sync = FB_SYNC_HOR_HIGH_ACT | FB_SYNC_VERT_HIGH_ACT,
	};
	info->fbops = &rs_ops;
	info->flags = FBINFO_VIRTFB | FBINFO_HWACCEL_YPAN;
	info->screen_buffer = rs->virt;
	info->screen_size = FB_SIZE;
	info->pseudo_palette = rs->palette;
	platform_set_drvdata(pdev, info);

	ret = devm_request_irq(dev, irq, rs_irq, 0, "roon-screen", rs);
	if (ret)
		goto free_mem;
	writel(IRQ_BUS_ERROR, regs + REG_IRQ_EN);
	ret = register_framebuffer(info);
	if (ret)
		goto free_mem;
	dev_info(dev, "/dev/fb%d ready, 1280x720\n", info->node);
	return 0;

free_mem:
	writel(0, regs + REG_IRQ_EN);
	dma_free_wc(dev, FB_SIZE, rs->virt, rs->dma);
free_info:
	framebuffer_release(info);
	return ret;
}

static void rs_remove(struct platform_device *pdev)
{
	struct fb_info *info = platform_get_drvdata(pdev);
	struct roon_screen *rs = info->par;

	if (!rs_stop(rs)) {
		/* Better to lose the memory than have it read after reuse */
		dev_err(&pdev->dev, "hardware did not stop, keeping its memory\n");
		rs->stuck = true;
	}
	devm_free_irq(&pdev->dev, platform_get_irq(pdev, 0), rs);
	unregister_framebuffer(info);
}

static void rs_shutdown(struct platform_device *pdev)
{
	struct fb_info *info = platform_get_drvdata(pdev);

	rs_stop(info->par);
}

static const struct of_device_id rs_of_match[] = {
	{ .compatible = "roon-arty,hdmi-screen-1.0" },
	{ }
};
MODULE_DEVICE_TABLE(of, rs_of_match);

static struct platform_driver rs_driver = {
	.probe = rs_probe,
	.remove = rs_remove,
	.shutdown = rs_shutdown,
	.driver = {
		.name = "roon-screen",
		.of_match_table = rs_of_match,
		.dev_groups = rs_groups,
		.suppress_bind_attrs = true,	/* rmmod waits for users, unbind would not */
	},
};
module_platform_driver(rs_driver);

MODULE_DESCRIPTION("Now-playing screen for the Arty Z7 Roon endpoint");
MODULE_LICENSE("GPL");
