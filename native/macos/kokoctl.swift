// kokoctl: lets Koko look at and operate one other app on macOS without taking over the user's mouse and keyboard.
//
// It reads one JSON request per line on stdin and answers with one JSON line on stdout:
//   {"id":1,"op":"click","args":{...}}  ->  {"id":1,"ok":true,"data":{...}}  or  {"id":1,"ok":false,"error":"..."}
//
// Input is posted to the target app's process (CGEventPostToPid), so the real cursor does not move and the app need not be
// in front. What the AI is "pointing at" is drawn by a click-through overlay window with its own cursor.
// Needs Screen Recording (screenshots) and Accessibility (input). Build: swiftc -O -swift-version 5 kokoctl.swift -o kokoctl
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

typealias J = [String: Any]

struct Fail: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

// MARK: - permissions
func accessibilityOK() -> Bool { AXIsProcessTrusted() }
func screenOK() -> Bool { CGPreflightScreenCaptureAccess() }

// MARK: - windows
struct Win { let id: Int; let pid: Int; let owner: String; let title: String; let rect: CGRect; let onScreen: Bool }

func allWindows() -> [Win] {
  guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
  return list.compactMap { w in
    guard let id = w[kCGWindowNumber as String] as? Int, let pid = w[kCGWindowOwnerPID as String] as? Int,
          (w[kCGWindowLayer as String] as? Int) == 0, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
          let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
    let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
    if r.width < 60 || r.height < 40 { return nil }
    return Win(id: id, pid: pid, owner: w[kCGWindowOwnerName as String] as? String ?? "", title: w[kCGWindowName as String] as? String ?? "", rect: r, onScreen: (w[kCGWindowIsOnscreen as String] as? Bool) ?? false)
  }
}

func win(_ id: Int, pid: Int?) throws -> Win {
  guard let w = allWindows().first(where: { $0.id == id }) else { throw Fail("That window is gone. Call app_windows again.") }
  if let pid = pid, w.pid != pid { throw Fail("That window does not belong to the app.") }
  return w
}

func winJSON(_ w: Win) -> J { ["id": w.id, "title": w.title, "x": Int(w.rect.minX), "y": Int(w.rect.minY), "width": Int(w.rect.width), "height": Int(w.rect.height), "onScreen": w.onScreen] }

func apps() -> [J] {
  let counts = Dictionary(grouping: allWindows(), by: { $0.pid }).mapValues { $0.count }
  return NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map { a in
    ["pid": Int(a.processIdentifier), "name": a.localizedName ?? "", "bundleId": a.bundleIdentifier ?? "", "active": a.isActive, "hidden": a.isHidden, "windows": counts[Int(a.processIdentifier)] ?? 0]
  }.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
}

// MARK: - screenshot
func shot(_ w: Win, maxWidth: Int) throws -> J {
  if !screenOK() { throw Fail("Screen Recording is not allowed for Koko. Turn it on in System Settings → Privacy & Security → Screen & System Audio Recording.") }
  let path = NSTemporaryDirectory() + "kokoctl-\(getpid())-\(w.id).png"
  defer { try? FileManager.default.removeItem(atPath: path) }
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  p.arguments = ["-x", "-o", "-l", String(w.id), path]
  try p.run(); p.waitUntilExit()
  guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    throw Fail("Could not capture that window. It may be minimized or on another desktop (Space).")
  }
  var out = img
  if img.width > maxWidth {
    let h = Int(Double(img.height) * Double(maxWidth) / Double(img.width))
    guard let ctx = CGContext(data: nil, width: maxWidth, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Fail("Could not resize the screenshot.") }
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: maxWidth, height: h))
    out = ctx.makeImage() ?? img
  }
  let data = NSMutableData()
  guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw Fail("Could not encode the screenshot.") }
  CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
  CGImageDestinationFinalize(dest)
  return ["dataUrl": "data:image/jpeg;base64," + (data as Data).base64EncodedString(), "width": out.width, "height": out.height, "pointWidth": Int(w.rect.width), "pointHeight": Int(w.rect.height)]
}

// MARK: - overlay cursor
final class Overlay {
  let window: NSWindow
  let cursor = CALayer()
  let label = CATextLayer()
  var hideTimer: Timer?
  let accent = NSColor(srgbRed: 0.063, green: 0.639, blue: 0.498, alpha: 1)

