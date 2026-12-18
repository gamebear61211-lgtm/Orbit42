import SwiftUI
import PhotosUI
import WebKit

/// 12-18 使用者選「做，但桌布讓我在手機相簿選」：手機版玻璃模式（跟 Mac 的玻璃模式同一套配色，GlassPalette 共用）
/// - iPhone 的 App 讀不到手機桌布 ⇒ 從相簿挑一張，存在 App 裡（Documents/glass-wallpaper.jpg），整個 App 底下鋪這張
/// - 配色照這張圖算：深色玻璃帶桌布色調、暖白字、強調色取代紅綠；球體網頁送 karaGlass、終端機網頁送 orbitGlass
/// - 衛星分頁的清單、終端機的鍵盤列都變半透明毛玻璃；終端機底下一直留著輸入框（像影片的「Talk to Claude」）
/// - 預設關；關掉就回原本的黑底
@MainActor
final class PhoneGlass: ObservableObject {
    static let shared = PhoneGlass()
    static let key = "orbit.glass"
    @Published var on: Bool = UserDefaults.standard.bool(forKey: PhoneGlass.key) {
        didSet { UserDefaults.standard.set(on, forKey: Self.key) }
    }
    @Published private(set) var image: UIImage?
    @Published private(set) var palette: GlassPalette = .fallback

    private static var file: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("glass-wallpaper.jpg") }

    private init() { load() }

    private func load() {
        guard let d = try? Data(contentsOf: Self.file), let img = UIImage(data: d) else { image = nil; palette = .fallback; return }
        image = img
        palette = img.cgImage.map { GlassPalette.analyze(image: $0) } ?? .fallback
    }

    /// 從相簿挑到的圖：縮到長邊 2400（省記憶體）存成 JPEG，再算配色，順便打開玻璃模式
    func setWallpaper(_ data: Data) {
        guard let src = UIImage(data: data) else { return }
        let s = min(1, 2400 / max(src.size.width, src.size.height))
        let size = CGSize(width: (src.size.width * s).rounded(), height: (src.size.height * s).rounded())
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in src.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpg = img.jpegData(compressionQuality: 0.88) else { return }
        try? jpg.write(to: Self.file, options: .atomic)
        load()
        on = true
    }

    /// 跟 Mac 的 GlassMode.jsInfo 同格式：{on, dark, tint, accent}
    var jsInfo: [String: Any] { ["on": on, "dark": palette.dark, "tint": palette.tint.hex, "accent": palette.accent.hex] }

    var tint: Color { Color(red: palette.tint.r, green: palette.tint.g, blue: palette.tint.b) }
    var accent: Color { Color(red: palette.accent.r, green: palette.accent.g, blue: palette.accent.b) }
    var ink: Color { palette.dark ? Color(red: 0.95, green: 0.93, blue: 0.87) : Color(white: 0.08) }

    /// 把玻璃開關和配色推給一個網頁（球體：karaGlass，關掉也會自己清乾淨；終端機：orbitGlass）。off＝關掉時網頁原本的底色
    func push(_ w: WKWebView?, sphere: Bool, off: UIColor = .black) {
        guard let w else { return }
        let bg: UIColor = on ? .clear : off
        w.backgroundColor = bg; w.scrollView.backgroundColor = bg
        js(w, sphere ? "window.karaGlass" : "window.orbitGlass", [jsInfo])
    }
}

/// 整個 App 底下的桌布：圖等比填滿＋桌布底色暗層（跟 Mac 全螢幕時同一套）
struct GlassBackdrop: View {
    @ObservedObject var glass = PhoneGlass.shared
    var body: some View {
        ZStack {
            if let img = glass.image {
                Image(uiImage: img).resizable().scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            } else { Color.black }
            glass.tint.opacity(glass.palette.dark ? 0.35 : 0.30)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// 衛星分頁最下面的設定：玻璃模式開關＋從相簿選桌布
struct GlassSettings: View {
    @ObservedObject var glass = PhoneGlass.shared
    @State private var pick: PhotosPickerItem?
    var body: some View {
        Toggle(isOn: $glass.on) { Label("玻璃模式（透出桌布）", systemImage: "square.on.square") }
        PhotosPicker(selection: $pick, matching: .images) {
            Label(glass.image == nil ? "從相簿選桌布" : "換一張桌布", systemImage: "photo.on.rectangle")
        }
        .onChange(of: pick) { _, item in
            guard let item else { return }
            Task {
                if let d = try? await item.loadTransferable(type: Data.self) { glass.setWallpaper(d) }
                pick = nil
            }
        }
        if glass.on, glass.image == nil { Text("還沒選桌布：先用深色玻璃，選了圖之後配色會跟著那張圖變").font(.footnote).foregroundStyle(.secondary) }
    }
}
