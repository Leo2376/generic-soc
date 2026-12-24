// SPDX-License-Identifier: GPL-2.0
/*
 * gpio-gsoc - GPIO driver for the generic-soc AXI-Lite GPIO bank.
 *
 * Register map (32-bit words):
 *   0x00 GPIO_OUT  rw  output latch
 *   0x04 GPIO_OE   rw  output enable, 1 = drive the pin
 *   0x08 GPIO_IN   ro  synchronized pin input
 *
 * Used by the microSD bit-bang bank (spi-gpio + mmc_spi) and the 8-pin
 * Pmod JA bank on the Nexys4 DDR board.
 */
#include <linux/gpio/driver.h>
#include <linux/io.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/platform_device.h>
#include <linux/property.h>
#include <linux/spinlock.h>

#define GSOC_GPIO_OUT	0x00
#define GSOC_GPIO_OE	0x04
#define GSOC_GPIO_IN	0x08

struct gsoc_gpio {
	struct gpio_chip gc;
	void __iomem *base;
	raw_spinlock_t lock;
};

static int gsoc_gpio_get(struct gpio_chip *gc, unsigned int off)
{
	struct gsoc_gpio *g = gpiochip_get_data(gc);

	return !!(readl(g->base + GSOC_GPIO_IN) & BIT(off));
}

static int gsoc_gpio_get_direction(struct gpio_chip *gc, unsigned int off)
{
	struct gsoc_gpio *g = gpiochip_get_data(gc);

	return (readl(g->base + GSOC_GPIO_OE) & BIT(off)) ?
		GPIO_LINE_DIRECTION_OUT : GPIO_LINE_DIRECTION_IN;
}

static void gsoc_gpio_set(struct gpio_chip *gc, unsigned int off, int val)
{
	struct gsoc_gpio *g = gpiochip_get_data(gc);
	unsigned long flags;
	u32 v;

	raw_spin_lock_irqsave(&g->lock, flags);
	v = readl(g->base + GSOC_GPIO_OUT);
	if (val)
		v |= BIT(off);
	else
		v &= ~BIT(off);
	writel(v, g->base + GSOC_GPIO_OUT);
	raw_spin_unlock_irqrestore(&g->lock, flags);
}

static int gsoc_gpio_direction_input(struct gpio_chip *gc, unsigned int off)
{
	struct gsoc_gpio *g = gpiochip_get_data(gc);
	unsigned long flags;
	u32 v;

	raw_spin_lock_irqsave(&g->lock, flags);
	v = readl(g->base + GSOC_GPIO_OE);
	v &= ~BIT(off);
	writel(v, g->base + GSOC_GPIO_OE);
	raw_spin_unlock_irqrestore(&g->lock, flags);
	return 0;
}

static int gsoc_gpio_direction_output(struct gpio_chip *gc, unsigned int off,
				      int val)
{
	struct gsoc_gpio *g = gpiochip_get_data(gc);
	unsigned long flags;
	u32 v;

	raw_spin_lock_irqsave(&g->lock, flags);
	/* latch the value before enabling the driver */
	pr_info("gsoc-gpio: dir_out off=%u val=%d\n", off, val);
	v = readl(g->base + GSOC_GPIO_OUT);
	if (val)
		v |= BIT(off);
	else
		v &= ~BIT(off);
	writel(v, g->base + GSOC_GPIO_OUT);
	v = readl(g->base + GSOC_GPIO_OE);
	v |= BIT(off);
	writel(v, g->base + GSOC_GPIO_OE);
	raw_spin_unlock_irqrestore(&g->lock, flags);
	return 0;
}

static int gsoc_gpio_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct gsoc_gpio *g;
	u32 ngpios = 8;
	int ret;

	g = devm_kzalloc(dev, sizeof(*g), GFP_KERNEL);
	if (!g)
		return -ENOMEM;

	g->base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(g->base))
		return PTR_ERR(g->base);

	device_property_read_u32(dev, "ngpios", &ngpios);

	raw_spin_lock_init(&g->lock);
	g->gc.label = dev_name(dev);
	g->gc.parent = dev;
	g->gc.owner = THIS_MODULE;
	g->gc.request = gpiochip_generic_request;
	g->gc.free = gpiochip_generic_free;
	g->gc.get_direction = gsoc_gpio_get_direction;
	g->gc.direction_input = gsoc_gpio_direction_input;
	g->gc.direction_output = gsoc_gpio_direction_output;
	g->gc.get = gsoc_gpio_get;
	g->gc.set = gsoc_gpio_set;
	g->gc.base = -1;
	g->gc.ngpio = ngpios;

	pr_info("gsoc-gpio: probe base=0x%p ngpios=%u\n", g->base, ngpios);
	ret = devm_gpiochip_add_data(dev, &g->gc, g);
	if (ret)
		return dev_err_probe(dev, ret, "gpiochip_add_data failed\n");

	platform_set_drvdata(pdev, g);
	return 0;
}

static const struct of_device_id gsoc_gpio_of_match[] = {
	{ .compatible = "gsoc,gpio-axi" },
	{ }
};
MODULE_DEVICE_TABLE(of, gsoc_gpio_of_match);

static struct platform_driver gsoc_gpio_driver = {
	.probe = gsoc_gpio_probe,
	.driver = {
		.name = "gpio-gsoc",
		.of_match_table = gsoc_gpio_of_match,
	},
};
module_platform_driver(gsoc_gpio_driver);

MODULE_AUTHOR("generic-soc");
MODULE_DESCRIPTION("generic-soc AXI-Lite GPIO bank");
MODULE_LICENSE("GPL");
