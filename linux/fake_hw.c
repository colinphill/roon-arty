/*
 * Imitates the FPGA register block inside the emulated board so the driver's
 * hardware path can be tested without an FPGA. The "registers" are a page of
 * RAM hidden from the kernel; interrupts are raised by setting the pending bit
 * in the interrupt controller.
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#define REGS 0x1f000000		/* above mem=448M */
#define GICD 0xf8f01000
#define IRQ  61			/* IRQ_F2P[0] */

int main(void)
{
	int fd = open("/dev/mem", O_RDWR | O_SYNC);
	volatile uint32_t *r = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, REGS);
	volatile uint32_t *g = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, GICD);
	double pos = 0, per = 0, last = 0;
	int running = 0;

	if (fd < 0 || r == MAP_FAILED || g == MAP_FAILED) {
		perror("fake_hw");
		return 1;
	}
	for (int i = 0; i < 64; i++)
		r[i] = 0;
	r[0] = 0x52414844;
	setvbuf(stdout, 0, _IOLBF, 0);
	puts("fake_hw ready");

	for (;;) {
		struct timespec ts;
		uint32_t ctrl = r[2];
		double now;

		clock_gettime(CLOCK_MONOTONIC, &ts);
		now = ts.tv_sec + ts.tv_nsec * 1e-9;
		r[3] = 3 | (ctrl & 4);			/* locked, hpd, flush ack */
		r[5] = 0;
		if (ctrl & 4)
			pos = per = 0;
		if ((ctrl & 2) && !running)
			printf("RUN ctrl=%x fmt=%07x n=%u cts=%u mod=%u slots=%08x pre=%u size=%u per=%u target=%u\n",
			       ctrl, r[6], r[7], r[8], r[9], r[10], r[11], r[13], r[14], r[17]);
		if ((ctrl & 2) && running) {
			double fs = 74.25e6 * r[7] / (128.0 * r[8]);
			double adv = (now - last) * fs * ((r[6] & 1) ? 2 : 1) * 4 * ((r[6] >> 6) & 15);

			pos += adv;
			per += adv;
			while (pos >= r[13])
				pos -= r[13];
			if (per >= r[14]) {
				while (per >= r[14])
					per -= r[14];
				r[5] = 1;
				if (r[4] & 1)
					g[(0x200 + 4 * (IRQ / 32)) / 4] = 1u << (IRQ % 32);
			}
		}
		r[15] = (uint32_t)pos & ~127u;
		r[16] = running ? r[17] : 0;
		running = !!(ctrl & 2);
		last = now;
		usleep(300);
	}
}
