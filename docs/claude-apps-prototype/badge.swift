import AppKit
let a=CommandLine.arguments; let base=NSImage(contentsOfFile:a[1])!; let sym=a[2]; let hex=a[3]
let S:CGFloat=1024; let img=NSImage(size:NSSize(width:S,height:S)); img.lockFocus()
base.draw(in:NSRect(x:0,y:0,width:S,height:S))
let d:CGFloat=400; let r=NSRect(x:S-d-40,y:40,width:d,height:d)
var c:UInt64=0; Scanner(string:hex).scanHexInt64(&c)
let col=NSColor(red:CGFloat((c>>16)&255)/255,green:CGFloat((c>>8)&255)/255,blue:CGFloat(c&255)/255,alpha:1)
NSColor.white.setFill(); NSBezierPath(ovalIn:r.insetBy(dx:-18,dy:-18)).fill()
col.setFill(); NSBezierPath(ovalIn:r).fill()
let cfg=NSImage.SymbolConfiguration(pointSize:210,weight:.bold).applying(.init(paletteColors:[.white]))
if let s=NSImage(systemSymbolName:sym,accessibilityDescription:nil)?.withSymbolConfiguration(cfg){let z=s.size; s.draw(in:NSRect(x:r.midX-z.width/2,y:r.midY-z.height/2,width:z.width,height:z.height))}
img.unlockFocus()
let rep=NSBitmapImageRep(data:img.tiffRepresentation!)!; try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:a[4]))
