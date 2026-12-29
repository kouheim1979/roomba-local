import SwiftUI

struct AboutView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            Section("しくみ") {
                Text("iPhoneからルンバへ、自宅のWi-Fiの中だけで直接つなぎます。iRobotのクラウドも、ほかのサーバーも使いません。")
                Text("ルンバが同時に受け付ける接続は1台だけです。このアプリは開いている間だけ接続し、閉じると切断します。純正アプリと同時には使えません。")
                Text("外出先からは操作できません。")
            }
            Section("プライバシー") {
                Text("BLID・パスワード・証明書は、このiPhoneのKeychainにだけ保存します。記録や診断結果には含めません。")
                Text("履歴や電池の記録も端末の中だけに保存し、どこにも送りません。解析や広告の仕組みは入っていません。")
            }
            Section("安全") {
                Text("登録時に確認した証明書と一致する相手にだけ接続します。一致しないときや期限が切れているときは、操作を止めて理由を表示します。")
                Text("通信が切れたあとに、掃除開始などの指令を自動で送り直すことはしません。")
            }
            Section("ウィジェットとSiri") {
                Text(app.canShareWithWidget
                    ? "ホーム画面のウィジェットには、最後に受信した状態を表示します。"
                    : "このインストール方法では共有領域を使えないため、ウィジェットに状態を表示できません。ボタンからアプリを開くことはできます。")
                Text("「ショートカット」アプリで、掃除の開始・一時停止・帰還・状態確認を使えます。自宅のWi-Fiにつながっている必要があります。")
            }
            Section {
                Text("このアプリは個人が作った非公式のものです。iRobot社とは関係がなく、同社の承認や支援も受けていません。RoombaはiRobot社の商標です。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("使い方とプライバシー")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AcknowledgementsView: View {
    private struct Project: Identifiable {
        let id: String
        let license: String
        let use: String
        let url: URL?
    }

    private let projects = [
        Project(id: "dorita980", license: "MIT License", use: "接続条件、認証情報の受け取り手順、指令と設定の形式", url: URL(string: "https://github.com/koalazak/dorita980")),
        Project(id: "rest980", license: "MIT License", use: "操作の種類と状態の項目", url: URL(string: "https://github.com/koalazak/rest980")),
        Project(id: "roombapy", license: "MIT License", use: "状態の意味、エラー番号の対応、960・980の注意点", url: URL(string: "https://github.com/pschmitt/roombapy")),
        Project(id: "Roomba980-Python", license: "MIT License", use: "認証情報の電文の長さ、エラー番号の対応", url: URL(string: "https://github.com/NickWaterton/Roomba980-Python")),
        Project(id: "Home Assistant（roomba連携）", license: "Apache License 2.0", use: "面積の単位、帰還の前に一時停止する手順", url: URL(string: "https://www.home-assistant.io/integrations/roomba/")),
        Project(id: "Roomba+（ha_roomba_plus）", license: "MIT License", use: "980の接続時間、開始できない理由の番号、履歴の数え方の注意点", url: URL(string: "https://github.com/johnnyh1975/ha_roomba_plus")),
        Project(id: "asnowfix/home-automation", license: "Mozilla Public License 2.0", use: "切断直後に接続を断られる時間の実測", url: URL(string: "https://github.com/asnowfix/home-automation")),
        Project(id: "irobot-mcp", license: "MIT License", use: "本体が選んだ暗号方式の実測", url: URL(string: "https://github.com/caffeinum/irobot-mcp")),
        Project(id: "Roomba-900-Local-Connect", license: "READMEにMITとの記載", use: "純正アプリが接続中に出るエラーの種類", url: URL(string: "https://github.com/L4DK/Roomba-900-Local-Connect"))
    ]

    var body: some View {
        List {
            Section {
                ForEach(projects) { project in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(project.id).font(.headline)
                        Text(project.license).font(.subheadline)
                        Text(project.use).font(.footnote).foregroundStyle(.secondary)
                        if let url = project.url {
                            Link("プロジェクトのページ", destination: url).font(.footnote)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                Text("通信仕様を確かめるために参照しました。プログラムはこのアプリ用に新しく書いたもので、これらのソースコードは含んでいません。外部のライブラリも使っていません。")
            }
        }
        .navigationTitle("参考にした公開プロジェクト")
        .navigationBarTitleDisplayMode(.inline)
    }
}