  init() {
    window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
    window.ignoresMouseEvents = true
    window.level = .screenSaver
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    let view = NSView(); view.wantsLayer = true
    window.contentView = view
    // an arrow pointing up-left, tip at the layer's top-left
    let arrow = CAShapeLayer()
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: 0)); path.addLine(to: CGPoint(x: 0, y: -17)); path.addLine(to: CGPoint(x: 4.5, y: -13)); path.addLine(to: CGPoint(x: 7.5, y: -19.5))
    path.addLine(to: CGPoint(x: 10, y: -18.3)); path.addLine(to: CGPoint(x: 7, y: -12)); path.addLine(to: CGPoint(x: 12.5, y: -12)); path.closeSubpath()
    arrow.path = path; arrow.fillColor = accent.cgColor; arrow.strokeColor = NSColor.white.cgColor; arrow.lineWidth = 1.5; arrow.lineJoin = .round
    arrow.shadowColor = NSColor.black.cgColor; arrow.shadowOpacity = 0.35; arrow.shadowRadius = 3; arrow.shadowOffset = CGSize(width: 0, height: -1)
    cursor.addSublayer(arrow)
    label.string = "Koko"; label.fontSize = 11; label.font = NSFont.systemFont(ofSize: 11, weight: .semibold); label.foregroundColor = NSColor.white.cgColor
    label.alignmentMode = .center; label.backgroundColor = accent.cgColor; label.cornerRadius = 8
    label.frame = CGRect(x: 12, y: -34, width: 42, height: 16); label.contentsScale = 2
    cursor.addSublayer(label)
    cursor.opacity = 0
    view.layer?.addSublayer(cursor)
  }

  /// `p` is in global screen coordinates with the origin at the top left, like CGEvent.
  func move(to p: CGPoint, click: Bool, hold: Bool = false) {
    DispatchQueue.main.async {
      let screens = NSScreen.screens
      let primaryH = screens.first?.frame.height ?? 0
      let ns = CGPoint(x: p.x, y: primaryH - p.y)
      let screen = screens.first(where: { $0.frame.contains(ns) }) ?? screens.first
      guard let screen = screen else { return }
      if self.window.frame != screen.frame { self.window.setFrame(screen.frame, display: false) }
      self.window.orderFrontRegardless()
      let local = CGPoint(x: ns.x - screen.frame.minX, y: ns.y - screen.frame.minY)
      let first = self.cursor.opacity < 0.5
      CATransaction.begin()
      CATransaction.setAnimationDuration(first ? 0 : 0.38)
      CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
      self.cursor.position = local
      self.cursor.opacity = 1
      CATransaction.commit()
      if click { self.ripple(at: local) }
      self.hideTimer?.invalidate()
      self.hideTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { _ in
        CATransaction.begin(); CATransaction.setAnimationDuration(0.4); self.cursor.opacity = 0; CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if self.cursor.opacity == 0 { self.window.orderOut(nil) } }
      }
    }
  }

  func ripple(at p: CGPoint) {
    guard let host = window.contentView?.layer else { return }
    let ring = CAShapeLayer()
    ring.path = CGPath(ellipseIn: CGRect(x: -18, y: -18, width: 36, height: 36), transform: nil)
    ring.position = p; ring.fillColor = accent.withAlphaComponent(0.22).cgColor; ring.strokeColor = accent.cgColor; ring.lineWidth = 2
    host.addSublayer(ring)
    let scale = CABasicAnimation(keyPath: "transform.scale"); scale.fromValue = 0.3; scale.toValue = 1.15
    let fade = CABasicAnimation(keyPath: "opacity"); fade.fromValue = 1; fade.toValue = 0
    let g = CAAnimationGroup(); g.animations = [scale, fade]; g.duration = 0.55; g.isRemovedOnCompletion = false; g.fillMode = .forwards
    CATransaction.begin(); CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
    ring.add(g, forKey: "r"); CATransaction.commit()
  }

  func hide() { DispatchQueue.main.async { self.cursor.opacity = 0; self.window.orderOut(nil) } }
}
var overlay: Overlay!

