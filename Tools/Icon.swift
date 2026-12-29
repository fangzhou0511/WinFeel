import AppKit

let base = URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let side = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:side,pixelsHigh:side,bitsPerSample:8,
                                   samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
                                   bytesPerRow:0,bitsPerPixel:0)!
        let draw = NSGraphicsContext(bitmapImageRep:rep)!
        NSGraphicsContext.current = draw
        let ctx = draw.cgContext
        ctx.scaleBy(x:CGFloat(side)/1024,y:CGFloat(side)/1024)
        let tile = NSBezierPath(roundedRect:NSRect(x:99,y:99,width:826,height:826),xRadius:192,yRadius:192)
        ctx.saveGState()
        ctx.setShadow(offset:CGSize(width:0,height:-16),blur:29,color:CGColor(gray:0,alpha:0.23))
        NSColor.systemBlue.setFill(); tile.fill()
        ctx.restoreGState()
        let colors = [NSColor(srgbRed:0.30,green:0.71,blue:1,alpha:1),
                      NSColor(srgbRed:0.10,green:0.41,blue:0.96,alpha:1),
                      NSColor(srgbRed:0.16,green:0.19,blue:0.73,alpha:1)]
        NSGradient(colors:colors)!.draw(in:tile,angle:-62)
        NSColor.white.withAlphaComponent(0.23).setStroke()
        tile.lineWidth = 6; tile.stroke()
        let arrow = NSBezierPath()
        arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
        arrow.lineWidth = size == 16 ? 75 : 63
        arrow.move(to:.init(x:268,y:632)); arrow.line(to:.init(x:748,y:632))
        arrow.move(to:.init(x:620,y:768)); arrow.line(to:.init(x:756,y:632)); arrow.line(to:.init(x:620,y:496))
        NSColor.white.setStroke()
        ctx.setShadow(offset:CGSize(width:0,height:-7),blur:9,color:CGColor(gray:0,alpha:0.12))
        arrow.stroke()
        ctx.translateBy(x:1024,y:1024); ctx.rotate(by:.pi)
        arrow.stroke()
        NSGraphicsContext.current = nil
        let suffix = scale == 2 ? "@2x" : ""
        let url = base.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try rep.representation(using:.png,properties:[:])!.write(to:url)
    }
}
