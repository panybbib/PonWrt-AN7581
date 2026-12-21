# odhcpd dynamic DHCPv6-PD pool

Imported from the reference branch:
- Repository: https://github.com/panybbib/Actions-PonWrt-AN758X
- Branch: `fix/an7581-ppe-updmem-serialization`
- Original patch: `patches/odhcpd/100-dhcpv6-use-netifd-delegated-prefix-pool.patch`
- Original patch context revision: `4580970dabfb289de57fe5297c0be6f578bb30d2`

## Target-branch compatibility

The `XG-040G-MD-UBI` branch currently builds odhcpd revision
`26aa64a0bd819ba34bfcaebf02d0a3d8da530723`. The upstream patch's final
`dhcpv6-ia.c` hunk used the older `iface->update_statefile = true;` state
marker. The target revision writes state files directly, so that single
line was adapted to `statefiles_write();`. The remaining patch context was
checked against all six target source files with exact (zero-fuzz) context.

`scripts/prepare-odhcpd.sh` verifies the pinned package source revision and
stages this patch into `package/network/services/odhcpd/patches/`, where the
OpenWrt package build system applies it during package preparation. If the
odhcpd source revision changes, staging fails closed until the patch is
revalidated.

## Configuration

The feature is opt-in; existing DHCPv6-PD behavior is unchanged unless
`pd_source` is configured on the serving interface. For example, if
`wan_6` is the netifd logical interface carrying the delegated prefix:

```sh
uci set dhcp.lan.pd_source='wan_6'
uci commit dhcp
/etc/init.d/odhcpd restart
```

Use the netifd logical interface name, not a Linux device name such as
`pppoe-wan`. Runtime acceptance still requires checking delegated prefixes,
downstream route installation, and route withdrawal after prefix changes.
