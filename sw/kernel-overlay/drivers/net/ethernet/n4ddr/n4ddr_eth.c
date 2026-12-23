// SPDX-License-Identifier: GPL-2.0+
/*
 * n4ddr_eth.c - platform driver for the generic-soc RMII ethernet MAC
 * (rtl/eth_rmii.sv) on the Digilent Nexys4 DDR (SMSC LAN8720A PHY).
 *
 * Register API (see rtl/eth_rmii.sv header):
 *   0x00 ID        0x04 CTRL      0x08 STATUS    0x0C TX_LEN
 *   0x10 MAC_LO    0x14 MAC_HI    0x18 MDIO_CMD  0x1C MDIO_DATA
 *   0x20 RX_LEN    0x40 TX_DATA   0x44 RX_DATA
 */
#include <linux/module.h>
#include <linux/platform_device.h>
#include <linux/netdevice.h>
#include <linux/etherdevice.h>
#include <linux/ethtool.h>
#include <linux/interrupt.h>
#include <linux/of.h>
#include <linux/phy.h>
#include <linux/io.h>

#define REG_ID        0x00
#define REG_CTRL      0x04
#define REG_STATUS    0x08
#define REG_TX_LEN    0x0c
#define REG_MAC_LO    0x10
#define REG_MAC_HI    0x14
#define REG_MDIO_CMD  0x18
#define REG_MDIO_DATA 0x1c
#define REG_RX_LEN    0x20
#define REG_TX_DATA   0x40
#define REG_RX_DATA   0x44

/* CTRL */
#define CTRL_TX_START    BIT(0)
#define CTRL_RX_EN       BIT(1)
#define CTRL_PROMISC     BIT(2)
#define CTRL_LOOPBACK    BIT(3)
#define CTRL_TXIRQ_EN    BIT(4)
#define CTRL_RXIRQ_EN    BIT(5)
#define CTRL_TX_DONE_CLR BIT(8)
#define CTRL_RX_CLR      BIT(9)

/* STATUS */
#define ST_TX_DONE    BIT(0)
#define ST_RX_AVAIL   BIT(1)
#define ST_RX_FCS_ERR BIT(2)
#define ST_RX_DROP    BIT(3)
#define ST_MDIO_BUSY  BIT(4)

#define MAX_FRAME_WORDS 512 /* 2048 bytes, 32-bit words */

struct n4ddr_priv {
	void __iomem *base;
	struct net_device *ndev;
	struct mii_bus *mii;
	struct phy_device *phydev;
	struct napi_struct napi;
};

/* ------------------------------------------------------------------ */
/* MDIO (single CMD write latches phy/reg/op and start)               */
/* ------------------------------------------------------------------ */
static int n4ddr_mdio_read(struct mii_bus *bus, int phy_id, int reg)
{
	struct n4ddr_priv *priv = bus->priv;
	u32 v;
	int timeout = 1000000;

	writel((phy_id << 16) | (reg << 11), priv->base + REG_MDIO_CMD);
	do {
		v = readl(priv->base + REG_MDIO_DATA);
	} while (!(v & BIT(16)) && --timeout);
	if (!timeout)
		return -ETIMEDOUT;
	return v & 0xffff;
}

static int n4ddr_mdio_write(struct mii_bus *bus, int phy_id, int reg, u16 val)
{
	struct n4ddr_priv *priv = bus->priv;
	u32 v;
	int timeout = 1000000;

	writel(val, priv->base + REG_MDIO_DATA);
	writel((phy_id << 16) | (reg << 11) | BIT(10) | BIT(9),
	       priv->base + REG_MDIO_CMD);
	do {
		v = readl(priv->base + REG_MDIO_DATA);
	} while (!(v & BIT(16)) && --timeout);
	return timeout ? 0 : -ETIMEDOUT;
}

