#!/bin/bash
# 抽查：把扫描得到的占用和系统的 du 对比。只读。
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --product icleaner-cli >/dev/null
.build/debug/icleaner-cli scan --json | python3 -I -c '
import json, os, subprocess, sys
bad = total = 0
for rule in json.load(sys.stdin)["rules"]:
    for item in rule["items"]:
        if "allocatedBytes" not in item: continue
        paths = [os.path.expanduser(p) for p in item["paths"]]
        # 一次传入全部路径，跨路径的硬链接才只算一次
        lines = subprocess.run(["du", "-sk", *paths], capture_output=True, text=True).stdout.splitlines()
        du = sum(int(line.split()[0]) for line in lines) * 1024
        total += 1
        if abs(du - item["allocatedBytes"]) > 1024 * len(paths):
            bad += 1
            print("不一致", rule["id"], item["name"], "扫描", item["allocatedBytes"], "du", du)
print(f"对比 {total} 项，不一致 {bad} 项")
sys.exit(bool(bad))'
