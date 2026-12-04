# PCHM30-MagicOS11-Port

Honor **MagicOS 11 (Android 17 / SDK 37)** single-partition EROFS port for **OPPO A11x (`PCHM30`, Qualcomm SM6125, Linux 4.14.357)** reusing frozen Android 11 `/vendor` and `/odm` untouched inside stock `5.10 GiB` `/dev/block/sda7`.

## Donor Firmware
- **Device**: Honor Magic 5 (`PGT-AN00`, Qualcomm Snapdragon 8 Gen 2, CN `all_cn` / `C00`)
- **Version**: MagicOS `11.0.0.112(SP6)` / Android 17 (`SDK 37`) / Security Patch `2026-11-01`
- **Architecture**: 64-bit + 32-bit (`zygote64_32`), merged 8-partition SAR EROFS (`system`, `system_ext`, `product`, `product_h`, `cust`, `preas`, `preavs`, `version`)

## Key PCHM30 Android 17 / Linux 4.14 Fixes Included
- Patched Linux 4.14 `sk_clone_lock()` (`newsk->sk_bpf_storage = NULL`) preventing `bpf_sk_storage_free` RCU-stall system freezes
- Patched `/system/bin/netd` (`posix_spawnattr_setflags` `0x140 -> 0x40`) fixing Wi-Fi Hotspot (`dnsmasq`) on Linux 4.14
- Unmodified native Android 17 `com.android.vndk.v30.apex` + 4-partition SELinux `30.0.cil` compiled & verified offline with `secilc`
- PCHM30 rear capacitive fingerprint bridge, QCRIL audio bridge, 720x1600 waterdrop `FrameworksResTarget.apk`, GrapheneOS Camera, native 60Hz & SM6125 300MHz/schedutil/USAP tuning