/* ------------------------------------------------------------------ */
/* rx                                                                 */
/* ------------------------------------------------------------------ */
static int n4ddr_poll(struct napi_struct *napi, int budget)
{
	struct net_device *ndev = napi->dev;
	struct n4ddr_priv *priv = netdev_priv(ndev);
	int work = 0;
	u32 st;

	while (work < budget) {
		st = readl(priv->base + REG_STATUS);
		if (!(st & ST_RX_AVAIL))
			break;
		{
			unsigned int len = readl(priv->base + REG_RX_LEN) & 0xffff;
			struct sk_buff *skb;
			unsigned int i;
			u32 word;

			writel(CTRL_RXIRQ_EN, priv->base + REG_CTRL); /* mask rx irq while polling */

			skb = netdev_alloc_skb(ndev, len + 2);
			if (!skb) {
				ndev->stats.rx_dropped++;
				writel(CTRL_RX_CLR, priv->base + REG_CTRL);
				work++;
				continue;
			}
			skb_reserve(skb, 2);
			for (i = 0; i < len; i += 4) {
				word = readl(priv->base + REG_RX_DATA);
				if (i + 4 <= len)
					*((u32 *)(skb->data + i)) = word;
				else
					memcpy(skb->data + i, &word, len - i);
			}
			writel(CTRL_RX_CLR, priv->base + REG_CTRL);
			skb_put(skb, len);
			skb->protocol = eth_type_trans(skb, ndev);
			netif_receive_skb(skb);
			ndev->stats.rx_packets++;
			ndev->stats.rx_bytes += len;
			work++;
		}
	}

	if (work < budget) {
		napi_complete_done(napi, work);
		writel(CTRL_RX_EN | CTRL_RXIRQ_EN, priv->base + REG_CTRL);
		if (readl(priv->base + REG_STATUS) & ST_RX_AVAIL)
			napi_schedule(napi);
	}
	return work;
}

static irqreturn_t n4ddr_isr(int irq, void *dev_id)
{
	struct net_device *ndev = dev_id;
	struct n4ddr_priv *priv = netdev_priv(ndev);
	u32 st = readl(priv->base + REG_STATUS);

	if (st & ST_TX_DONE) {
		writel(CTRL_TX_DONE_CLR, priv->base + REG_CTRL);
		netif_wake_queue(ndev);
	}
	if (st & ST_RX_AVAIL) {
		/* mask the rx irq edge by clearing RXIRQ_EN while polling */
		writel(CTRL_RX_EN, priv->base + REG_CTRL);
		napi_schedule(&priv->napi);
	}
	return IRQ_HANDLED;
}

/* ------------------------------------------------------------------ */
/* xmit                                                               */
/* ------------------------------------------------------------------ */
static netdev_tx_t n4ddr_start_xmit(struct sk_buff *skb, struct net_device *ndev)
{
	struct n4ddr_priv *priv = netdev_priv(ndev);
	unsigned int len = skb->len;
	unsigned int i, pad;
	const u8 *data;
	u32 word;

	if (len > MAX_FRAME_WORDS * 4 - 4) {
		dev_kfree_skb(skb);
		ndev->stats.tx_dropped++;
		return NETDEV_TX_OK;
	}

	netif_stop_queue(ndev);

	/* push the packet, padded to a multiple of 4 bytes */
	data = skb->data;
	pad = (4 - (len & 3)) & 3;
	for (i = 0; i < len + pad; i += 4) {
		word = (i + 3 < len ? data[i + 3] : 0) << 24 |
		       (i + 2 < len ? data[i + 2] : 0) << 16 |
		       (i + 1 < len ? data[i + 1] : 0) << 8 |
		       data[i];
		writel(word, priv->base + REG_TX_DATA);
	}
	writel(len, priv->base + REG_TX_LEN);
	writel(CTRL_TX_START | CTRL_RX_EN | CTRL_RXIRQ_EN,
	       priv->base + REG_CTRL);

	dev_kfree_skb(skb);
	ndev->stats.tx_bytes += len;
	ndev->stats.tx_packets++;
	return NETDEV_TX_OK;
}

/* ------------------------------------------------------------------ */
/* netdev ops                                                         */
/* ------------------------------------------------------------------ */
static int n4ddr_open(struct net_device *ndev)
{
	struct n4ddr_priv *priv = netdev_priv(ndev);

	writel(CTRL_RX_CLR, priv->base + REG_CTRL);
	writel(CTRL_RXIRQ_EN | CTRL_RX_EN, priv->base + REG_CTRL);
	napi_enable(&priv->napi);
	netif_start_queue(ndev);
	phy_start(priv->phydev);
	return 0;
}

static int n4ddr_stop(struct net_device *ndev)
{
	struct n4ddr_priv *priv = netdev_priv(ndev);

	netif_stop_queue(ndev);
	napi_disable(&priv->napi);
	phy_stop(priv->phydev);
	writel(0, priv->base + REG_CTRL);
	return 0;
}

static int n4ddr_ioctl(struct net_device *ndev, struct ifreq *rq, int cmd)
{
	struct n4ddr_priv *priv = netdev_priv(ndev);
	return phy_mii_ioctl(priv->phydev, rq, cmd);
}

static void n4ddr_get_drvinfo(struct net_device *ndev,
			      struct ethtool_drvinfo *info)
{
	strscpy(info->driver, "n4ddr-eth", sizeof(info->driver));
	strscpy(info->version, "1.0", sizeof(info->version));
}

static const struct ethtool_ops n4ddr_ethtool_ops = {
	.get_drvinfo = n4ddr_get_drvinfo,
	.get_link = ethtool_op_get_link,
};

