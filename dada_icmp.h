/* SPDX-License-Identifier: GPL-2.0-only */
#include <net/ip.h>

static unsigned int hook_func(void *priv, struct sk_buff *skb,
                              const struct nf_hook_state *state)
{
    struct iphdr inner_buf;
    struct udphdr udp_buf;
    struct icmphdr icmp_buf;
    const struct iphdr *inner;
    const struct udphdr *udp;
    const struct icmphdr *icmp;
    const struct net_device *dev = state->out;
    char address[16];
    int offset;

    if (!dev || (strcmp(dev->name, "wlan0") && strcmp(dev->name, "wlan1")))
        return NF_ACCEPT;
    if (ip_hdr(skb)->protocol != IPPROTO_ICMP || ip_is_fragment(ip_hdr(skb)))
        return NF_ACCEPT;
    offset = skb_network_offset(skb) + ip_hdrlen(skb);
    icmp = skb_header_pointer(skb, offset, sizeof(icmp_buf), &icmp_buf);
    if (!icmp || icmp->type != ICMP_DEST_UNREACH)
        return NF_ACCEPT;
    offset += sizeof(*icmp);
    inner = skb_header_pointer(skb, offset, sizeof(inner_buf), &inner_buf);
    if (!inner || inner->version != 4 || inner->ihl < 5 ||
        inner->protocol != IPPROTO_UDP || (inner->frag_off & htons(IP_OFFSET)))
        return NF_ACCEPT;
    udp = skb_header_pointer(skb, offset + inner->ihl * 4, sizeof(udp_buf), &udp_buf);
    if (udp) {
        snprintf(address, sizeof(address), "%pI4", &ip_hdr(skb)->saddr);
        send_nl_msg(ntohs(udp->dest), address, dev->name);
    }
    return NF_ACCEPT;
}
