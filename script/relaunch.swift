import AppKit
import Foundation

// Ask only this build to terminate normally. The delegate protects live sessions.
let url = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let instances = NSRunningApplication.runningApplications(
  withBundleIdentifier: "studio.safeshot.mac"
)
.filter { $0.bundleURL?.standardizedFileURL.path == url.path }
for app in instances {
  if !app.isTerminated { _ = app.terminate() }
}
let deadline = Date().addingTimeInterval(4)
while Date() < deadline && instances.contains(where: { !$0.isTerminated }) {
  RunLoop.main.run(until: Date().addingTimeInterval(0.1))
}
if instances.contains(where: { !$0.isTerminated }) {
  print("Safe Shot 中仍有任务，请先完成或取消编辑，再重新构建。")
  exit(1)
}