// MARK: - accessibility
// An app that is not in front usually ignores mouse events sent to it, but it still answers its accessibility interface: the
// control under a point can be asked to press itself. That is how a click lands in a background app.
func axString(_ el: AXUIElement, _ attr: String) -> String? {
  var v: CFTypeRef?
  guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
  return v as? String
}
func axParent(_ el: AXUIElement) -> AXUIElement? {
  var v: CFTypeRef?
  guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &v) == .success, let p = v, CFGetTypeID(p) == AXUIElementGetTypeID() else { return nil }
  return (p as! AXUIElement)
}
func axActions(_ el: AXUIElement) -> [String] {
  var names: CFArray?
  guard AXUIElementCopyActionNames(el, &names) == .success else { return [] }
  return (names as? [String]) ?? []
}
func axLabel(_ el: AXUIElement) -> String {
  let role = (axString(el, kAXRoleAttribute) ?? "").replacingOccurrences(of: "AX", with: "")
  let name = axString(el, kAXTitleAttribute) ?? axString(el, kAXDescriptionAttribute) ?? axString(el, kAXValueAttribute) ?? ""
  return name.isEmpty ? role : "\(role) “\(name.prefix(40))”"
}
let focusRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

/// The control at a screen point in that app, found even when other windows cover it.
func axElement(_ pid: Int, _ p: CGPoint) -> AXUIElement? {
  let appEl = AXUIElementCreateApplication(pid_t(pid))
  // browsers and Electron apps only build their accessibility tree when someone asks
  AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
  AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
  var el: AXUIElement?
  guard AXUIElementCopyElementAtPosition(appEl, Float(p.x), Float(p.y), &el) == .success else { return nil }
  return el
}

/// Press (or focus) what is at the point. Returns what was done, or nil when the control cannot be activated this way.
func axClick(_ pid: Int, _ p: CGPoint, right: Bool) -> String? {
  guard var el = axElement(pid, p) else { return nil }
  for _ in 0..<6 {
    let acts = axActions(el)
    if right {
      if acts.contains("AXShowMenu"), AXUIElementPerformAction(el, "AXShowMenu" as CFString) == .success { return "opened the menu of " + axLabel(el) }
    } else {
      for act in ["AXPress", "AXPick", "AXConfirm", "AXOpen"] where acts.contains(act) {
        if AXUIElementPerformAction(el, act as CFString) == .success { return (act == "AXPress" ? "pressed " : "chose ") + axLabel(el) }
      }
      // a row or cell that can be selected
      var settable: DarwinBoolean = false
      if axString(el, kAXRoleAttribute) == "AXRow", AXUIElementIsAttributeSettable(el, kAXSelectedAttribute as CFString, &settable) == .success, settable.boolValue,
         AXUIElementSetAttributeValue(el, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success { return "selected " + axLabel(el) }
      if focusRoles.contains(axString(el, kAXRoleAttribute) ?? ""), AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success { return "focused " + axLabel(el) }
    }
    guard let up = axParent(el) else { break }
    el = up
  }
  return nil
}

// MARK: - input
func screenPoint(_ w: Win, _ a: J) throws -> CGPoint {
  guard let x = (a["x"] as? NSNumber)?.doubleValue, let y = (a["y"] as? NSNumber)?.doubleValue else { throw Fail("x and y are required.") }
  if x < 0 || y < 0 || x > Double(w.rect.width) || y > Double(w.rect.height) { throw Fail("That point is outside the window (\(Int(w.rect.width))×\(Int(w.rect.height)) points).") }
  return CGPoint(x: w.rect.minX + x, y: w.rect.minY + y)
}

func mouse(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton, _ w: Win, count: Int = 1) -> CGEvent? {
  guard let e = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return nil }
  e.setIntegerValueField(.mouseEventClickState, value: Int64(count))
  // name the window the event is for, so an app that is not in front still hands it to the right window
  e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(w.id))
  e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(w.id))
  return e
}

func sleepMs(_ ms: Int) { usleep(UInt32(ms * 1000)) }

func click(_ w: Win, _ a: J) throws -> J {
  let p = try screenPoint(w, a)
  let right = (a["button"] as? String) == "right"
  let count = max(1, min(3, (a["count"] as? Int) ?? 1))
  let (down, up, btn): (CGEventType, CGEventType, CGMouseButton) = right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
  overlay.move(to: p, click: false)
  sleepMs(420)
  // first choice: ask the control itself to press. Double and triple clicks, and anything that is not a standard control, use mouse events.
  if (a["via"] as? String) != "mouse", count == 1, let did = axClick(w.pid, p, right: right) {
    overlay.move(to: p, click: true)
    return ["via": "accessibility", "did": did]
  }
  mouse(.mouseMoved, p, .left, w)?.postToPid(pid_t(w.pid))
  sleepMs(40)
  overlay.move(to: p, click: true)
  for n in 1...count {
    mouse(down, p, btn, w, count: n)?.postToPid(pid_t(w.pid)); sleepMs(30)
    mouse(up, p, btn, w, count: n)?.postToPid(pid_t(w.pid)); sleepMs(60)
  }
  return ["via": "mouse"]
}

