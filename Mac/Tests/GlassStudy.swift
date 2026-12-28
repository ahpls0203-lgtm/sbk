#if GLASS_STUDY
import AppKit
import SwiftUI

// 仅比较材质，复用产品面板，SwiftUI 对照仅编入独立探针。
// 本文件和 Panel.swift 的复用来源及 MIT 声明见 ThirdPartyNotices.txt。
enum GlassMode: String, CaseIterable {
    case regular, appKit, swiftUI, appearsActive, materialActive, both, silicaAppKit, silicaSwiftUI

    @MainActor func materialView() -> NSView? {
        guard self != .regular, self != .appKit, self != .silicaAppKit else { return nil }
        let view = NSHostingView(rootView: SwiftGlass(mode:self))
        view.sizingOptions = []
        return view
    }
}

private struct SwiftGlass: View {
    let mode: GlassMode
    var body: some View {
        let lens = Color.clear.frame(maxWidth:.infinity,maxHeight:.infinity)
            .glassEffect(.clear.tint(.black.opacity(0.06)), in: .capsule)
        switch mode {
        case .appearsActive: lens.environment(\.appearsActive,true)
        case .materialActive: lens.materialActiveAppearance(.active)
        case .both: lens.materialActiveAppearance(.active).environment(\.appearsActive,true)
        default: lens
        }
    }
}
#endif
