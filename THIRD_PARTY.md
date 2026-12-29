# 参照した公開プロジェクト

通信仕様を確かめるために、次のプロジェクトを参照しました。ソースコードは取り込まず、Swiftで新しく書いています。エラーの説明文も、このアプリ用に書き起こしました。

| プロジェクト | ライセンス | 確かめたこと | 参照した版 |
| --- | --- | --- | --- |
| [koalazak/dorita980](https://github.com/koalazak/dorita980) | MIT | 接続条件（8883番、`AES128-SHA256`）、認証情報の受け取り、指令と設定の形式 | `df979df` |
| [koalazak/rest980](https://github.com/koalazak/rest980) | MIT | 操作の種類、状態の項目 | `c5e0cfe` |
| [pschmitt/roombapy](https://github.com/pschmitt/roombapy) | MIT | 状態の意味、エラー番号の対応、SUBACKを返さない個体の扱い | `413b719` |
| [NickWaterton/Roomba980-Python](https://github.com/NickWaterton/Roomba980-Python) | MIT | 認証情報の電文の長さ、エラー番号の対応 | `f782597` |
| [home-assistant/core](https://github.com/home-assistant/core)（roomba連携） | Apache-2.0 | 累積面積の単位、清掃中は一時停止してから帰還する手順 | dev（2026-12-29時点） |
| [johnnyh1975/ha_roomba_plus](https://github.com/johnnyh1975/ha_roomba_plus) | MIT | 980の接続時間、開始できない理由の番号、履歴の数え方の注意点 | `7bf7a10` |
| [asnowfix/home-automation](https://github.com/asnowfix/home-automation) | MPL-2.0 | 切断直後に接続を断られる時間の実測（i7） | `033754c` |
| [caffeinum/irobot-mcp](https://github.com/caffeinum/irobot-mcp) | MIT | 選ばれた暗号方式の実測（i4） | `e8b37d7` |
| [L4DK/Roomba-900-Local-Connect](https://github.com/L4DK/Roomba-900-Local-Connect) | READMEにMITとの記載。ライセンス文はない | 純正アプリが接続中に出るエラーの種類 | `78afebd` |

roombapy の `vendor_errors.py` と、ha_roomba_plus の翻訳ファイルにはiRobot社の文章が含まれるため、流用していません。

清掃履歴の数え方は、ha_roomba_plus が試験用に公開している実機の通信記録を手元で再生して確かめました。記録そのものは、このリポジトリに含めていません。

比較のために調べ、採用しなかったもの: [emqx/CocoaMQTT](https://github.com/emqx/CocoaMQTT)（EPL-1.0 / EDL-1.0）、[sroebert/mqtt-nio](https://github.com/sroebert/mqtt-nio)（MIT）、[simonbs/roomba](https://github.com/simonbs/roomba)、[simonbs/homebridge-roomba](https://github.com/simonbs/homebridge-roomba)。詳しくは [docs/06-review.md](docs/06-review.md) に記しています。

外部のライブラリは使っていません。
