import AppKit
let pid=pid_t(CommandLine.arguments[1])!
let app=NSRunningApplication(processIdentifier:pid)!
print(app.bundleURL?.path ?? "-", app.localizedName ?? "-")
let im=app.icon!; let rep=NSBitmapImageRep(data:im.tiffRepresentation!)!
try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[2]))
