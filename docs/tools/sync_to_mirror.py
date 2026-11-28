"""Copy the v1.8.0 work from the working tree (D:\\app) into the git mirror
(D:\\app\\SMARTCHARGE-Smart-EV-Wallbox). Only source / docs, never build output or logs
with keys. The dev AP password is redacted in the mirror, as before.
    python docs/tools/sync_to_mirror.py [--dry]
"""
import filecmp
import os
import re
import shutil
import sys

APP = r"D:\app"
M = os.path.join(APP, "SMARTCHARGE-Smart-EV-Wallbox")
SKIP_DIRS = {"build", ".build", ".dart_tool", "node_modules", "__pycache__", ".git", "test_results"}
SKIP_EXT = {".exe", ".o", ".bin", ".elf", ".map", ".log", ".zip", ".apk"}
SKIP_NAMES = {"out.txt", "t", "demo_db.json"}

TREES = [
    ("firmware/smartcharge_wallbox", "Firmware/Main/smartcharge_wallbox"),
    ("firmware/test", "Firmware/Host-Unit-Tests"),
    ("smartcharge/lib", "Flutter-App/smartcharge/lib"),
    ("smartcharge/test", "Flutter-App/smartcharge/test"),
    ("cloud/scripts", "Backend/cloud/scripts"),
    ("cloud/lib", "Backend/cloud/lib"),
    ("cloud/test", "Backend/cloud/test"),
]
FILES = [
    ("firmware/docs/NOLOAD_TEST_v1.8.0.md", "Hardware/NOLOAD_TEST_v1.8.0.md"),
    ("firmware/releases/v1.7.1/RESTORE.md", "Firmware/Releases/v1.7.1/RESTORE.md"),
    ("firmware/releases/v1.7.1/SHA256SUMS", "Firmware/Releases/v1.7.1/SHA256SUMS"),
    ("firmware/tools/ct_raw_capture.py", "Testing/Bench-Tools/ct_raw_capture.py"),
    ("firmware/tools/noload_session.py", "Testing/Bench-Tools/noload_session.py"),
    ("ESP32_INTEGRATION_TEST_REPORT.md", "Testing/ESP32_INTEGRATION_TEST_REPORT.md"),
    ("docs/tools/gen_v180_report.py", "docs/tools/gen_v180_report.py"),
    ("docs/tools/v180_report_data.json", "docs/tools/v180_report_data.json"),
    ("docs/tools/sync_to_mirror.py", "docs/tools/sync_to_mirror.py"),
    ("docs/tools/v180_report_fill.py", "docs/tools/v180_report_fill.py"),
    ("docs/tools/v180_report_fill2.py", "docs/tools/v180_report_fill2.py"),
    ("docs/tools/v180_report_fill3.py", "docs/tools/v180_report_fill3.py"),
    ("firmware/tools/ct_idle_summary.py", "Testing/Bench-Tools/ct_idle_summary.py"),
    ("firmware/test_results/flash_1.8.0_20261128/RESULTS.md", "Testing/32_NoLoad_Test_v1.8.0.md"),
    ("docs/SMARTCHARGE_v1.8.0_Report.pdf", "docs/SMARTCHARGE_v1.8.0_Report.pdf"),
    ("start_demo.bat", "start_demo.bat"),
]


def redact(path, data):
    if path.replace("\\", "/").endswith("src/config.h"):
        data = re.sub(rb'(kApPassword\s*=\s*)"[^"]*"', rb'\1"<REDACTED>"', data)
    return data


def copy(src, dst, dry, changed):
    if not os.path.exists(src):
        return
    data = redact(dst, open(src, "rb").read())
    if os.path.exists(dst) and open(dst, "rb").read() == data:
        return
    changed.append(os.path.relpath(dst, M))
    if not dry:
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        open(dst, "wb").write(data)


def main():
    dry = "--dry" in sys.argv
    changed = []
    for s, d in TREES:
        sroot = os.path.join(APP, s)
        for root, dirs, files in os.walk(sroot):
            dirs[:] = [x for x in dirs if x not in SKIP_DIRS]
            for f in files:
                if f in SKIP_NAMES or os.path.splitext(f)[1] in SKIP_EXT:
                    continue
                sp = os.path.join(root, f)
                copy(sp, os.path.join(M, d, os.path.relpath(sp, sroot)), dry, changed)
    for s, d in FILES:
        copy(os.path.join(APP, s), os.path.join(M, d), dry, changed)
    print(("would change" if dry else "changed"), len(changed))
    for c in changed:
        print("  ", c)


if __name__ == "__main__":
    main()
