import Foundation

private struct WindowTestFailure: Error {
    let message: String
    let line: Int
}

/// Pure geometry and state transitions only. These checks never query or change any live window.
func runWindowTests() throws {
    func check(_ condition: Bool, _ label: String, line: Int = #line) throws {
        if !condition { throw WindowTestFailure(message: label, line: line) }
    }
    func resize(_ operation: WindowLayout.Operation, line: Int = #line) throws -> (CGRect, WindowLayout.Snapshot?) {
        guard case .resize(let frame, let snapshot) = operation else {
            throw WindowTestFailure(message: "预期窗口布局", line: line)
        }
        return (frame, snapshot)
    }
    func rejects(_ operation: @autoclosure () throws -> WindowLayout.Operation, line: Int = #line) throws {
        do {
            _ = try operation()
            throw WindowTestFailure(message: "预期停止窗口操作", line: line)
        } catch is WindowLayoutError { }
    }

    let main = WindowDisplay(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                             usable: CGRect(x: 35, y: 26, width: 1405, height: 874))
    let left = WindowDisplay(id: 2, bounds: CGRect(x: -900, y: -100, width: 900, height: 1600),
                             usable: CGRect(x: -900, y: -76, width: 900, height: 1520))
    let top = WindowDisplay(id: 3, bounds: CGRect(x: -110, y: -800, width: 1200, height: 800),
                            usable: CGRect(x: -110, y: -774, width: 1200, height: 774))
    let right = WindowDisplay(id: 4, bounds: CGRect(x: 1440, y: 0, width: 1050, height: 640),
                              usable: CGRect(x: 1440, y: 26, width: 1050, height: 590))
    let displays = [main, top, right, left]
    let original = CGRect(x: 180, y: 78, width: 1150, height: 708)
    let ax = WindowDisplay.axRect(CGRect(x: -110, y: 900, width: 1200, height: 774), primaryTop: 900)
    try check(ax == top.usable, "上方显示器的坐标转换")
    try check(main.neighbor(right: false, in: displays) == left, "竖屏位于左侧")
    try check(main.neighbor(right: true, in: displays) == right, "右侧屏幕")
    try check(main.neighbor(right: false, in: [main, top]) == nil, "垂直排列不猜方向")
    try check(WindowDisplay.containing(CGRect(x: -70, y: 80, width: 460, height: 220),
                                       in: displays) == main, "跨界窗口按最大重叠面积")
    let halfL = WindowLayout.Position.left.frame(on: main)
    let halfR = WindowLayout.Position.right.frame(on: main)
    try check(halfL.maxX == halfR.minX && halfL.union(halfR) == main.usable, "奇数宽度分屏避开菜单栏和程序坞")
    try check(WindowLayout.matches(halfL, halfL.offsetBy(dx: 2, dy: -2)), "容忍两点误差")
    try check(!WindowLayout.matches(halfL, halfL.offsetBy(dx: 3, dy: 0)), "识别手动移动")
    let (f1, s1) = try resize(WindowLayout.plan("left", frame: original, saved: nil, displays: displays))
    let (f2, s2) = try resize(WindowLayout.plan("right", frame: f1, saved: s1, displays: displays))
    let (f3, s3) = try resize(WindowLayout.plan("fill", frame: f2, saved: s2, displays: displays))
    try check(f1 == halfL && f2 == halfR && f3 == main.usable, "连续布局")
    let (f4, s4) = try resize(WindowLayout.plan("screenL", frame: f3, saved: s3, displays: displays))
    try check(f4 == left.usable, "跨屏保留填充状态")
    for action in ["downBoth", "downRestore"] {
        let (restored, next) = try resize(WindowLayout.plan(action, frame: f4, saved: s4, displays: displays))
        try check(restored == original && next == nil, "仅恢复第一次操作前的位置")
    }
    try rejects(WindowLayout.plan("downMini", frame: f4, saved: s4, displays: displays))
    try rejects(WindowLayout.plan("downRestore", frame: original, saved: nil, displays: displays))
    try rejects(WindowLayout.plan("downBoth", frame: f4, saved: s4, displays: [left]))
    try rejects(WindowLayout.plan("downBoth", frame: f4.insetBy(dx: 25, dy: 10), saved: s4, displays: [left]))
    try rejects(WindowLayout.plan("screenL", frame: f4, saved: s4, displays: displays))
    try rejects(WindowLayout.plan("screenR", frame: f1, saved: s1, displays: [main]))
    let partial = WindowLayout.Snapshot(original: original, source: main, placement: nil,
                                        lastWritten: f1, partial: true)
    let (recovered, cleared) = try resize(WindowLayout.plan("downBoth", frame: f1, saved: partial, displays: displays))
    try check(recovered == original && cleared == nil, "部分写入后优先还原原位")
    try rejects(WindowLayout.plan("downMini", frame: f1, saved: partial, displays: displays))
    let dragged = f3.offsetBy(dx: -100, dy: 4)
    try rejects(WindowLayout.plan("downRestore", frame: dragged, saved: s3, displays: displays))
    let (_, afterDrag) = try resize(WindowLayout.plan("right", frame: dragged, saved: s3, displays: displays))
    try check(afterDrag?.original == dragged, "手动移动后另起一次布局")
    for action in ["downBoth", "downMini"] {
        guard case .minimize = try WindowLayout.plan(action, frame: original, saved: nil, displays: displays) else {
            throw WindowTestFailure(message: "只有已启用的普通窗口最小化才可执行", line: #line)
        }
    }
    for direction in ["screenL", "screenR"] {
        let neighbor = direction == "screenL" ? left : right
        let opposite = direction == "screenL" ? "screenR" : "screenL"
        var frame = original
        for _ in 0..<20 {
            let (moved, anchor) = try resize(WindowLayout.plan(direction, frame: frame, saved: nil, displays: displays))
            try check(neighbor.usable.contains(moved), "目标显示器较小时限制尺寸")
            try rejects(WindowLayout.plan("downRestore", frame: moved, saved: anchor, displays: displays))
            (frame, _) = try resize(WindowLayout.plan(opposite, frame: moved, saved: anchor, displays: displays))
            try check(frame == original, "普通窗口跨屏往返不累积误差")
        }
    }

    var selection = WindowCycle()
    selection.step(reverse: true)
    try check(selection.index(count: 4) == 3, "反向入口不依赖正向入口")
    selection.step(reverse: false)
    try check(selection.index(count: 4) == 0, "切回原点")
    for i in 1...100 {
        selection.step(reverse: false)
        try check(selection.index(count: 7) == i % 7, "窗口顺序正向循环")
    }
    for i in 1...100 {
        selection.step(reverse: true)
        try check(selection.index(count: 7) == (100 - i) % 7, "窗口顺序反向循环")
    }
    try check(selection.index(count: 0) == 0, "异步列表未到达")
    let ticket = WindowTicket()
    try check(ticket.active, "新请求")
    ticket.invalidate()
    ticket.invalidate()
    try check(!ticket.active, "取消操作幂等")
}
