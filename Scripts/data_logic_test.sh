#!/bin/bash
# 数据层回归: 连续达标/跨天快照/改目标/导出目标覆盖/午夜记账 口径
# 做法: 把真实 Database.swift 复制到临时目录, 只注入"可控时钟"和临时库路径(业务代码逐字不动)
# 用法: Scripts/data_logic_test.sh
set -e
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
TMP="/tmp/owati-data-logic-test"
rm -rf "$TMP"; mkdir -p "$TMP"

cp "$ROOT/Sources/owati/DrinkType.swift" "$TMP/"

python3 - "$ROOT" "$TMP" << 'PYEOF'
import re, sys
root, tmp = sys.argv[1], sys.argv[2]
src = open(root + '/Sources/owati/Database.swift').read()

# 1) 库路径改成临时目录 不碰真实数据
old = '''    private let dbPath: String = {
        let dir = NSHomeDirectory() + "/Library/Application Support/owati"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir + "/data.db"
    }()'''
new = '''    private let dbPath: String = {
        let dir = ProcessInfo.processInfo.environment["TEST_DB_DIR"] ?? "/tmp/owati-data-logic-test"
        return dir + "/data.db"
    }()'''
assert old in src, "dbPath 结构变了, 同步更新测试脚本"
src = src.replace(old, new, 1)

# 2) Date() 换成可控时钟(只替换独立调用, 标识符里的 Date 不动)
src, n = re.subn(r'(?<![A-Za-z0-9_])Date\(\)', 'TestClock.now', src)
assert n > 0, "没找到 Date() 调用"
open(tmp + '/Database.swift', 'w').write(src)
print(f"已生成副本 (时钟注入 {n} 处)")
PYEOF

cat > "$TMP/main.swift" << 'EOF'
import Foundation

enum TestClock { static var now = Date() }
final class AppConfig { static let shared = AppConfig(); var dailyGoalML = 2000 }

func at(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    TestClock.now = f.date(from: s)!
}

var pass = 0, fail = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    ok ? (pass += 1) : (fail += 1)
    print("\(ok ? "✅" : "❌") \(name) \(detail)")
}

let db = Database.shared
AppConfig.shared.dailyGoalML = 1000

// 连续达标 + 快照
for d in 5...9 {
    at(String(format: "2026-12-%02d 12:00:00", d))
    _ = db.addDrink(1000)
}
var s = db.snapshot()
check("连续 5 天达标", s.streak == 5, "得到 \(s.streak)")
check("今日总量", s.todayTotalML == 1000, "得到 \(s.todayTotalML)")
check("同日命中缓存", db.snapshot().todayTotalML == 1000)

// 跨天零写入 必须换到新的一天
at("2026-12-10 09:00:00")
s = db.snapshot()
check("跨天今日清零", s.todayTotalML == 0, "得到 \(s.todayTotalML)")
check("今天没喝 连续保持", s.streak == 5, "得到 \(s.streak)")

// 改目标立即重算
AppConfig.shared.dailyGoalML = 5000
check("改目标后连续归零", db.snapshot().streak == 0)
AppConfig.shared.dailyGoalML = 1000

// 导出目标覆盖(列名曾是 ml 查不存在)
db.setGoalOverride(date: "2026-12-08", ml: 1500)
db.setGoalOverride(date: "2026-12-09", ml: 3000)
let ov = db.allGoalOverrides()
check("导出目标覆盖", ov.count == 2 && (ov.last?["ml"] as? Int) == 3000, "\(ov.count) 条")

// 午夜记账归属
at("2026-12-09 23:59:59")
let before = db.cups(on: "2026-12-09")
_ = db.addDrink(250)
check("23:59:59 记在当天", db.cups(on: "2026-12-09") == before + 1)
check("没有漏到次日", db.cups(on: "2026-12-10") == 0)

print("\n结果: \(pass) 通过 / \(fail) 失败")
exit(fail == 0 ? 0 : 1)
EOF

swiftc -O -o "$TMP/datatask" "$TMP/Database.swift" "$TMP/DrinkType.swift" "$TMP/main.swift"
TEST_DB_DIR="$TMP" "$TMP/datatask"
