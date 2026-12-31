/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * of_get_named_gpio() was removed upstream; the downstream SDE DSI
 * code still asks for TE/ESD GPIOs by property name. Resolve the
 * phandle through the GPIO device registry and return the legacy
 * GPIO number the callers feed to gpio_to_irq()/gpio_request().
 */
#ifndef _COMPAT_LINUX_OF_GPIO_H
#define _COMPAT_LINUX_OF_GPIO_H

#include <linux/err.h>
#include <linux/gpio.h>
#include <linux/gpio/consumer.h>
#include <linux/gpio/driver.h>
#include <linux/of.h>

static inline int of_get_named_gpio(const struct device_node *np,
				    const char *propname, int index)
{
	struct of_phandle_args args;
	struct gpio_device *gdev;
	struct gpio_desc *desc;
	int rc;

	rc = of_parse_phandle_with_args(np, propname, "#gpio-cells",
					index, &args);
	if (rc)
		return rc;
	if (args.args_count < 1) {
		of_node_put(args.np);
		return -EINVAL;
	}
	gdev = gpio_device_find_by_fwnode(of_fwnode_handle(args.np));
	of_node_put(args.np);
	if (!gdev)
		return -EPROBE_DEFER;
	desc = gpio_device_get_desc(gdev, args.args[0]);
	gpio_device_put(gdev);
	if (IS_ERR(desc))
		return PTR_ERR(desc);
	return desc_to_gpio(desc);
}

#endif
