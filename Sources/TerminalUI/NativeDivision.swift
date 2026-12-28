import SwiftUI

public struct NativeDivision: NSViewRepresentable {
    public init(vertical: Bool, fraction: Double, first: AnyView, second: AnyView, changed: @escaping (Double) -> Void) {
        self.vertical = vertical
        self.fraction = fraction
        self.first = first
        self.second = second
        self.changed = changed
    }

    public let vertical: Bool
    public let fraction: Double
    public let first, second: AnyView
    public let changed: (Double) -> Void
    public func makeNSView(context: Context) -> DividerView {
        let view = DividerView(frame:NSRect(x:0,y:0,width:850,height:500))
        view.isVertical = vertical
        view.dividerStyle = .thin
        view.fraction = fraction
        view.addArrangedSubview(NSHostingView(rootView:first))
        view.addArrangedSubview(NSHostingView(rootView:second))
        view.delegate = view
        return view
    }
    public func updateNSView(_ view: DividerView,context: Context) {
        view.changed = changed
        if view.fraction != fraction {
            view.fraction = fraction
            view.resizeSubviews(withOldSize:view.bounds.size)
        }
        (view.arrangedSubviews[0] as? NSHostingView<AnyView>)?.rootView = first
        (view.arrangedSubviews[1] as? NSHostingView<AnyView>)?.rootView = second
    }
    public final class DividerView: NSSplitView, NSSplitViewDelegate {
        var fraction = 0.5
        var changed: ((Double)->Void)?
        var span: CGFloat { (isVertical ? bounds.width : bounds.height) - dividerThickness }
        var minimum: CGFloat { min(span/2,isVertical ? 280 : 160) }
        public override func resizeSubviews(withOldSize oldSize:NSSize) {
            guard arrangedSubviews.count == 2, span > 0 else { return }
            let position = max(minimum,min(span-minimum,span*fraction))
            var first = bounds, second = bounds
            if isVertical {
                first.size.width = position
                second.origin.x = position + dividerThickness
                second.size.width = span-position
            } else {
                first.size.height = position
                second.origin.y = position + dividerThickness
                second.size.height = span-position
            }
            arrangedSubviews[0].frame = first
            arrangedSubviews[1].frame = second
        }
        public func splitView(_ splitView:NSSplitView,constrainSplitPosition proposedPosition:CGFloat,ofSubviewAt index:Int) -> CGFloat {
            max(minimum,min(span-minimum,proposedPosition))
        }
        public override func mouseDown(with event:NSEvent) {
            super.mouseDown(with:event)
            guard span > 0,let frame = arrangedSubviews.first?.frame else { return }
            fraction = (isVertical ? frame.width : frame.height)/span
            changed?(fraction)
        }
    }
}
