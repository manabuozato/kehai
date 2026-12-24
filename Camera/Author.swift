import SwiftUI
#if MAC_APP_STORE
import StoreKit
#endif

enum AuthorChoice: Int, CaseIterable, Identifiable {
    case praise, suggestion, treat
    static var visible: [AuthorChoice] {
        #if MAC_APP_STORE && !STORE_TIPS
        return [.praise, .suggestion]
        #else
        return allCases
        #endif
    }
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .praise: return tr("ほめてやる。", "Give a compliment.")
        case .suggestion: return tr("ちょっと言わせて。", "Make a suggestion.")
        case .treat: return tr("おごる。", "Buy a treat.")
        }
    }
    var options: [(String, String)] {
        switch self {
        case .praise: return [
            ("help", tr("たすかった。", "That helped.")),
            ("wanted", tr("こういうの欲しかった。", "Just what I wanted.")),
            ("ease", tr("会議がちょっと楽になった。", "Meetings feel a little easier.")),
            ("fun", tr("くだらなくて好き。", "It’s silly. I love it.")),
            ("curious", tr("まだ使ってないけど好き。", "Haven’t tried it. Already a fan."))
        ]
        case .suggestion: return [
            ("setup", tr("初期設定をもっと簡単に。", "Simpler setup.")),
            ("connect", tr("会議アプリとつなぎやすく。", "Easier camera connection.")),
            ("edges", tr("髪や手の切り抜きを自然に。", "Smoother hair and hand outlines.")),
            ("speed", tr("もう少し軽く。", "Less CPU and battery use.")),
            ("layout", tr("位置や大きさを調整しやすく。", "Easier positioning and resizing.")),
            ("moods", tr("選べる気分を増やして。", "More moods to choose from."))
        ]
        case .treat: return []
        }
    }
}

enum AuthorFeedback {
    static func request(for code: String) -> URLRequest? {
        guard AuthorChoice.allCases.contains(where: { $0.options.contains { $0.0 == code } }),
              let url = URL(string: "https://kehaiwokese.app/api/feedback") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("https://kehaiwokese.app", forHTTPHeaderField: "Origin")
        request.setValue(code, forHTTPHeaderField: "X-Kehai-Choice")
        return request
    }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    static func send(_ code: String) async throws {
        guard let request = request(for: code) else { throw URLError(.badURL) }
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (_, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 204 else { throw URLError(.badServerResponse) }
    }
}

@MainActor final class AuthorPanel: NSObject, NSWindowDelegate {
    static let shared = AuthorPanel()
    static let title = tr("作者にひとこと", "A note to the developer")
    private var panel: NSWindow?
    func open() {
        if panel == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: AuthorView()))
            window.title = Self.title
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            panel = window
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) { panel = nil }
}

struct AuthorView: View {
    @State private var page: AuthorChoice?
    @State private var selection: String?
    @State private var sending = false
    @State private var sent = false
    @State private var failed = false
    var body: some View {
        VStack(spacing: 16) {
            if let page {
                HStack {
                    Button { reset() } label: {
                        Label(tr("戻る", "Back"), systemImage: "chevron.left")
                    }.disabled(sending)
                    Spacer()
                }.overlay(Text(page.title).font(.title2.bold()))
                if page == .treat {
                    #if MAC_APP_STORE && STORE_TIPS
                    StoreTips()
                    #elseif !MAC_APP_STORE
                    Text(tr("公式サイトを開けませんでした。", "Couldn’t open the website."))
                    #endif
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(page.options, id: \.0) { code, text in
                            Button { selection = code; failed = false } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: selection == code ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selection == code ? Color.accentColor : .secondary)
                                    Text(text)
                                    Spacer()
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                             .accessibilityAddTraits(selection == code ? .isSelected : [])
                        }
                    }.padding(.horizontal, 40).disabled(sending)
                    Spacer(minLength: 0)
                    Text(failed ? tr("送信を確認できませんでした。", "Couldn’t confirm delivery.") :
                         tr("選んだ項目だけを公式サイトに送ります。", "Only your choice goes to the website."))
                        .font(.callout).foregroundStyle(.secondary)
                    Button(sending ? tr("送信中…", "Sending…") : tr("送る", "Send")) {
                        guard let selection, !sending else { return }
                        sending = true
                        Task {
                            defer { sending = false }
                            do { try await AuthorFeedback.send(selection); sent = true; self.page = nil }
                            catch { failed = true }
                        }
                    }.buttonStyle(.borderedProminent).disabled(selection == nil || sending)
                }
            } else if sent {
                Image(systemName: "checkmark.circle").font(.largeTitle)
                Text(tr("ありがとう。届きました。", "Thank you. Got it!")).font(.title2.bold())
                Button(tr("戻る", "Back")) { reset() }
            } else {
                Text(tr("作者にひとこと", "A note to the developer")).font(.title.bold())
                HStack(spacing: 12) {
                    ForEach(AuthorChoice.visible) { item in
                        Button {
                            #if !MAC_APP_STORE
                            if item == .treat, let url = URL(string: "https://kehaiwokese.app/#treats"),
                               NSWorkspace.shared.open(url) { return }
                            #endif
                            page = item
                        } label: {
                            VStack(spacing: 12) {
                                AuthorArt(choice: item)
                                Text(item.title).font(.headline).foregroundStyle(Color.primary)
                                Text(item == .treat ? tipLabel : tr("0円", "Free"))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            .frame(width: 160, height: 202)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }.padding(22).frame(width: 550, height: 390)
    }
    private var tipLabel: String {
        #if MAC_APP_STORE
        tr("アプリ内課金", "In-app purchase")
        #else
        tr("公式サイトへ ↗", "Website ↗")
        #endif
    }
    private func reset() { page = nil; selection = nil; sent = false; failed = false }
}

enum AuthorImage {
    static func image(_ name: String) -> Image {
        if let url = Bundle.main.url(forResource: name, withExtension: name == "pair" ? "webp" : "png"),
           let image = NSImage(contentsOf: url) { return Image(nsImage: image) }
        return Image(systemName: "bubble.left")
    }
}

struct AuthorArt: View {
    let choice: AuthorChoice
    var body: some View {
        let tip = choice == .treat
        AuthorImage.image(tip ? "tip-0" : "pair").resizable()
            .frame(width: tip ? 112 : 224, height: 112)
            .offset(x: tip ? 0 : choice == .praise ? 56 : -56)
            .frame(width: 112, height: 112).clipped()
            .background(.white).clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }
}