static const struct net_device_ops n4ddr_netdev_ops = {
	.ndo_open = n4ddr_open,
	.ndo_stop = n4ddr_stop,
	.ndo_start_xmit = n4ddr_start_xmit,
	.ndo_eth_ioctl = n4ddr_ioctl,
	.ndo_set_mac_address = eth_mac_addr,
	.ndo_validate_addr = eth_validate_addr,
};

static void n4ddr_handle_link_change(struct net_device *ndev)
{
	struct n4ddr_priv *priv = netdev_priv(ndev);

	phy_print_status(priv->phydev);
}

/* ------------------------------------------------------------------ */
/* probe                                                              */
/* ------------------------------------------------------------------ */
static int n4ddr_probe(struct platform_device *pdev)
{
	struct net_device *ndev;
	struct n4ddr_priv *priv;
	struct device_node *np = pdev->dev.of_node;
	int irq, ret;

	ndev = alloc_etherdev(sizeof(*priv));
	if (!ndev)
		return -ENOMEM;
	priv = netdev_priv(ndev);
	priv->ndev = ndev;
	platform_set_drvdata(pdev, ndev);

	priv->base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(priv->base)) {
		ret = PTR_ERR(priv->base);
		goto err_free;
	}

	irq = platform_get_irq(pdev, 0);
	if (irq < 0) {
		ret = irq;
		goto err_free;
	}

	ndev->netdev_ops = &n4ddr_netdev_ops;
	ndev->ethtool_ops = &n4ddr_ethtool_ops;
	eth_hw_addr_gen(ndev, 0x02, 0x00534f43 /* "SOC" */); /* 02:00:53:4f:43 */

	writel(ndev->dev_addr[0] | ndev->dev_addr[1] << 8 |
	       ndev->dev_addr[2] << 16 | ndev->dev_addr[3] << 24,
	       priv->base + REG_MAC_LO);
	writel(ndev->dev_addr[4] | ndev->dev_addr[5] << 8,
	       priv->base + REG_MAC_HI);

	netif_napi_add_weight(ndev, &priv->napi, n4ddr_poll, 32);
	ret = devm_request_irq(&pdev->dev, irq, n4ddr_isr, 0, "n4ddr-eth", ndev);
	if (ret)
		goto err_napi;

	priv->mii = devm_mdiobus_alloc(&pdev->dev);
	if (!priv->mii) {
		ret = -ENOMEM;
		goto err_napi;
	}
	priv->mii->name = "n4ddr-mii";
	priv->mii->read = n4ddr_mdio_read;
	priv->mii->write = n4ddr_mdio_write;
	priv->mii->priv = priv;
	snprintf(priv->mii->id, MII_BUS_ID_SIZE, "n4ddr-mii-%d", pdev->id);
	ret = of_mdiobus_register(priv->mii, np);
	if (ret)
		goto err_napi;

	priv->phydev = phy_find_first(priv->mii);
	if (!priv->phydev) {
		dev_err(&pdev->dev, "no PHY found\n");
		ret = -ENODEV;
		goto err_mii;
	}
	ret = phy_connect_direct(ndev, priv->phydev, n4ddr_handle_link_change,
				 PHY_INTERFACE_MODE_RMII);
	if (ret)
		goto err_mii;

	ret = register_netdev(ndev);
	if (ret)
		goto err_mii;

	dev_info(&pdev->dev, "n4ddr ethernet MAC at %px, irq %d, mac %pM\n",
		 priv->base, irq, ndev->dev_addr);
	return 0;

err_mii:
	mdiobus_unregister(priv->mii);
err_napi:
	netif_napi_del(&priv->napi);
err_free:
	free_netdev(ndev);
	return ret;
}

static void n4ddr_remove(struct platform_device *pdev)
{
	struct net_device *ndev = platform_get_drvdata(pdev);
	struct n4ddr_priv *priv = netdev_priv(ndev);

	unregister_netdev(ndev);
	phy_stop(priv->phydev);
	mdiobus_unregister(priv->mii);
	netif_napi_del(&priv->napi);
	free_netdev(ndev);
}

static const struct of_device_id n4ddr_of_match[] = {
	{ .compatible = "n4ddr,eth" },
	{ }
};
MODULE_DEVICE_TABLE(of, n4ddr_of_match);

static struct platform_driver n4ddr_driver = {
	.probe = n4ddr_probe,
	.remove = n4ddr_remove,
	.driver = {
		.name = "n4ddr-eth",
		.of_match_table = n4ddr_of_match,
	},
};
module_platform_driver(n4ddr_driver);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("generic-soc RMII ethernet MAC driver");
