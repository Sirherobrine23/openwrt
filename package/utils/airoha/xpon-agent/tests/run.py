#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Run controller, CLI, and migration tests using a host ucode executable."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument("--ucode", default="ucode")
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]

with tempfile.TemporaryDirectory(prefix="xpon-tests-") as tmp:
    work = Path(tmp)
    source = (root / "files/usr/share/rpcd/ucode/xpon.agent").read_text()
    returned = "return { 'xpon.agent': methods };"
    assert source.count(returned) == 1
    source = source.replace(returned, "let controller = { 'xpon.agent': methods };")
    source += "\n" + (root / "tests/backend.uc").read_text()
    test = work / "backend.uc"
    test.write_text(source)
    subprocess.run([args.ucode, "-D", "UBUS_STATUS_INVALID_ARGUMENT=2",
                    "-D", "UBUS_STATUS_UNKNOWN_ERROR=9", "-L",
                    str(root / "tests/mocks"), str(test)], check=True)

    cli = root / "files/usr/sbin/xponctl"
    for argv, method, expected in [
        (["--json", "--netdev", "eth1", "overview"], "overview", {"netdev": "eth1"}),
        (["--json", "re-register"], "re_register", {}),
        (["--json", "--device", "0", "omci", "mib", "reset"], "omci_mib_reset", {"device": 0}),
        (["--json", "omci", "veip-scan"], "veip_scan", {"apply": False}),
        (["--json", "epon", "link-set", "2", "1"], "link_set", {"id": 2, "enabled": 1}),
    ]:
        result = subprocess.check_output([args.ucode, "-L", str(root / "tests/mocks"),
                                          str(cli), *argv], text=True)
        reply = json.loads(result)
        assert reply == {"object": "xpon.agent", "method": method, "args": expected}, (argv, reply)
        print(f"PASS: CLI {' '.join(argv)}")

    config = work / "etc/config"
    config.mkdir(parents=True)
    migrate_script = root / "files/usr/share/xpon/xpon-config-init.uc"
    env = dict(os.environ, XPON_CONFIG_DIR=str(config))

    # Fresh installation generates pon-device and services sections from kernel devices
    subprocess.run([args.ucode, "-L", str(root / "tests/mocks"), str(migrate_script)],
                   env=env, check=True)
    generated = (config / "xpon").read_text()
    assert "config pon-device 'xpon0'" in generated, generated
    assert "config services 'xpon0_services'" in generated, generated
    assert "option device 'xpon0'" in generated, generated
    assert "option xgs_registration_id ''" in generated, generated
    assert os.stat(config / "xpon").st_mode & 0o777 == 0o600
    print("PASS: fresh installation (generated from kernel devices)")

    # Existing pon-device config is preserved
    custom = "config pon-device 'xpon0'\n\toption serial 'CUSTOM123456'\n"
    (config / "xpon").write_text(custom)
    subprocess.run([args.ucode, "-L", str(root / "tests/mocks"), str(migrate_script)],
                   env=env, check=True)
    assert (config / "xpon").read_text() == custom
    print("PASS: existing pon-device preservation")
print("All xpon-agent tests passed")
