// A two-finger trackpad flick as macOS sends it, posted into the window
// server: began, changed × N at the display rate, ended, then momentum that
// decays to nothing. Same input for Copper and Safari.
//   post X Y DY [frames=30] [hz=60] [momentum=60] [pid]   (screen points, top-left origin; +DY scrolls down)
// With a pid the events go to that app (CGEventPostToPid), else to the HID tap.
import CoreGraphics
import Foundation

let a = CommandLine.arguments
guard a.count >= 4, let x = Double(a[1]), let y = Double(a[2]), let dy = Double(a[3]) else {
    print("post X Y DY [frames] [hz] [momentum]"); exit(2)
}
let frames = a.count > 4 ? Int(a[4])! : 30
let hz = a.count > 5 ? Double(a[5])! : 60
let coast = a.count > 6 ? Int(a[6])! : 60
let pid = a.count > 7 ? pid_t(a[7])! : 0
let at = CGPoint(x: x, y: y)
CGWarpMouseCursorPosition(at)
usleep(100_000)

var info = mach_timebase_info_data_t(); mach_timebase_info(&info)
let tick = UInt64(1e9 / hz) * UInt64(info.denom) / UInt64(info.numer)
var due = mach_absolute_time()

func post(_ d: Int32, phase: Int64, momentum: Int64) {
    guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -d, wheel2: 0, wheel3: 0) else { return }
    e.location = at
    e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
    e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
    if pid > 0 { e.postToPid(pid) } else { e.post(tap: .cghidEventTap) }
    due += tick
    mach_wait_until(due)
}

// CGScrollPhase: mayBegin 128, began 1, changed 2, ended 4. CGMomentumScrollPhase: begin 1, continue 2, end 3.
let per = Int32((dy / Double(frames)).rounded())
post(0, phase: 1, momentum: 0)
for _ in 0..<frames { post(per, phase: 2, momentum: 0) }
post(0, phase: 4, momentum: 0)
var v = Double(per)
for i in 0..<coast {
    v *= 0.95
    post(Int32(v.rounded()), phase: 0, momentum: i == 0 ? 1 : 2)
}
post(0, phase: 0, momentum: 3)
print("posted \(frames + coast + 3) events at \(Int(hz)) Hz, \(per)/frame")
