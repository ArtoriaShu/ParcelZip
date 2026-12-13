// Post real mouse clicks at a screen point (points, top-left origin): swift click.swift X Y [count]
import CoreGraphics
import Foundation
let a = CommandLine.arguments
let p = CGPoint(x: Double(a[1])!, y: Double(a[2])!)
let count = a.count > 3 ? Int(a[3])! : 1
let src = CGEventSource(stateID: .hidSystemState)
CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
usleep(120_000)
for i in 1...count {
  for type in [CGEventType.leftMouseDown, .leftMouseUp] {
    let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
    e?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
    e?.post(tap: .cghidEventTap)
    usleep(40_000)
  }
  usleep(60_000)
}
