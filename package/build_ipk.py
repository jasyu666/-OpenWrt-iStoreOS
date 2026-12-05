#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Build a noarch .ipk for srun-autologin without the OpenWrt SDK.

The .ipk is the OpenWrt 19.07 gzip-tar layout:
  debian-binary, control.tar.gz, data.tar.gz
"""
import hashlib
import io
import os
import tarfile
import time

ROOT = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(ROOT, "src")
DIST = os.environ.get("SRUN_DIST") or os.path.abspath(os.path.join(ROOT, "..", "..", "dist"))
VERSION = "1.0.20"
PKG = "srun-autologin"
OUT = os.path.join(DIST, f"{PKG}_{VERSION}_all.ipk")

# path -> (mode, source relative to src)
FILES = {
    "etc/config/srun-autologin": (0o600, "etc/config/srun-autologin"),
    "etc/init.d/srun-autologin": (0o755, "etc/init.d/srun-autologin"),
    "usr/lib/srun-autologin/main.lua": (0o644, "usr/lib/srun-autologin/main.lua"),
    "usr/lib/srun-autologin/xtea.lua": (0o644, "usr/lib/srun-autologin/xtea.lua"),
    "usr/lib/lua/luci/controller/srun_autologin.lua": (0o644, "usr/lib/lua/luci/controller/srun_autologin.lua"),
    "usr/lib/lua/luci/model/cbi/srun_autologin.lua": (0o644, "usr/lib/lua/luci/model/cbi/srun_autologin.lua"),
    "usr/sbin/srun-autologin": (0o755, "usr/sbin/srun-autologin"),
    "usr/sbin/srun-sta-apply": (0o755, "usr/sbin/srun-sta-apply"),
    "usr/sbin/srun-sta-fallback": (0o755, "usr/sbin/srun-sta-fallback"),
    "usr/sbin/srun-sta-switch": (0o755, "usr/sbin/srun-sta-switch"),
}


def tar_bytes(entries):
    """entries: list of (arcname, mode, bytes)."""
    bio = io.BytesIO()
    with tarfile.open(fileobj=bio, mode="w:gz", format=tarfile.GNU_FORMAT) as tf:
        for name, mode, data in entries:
            ti = tarfile.TarInfo(name)
            ti.size = len(data)
            ti.mode = mode
            ti.uid = 0
            ti.gid = 0
            ti.uname = "root"
            ti.gname = "root"
            ti.mtime = int(time.time())
            tf.addfile(ti, io.BytesIO(data))
    return bio.getvalue()


def ar_member(name, data):
    """GNU ar member with a 60-byte header."""
    if len(name) > 15:
        raise ValueError("ar member name too long: " + name)
    header = (
        f"{name + '/':<16}"
        f"{int(time.time()):<12}"
        f"{0:<6}"
        f"{0:<6}"
        f"{0o100644:<8}"
        f"{len(data):<10}"
        "`\n"
    ).encode("ascii")
    assert len(header) == 60, len(header)
    body = data + (b"\n" if len(data) % 2 else b"")
    return header + body


def main():
    os.makedirs(DIST, exist_ok=True)

    data_entries = []
    total = 0
    for arc, (mode, rel) in FILES.items():
        path = os.path.join(SRC, rel)
        with open(path, "rb") as f:
            content = f.read()
        total += len(content)
        data_entries.append(("./" + arc, mode, content))

    control = (
        f"Package: {PKG}\n"
        f"Version: {VERSION}\n"
        "Depends: curl, openssl-util, lua, luci-lib-jsonc, luci-base, iwinfo\n"
        "Source: local\n"
        "Section: net\n"
        "Priority: optional\n"
        "Maintainer: local\n"
        "Architecture: all\n"
        f"Installed-Size: {max(1, total // 1024)}\n"
        "Description: GDOU campus network auto-login (SRUN + Ruckus)\n"
        " Detects ac_id/portal mode, checks per-account online device counts,\n"
        " and logs in with the first account that has a free slot.\n"
    ).encode("utf-8")
    conffiles = b"/etc/config/srun-autologin\n"

    control_tar = tar_bytes([
        ("./control", 0o644, control),
        ("./conffiles", 0o644, conffiles),
    ])
    data_tar = tar_bytes(data_entries)
    debian_binary = b"2.0\n"

    # OpenWrt 19.07/iStoreOS opkg accepts the tar.gz package layout used by
    # downloads.openwrt.org: an outer gzip tar containing these three members.
    outer = tar_bytes([
        ("./debian-binary", 0o644, debian_binary),
        ("./control.tar.gz", 0o644, control_tar),
        ("./data.tar.gz", 0o644, data_tar),
    ])
    with open(OUT, "wb") as f:
        f.write(outer)

    digest = hashlib.sha256(open(OUT, "rb").read()).hexdigest()
    print("built:", OUT)
    print("size:", os.path.getsize(OUT), "bytes")
    print("sha256:", digest)


if __name__ == "__main__":
    main()