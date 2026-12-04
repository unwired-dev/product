// ax <pid> press|value <label> [timeout] | ax <pid> wait <text> [timeout] | ax <pid> dump
// press, value: an enabled, non-text element whose title, description or value equals <label>.
// wait: any element whose title, description or value contains <text>.
import ApplicationServices
import Foundation

let arguments = CommandLine.arguments
let app = AXUIElementCreateApplication(pid_t(arguments[1])!)
let command = arguments[2]

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
  var value: AnyObject?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func texts(_ element: AXUIElement) -> [String] {
  [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap {
    attribute(element, $0) as? String
  }
}

func walk(_ element: AXUIElement, _ visit: (AXUIElement, Int) -> Bool, depth: Int = 0) -> Bool {
  if visit(element, depth) { return true }
  for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
    if walk(child, visit, depth: depth + 1) { return true }
  }
  return false
}

func matches(_ element: AXUIElement, _ label: String) -> Bool {
  if command == "wait" { return texts(element).contains { $0.contains(label) } }
  return attribute(element, kAXRoleAttribute) as? String != "AXStaticText"
    && attribute(element, kAXEnabledAttribute) as? Bool != false
    && texts(element).contains(label)
}

func locate(_ label: String, _ timeout: Double) -> AXUIElement {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    var found: AXUIElement?
    _ = walk(app) { element, _ in
      if matches(element, label) { found = element }
      return found != nil
    }
    if let found { return found }
    Thread.sleep(forTimeInterval: 0.25)
  }
  FileHandle.standardError.write("ax: \(label) not found\n".data(using: .utf8)!)
  exit(1)
}

let timeout = arguments.count > 4 ? Double(arguments[4])! : 20
switch command {
case "press":
  // React Native buttons can report an error after performing the press; the scenario
  // verifies the resulting state with its next wait.
  let result = AXUIElementPerformAction(locate(arguments[3], timeout), kAXPressAction as CFString)
  if result != .success {
    FileHandle.standardError.write("ax: press returned \(result.rawValue)\n".data(using: .utf8)!)
  }
case "value": print(attribute(locate(arguments[3], timeout), kAXValueAttribute) ?? "")
case "wait": _ = locate(arguments[3], timeout)
default:
  _ = walk(app) { element, depth in
    let role = attribute(element, kAXRoleAttribute) as? String ?? ""
    print(String(repeating: "  ", count: depth) + role + " " + texts(element).joined(separator: " | "))
    return false
  }
}