func hover(_ w: Win, _ a: J) throws -> J {
  let p = try screenPoint(w, a)
  overlay.move(to: p, click: false); sleepMs(420)
  mouse(.mouseMoved, p, .left, w)?.postToPid(pid_t(w.pid))
  return [:]
}

func drag(_ w: Win, _ a: J) throws -> J {
  let from = try screenPoint(w, ["x": a["x"] ?? 0, "y": a["y"] ?? 0])
  let to = try screenPoint(w, ["x": a["toX"] ?? 0, "y": a["toY"] ?? 0])
  overlay.move(to: from, click: false); sleepMs(420)
  mouse(.leftMouseDown, from, .left, w)?.postToPid(pid_t(w.pid)); sleepMs(60)
  let steps = 14
  for i in 1...steps {
    let t = Double(i) / Double(steps)
    let p = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
    overlay.move(to: p, click: false)
    mouse(.leftMouseDragged, p, .left, w)?.postToPid(pid_t(w.pid)); sleepMs(25)
  }
  mouse(.leftMouseUp, to, .left, w)?.postToPid(pid_t(w.pid))
  return [:]
}

func scroll(_ w: Win, _ a: J) throws -> J {
  let p = try screenPoint(w, ["x": a["x"] ?? Double(w.rect.width) / 2, "y": a["y"] ?? Double(w.rect.height) / 2])
  let dx = Int32((a["dx"] as? NSNumber)?.intValue ?? 0), dy = Int32((a["dy"] as? NSNumber)?.intValue ?? 0)
  overlay.move(to: p, click: false); sleepMs(380)
  // positive dy scrolls the content down (towards later content), as a person scrolling with a wheel would
  var left = (dx, dy)
  while left.0 != 0 || left.1 != 0 {
    let sx = max(-120, min(120, left.0)), sy = max(-120, min(120, left.1))
    if let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -sy, wheel2: -sx, wheel3: 0) {
      e.location = p
      e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(w.id))
      e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(w.id))
      e.postToPid(pid_t(w.pid))
    }
    left = (left.0 - sx, left.1 - sy); sleepMs(16)
  }
  return [:]
}

func typeText(_ pid: Int, _ text: String) throws -> J {
  let src = CGEventSource(stateID: .hidSystemState)
  for ch in text {
    let units = Array(String(ch).utf16)
    if ch == "\n" { try pressKey(pid, "return"); continue }
    if ch == "\t" { try pressKey(pid, "tab"); continue }
    for down in [true, false] {
      guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
      units.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress!) }
      e.postToPid(pid_t(pid))
    }
    sleepMs(9)
  }
  return [:]
}

let keyCodes: [String: Int] = [
  "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
  "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
  "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
  "delete": 51, "backspace": 51, "escape": 53, "esc": 53, "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
  "left": 123, "right": 124, "down": 125, "up": 126, "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
  "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
]
let modifierFlags: [String: CGEventFlags] = ["cmd": .maskCommand, "command": .maskCommand, "meta": .maskCommand, "super": .maskCommand, "ctrl": .maskControl, "control": .maskControl, "alt": .maskAlternate, "option": .maskAlternate, "opt": .maskAlternate, "shift": .maskShift]
let modifierCodes: [String: Int] = ["cmd": 55, "command": 55, "meta": 55, "super": 55, "ctrl": 59, "control": 59, "alt": 58, "option": 58, "opt": 58, "shift": 56]

