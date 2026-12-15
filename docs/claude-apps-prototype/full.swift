import AppKit
// full-bleed base: terracotta fill + original art cropped to its squircle, badge inside safe area
let a=CommandLine.arguments; let src=NSImage(contentsOfFile:a[1])!; let sym=a[2]; let hex=a[3]
let S:CGFloat=1024; let img=NSImage(size:NSSize(width:S,height:S)); img.lockFocus()
NSColor(red:0.80,green:0.45,blue:0.34,alpha:1).setFill(); NSRect(x:0,y:0,width:S,height:S).fill()
src.draw(in:NSRect(x:-120,y:-120,width:S+240,height:S+240), from:.zero, operation:.sourceOver, fraction:1)
let d:CGFloat=360; let r=NSRect(x:S-d-120,y:120,width:d,height:d)
var c:UInt64=0; Scanner(string:hex).scanHexInt64(&c)
let col=NSColor(red:CGFloat((c>>16)&255)/255,green:CGFloat((c>>8)&255)/255,blue:CGFloat(c&255)/255,alpha:1)
NSColor.white.setFill(); NSBezierPath(ovalIn:r.insetBy(dx:-16,dy:-16)).fill(); col.setFill(); NSBezierPath(ovalIn:r).fill()
let cfg=NSImage.SymbolConfiguration(pointSize:190,weight:.bold).applying(.init(paletteColors:[.white]))
if let s=NSImage(systemSymbolName:sym,accessibilityDescription:nil)?.withSymbolConfiguration(cfg){let z=s.size; s.draw(in:NSRect(x:r.midX-z.width/2,y:r.midY-z.height/2,width:z.width,height:z.height))}
img.unlockFocus()
let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1024,pixelsHigh:1024,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep); img.draw(in:NSRect(x:0,y:0,width:S,height:S)); NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:a[4]))