/// "cmd+shift+4", "Return", "ctrl+alt+Left"
func pressKey(_ pid: Int, _ combo: String) throws {
  let parts = combo.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
  guard let last = parts.last, !last.isEmpty || parts.count > 1 else { throw Fail("Give a key such as Return, Escape, a, or cmd+shift+4.") }
  let keyName = last.isEmpty ? "+" : last
  var flags = CGEventFlags(); var mods: [String] = []
  for m in parts.dropLast() where !m.isEmpty {
    guard let f = modifierFlags[m] else { throw Fail("Unknown modifier \"\(m)\". Use cmd, ctrl, alt or shift.") }
    flags.insert(f); mods.append(m)
  }
  guard let code = keyCodes[keyName] else { throw Fail("Unknown key \"\(keyName)\". Use a letter, digit, Return, Tab, Space, Escape, Delete, an arrow, Home, End, PageUp, PageDown or F1–F12.") }
  let src = CGEventSource(stateID: .hidSystemState)
  var held = CGEventFlags()
  for m in mods { held.insert(modifierFlags[m]!); if let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(modifierCodes[m]!), keyDown: true) { e.flags = held; e.postToPid(pid_t(pid)) } }
  for down in [true, false] { if let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: down) { e.flags = flags; e.postToPid(pid_t(pid)); sleepMs(12) } }
  for m in mods.reversed() { held.remove(modifierFlags[m]!); if let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(modifierCodes[m]!), keyDown: false) { e.flags = held; e.postToPid(pid_t(pid)) } }
}

// MARK: - dispatch
func handle(_ op: String, _ a: J) throws -> Any {
  let pid = (a["pid"] as? NSNumber)?.intValue
  let wid = (a["windowId"] as? NSNumber)?.intValue
  func target() throws -> Win {
    guard let wid = wid else { throw Fail("windowId is required.") }
    guard let pid = pid else { throw Fail("pid is required.") }
    return try win(wid, pid: pid)
  }
  switch op {
  case "status": return ["accessibility": accessibilityOK(), "screenRecording": screenOK()]
  case "request":
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    if !screenOK() { _ = CGRequestScreenCaptureAccess() }
    return ["accessibility": accessibilityOK(), "screenRecording": screenOK()]
  case "apps": return apps()
  case "windows":
    guard let pid = pid else { throw Fail("pid is required.") }
    return allWindows().filter { $0.pid == pid }.map(winJSON)
  case "shot": return try shot(try target(), maxWidth: max(400, min(2400, (a["maxWidth"] as? Int) ?? 1400)))
  case "window": return winJSON(try target())
  case "activate":
    guard let pid = pid, let app = NSRunningApplication(processIdentifier: pid_t(pid)) else { throw Fail("That app is not running.") }
    // bringing another app forward is a request the system may refuse; opening it again with "activate" is what works
    guard let url = app.bundleURL else { throw Fail("Could not find that app.") }
    let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
    NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil); sleepMs(300); return [:]
  default: break
  }
  if !accessibilityOK() { throw Fail("Accessibility is not allowed for Koko. Turn it on in System Settings → Privacy & Security → Accessibility.") }
  switch op {
  case "click": return try click(try target(), a)
  case "hover": return try hover(try target(), a)
  case "drag": return try drag(try target(), a)
  case "scroll": return try scroll(try target(), a)
  case "type":
    guard let pid = pid else { throw Fail("pid is required.") }
    _ = try win(wid ?? -1, pid: pid) // the app must still have the window it was granted
    return try typeText(pid, String(describing: a["text"] ?? ""))
  case "key":
    guard let pid = pid else { throw Fail("pid is required.") }
    _ = try win(wid ?? -1, pid: pid)
    try pressKey(pid, String(describing: a["key"] ?? "")); return [:]
  case "hideCursor": overlay.hide(); return [:]
  default: throw Fail("Unknown operation \"\(op)\".")
  }
}

func reply(_ id: Any, ok: Bool, _ payload: Any) {
  var o: J = ["id": id, "ok": ok]
  o[ok ? "data" : "error"] = payload
  if let d = try? JSONSerialization.data(withJSONObject: o), var s = String(data: d, encoding: .utf8) {
    s += "\n"
    FileHandle.standardOutput.write(s.data(using: .utf8)!)
  }
}

// MARK: - main
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
overlay = Overlay()
let work = DispatchQueue(label: "kokoctl.work")
DispatchQueue.global().async {
  while let line = readLine() {
    guard let d = line.data(using: .utf8), let req = (try? JSONSerialization.jsonObject(with: d)) as? J, let id = req["id"], let op = req["op"] as? String else { continue }
    if op == "quit" { reply(id, ok: true, [:]); exit(0) }
    work.async {
      do { reply(id, ok: true, try handle(op, req["args"] as? J ?? [:])) }
      catch { reply(id, ok: false, (error as? Fail)?.description ?? "\(error)") }
    }
  }
  exit(0) // the app closed us
}
app.run()
