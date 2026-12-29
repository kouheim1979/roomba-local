# 参照した公開プロジェクト

通信仕様を確かめるために、次のプロジェクトを参照しました。ソースコードは取り込まず、Swiftで新しく書いています。エラーの説明文も、このアプリ用に書き起こしました。

| プロジェクト | ライセンス | 確かめたこと | 参照した版 |
| --- | --- | --- | --- |
| [koalazak/dorita980](https://github.com/koalazak/dorita980) | MIT | 接続条件（8883番、`AES128-SHA256`）、認証情報の受け取り、指令と設定の形式 | `df979df` |
| [koalazak/rest980](https://github.com/koalazak/rest980) | MIT | 操作の種類、状態の項目 | `c5e0cfe` |
| [pschmitt/roombapy](https://github.com/pschmitt/roombapy) | MIT | 状態の意味、エラー番号の対応、SUBACKを返さない個体の扱い | `413b719` |
| [NickWaterton/Roomba980-Python](https://github.com/NickWaterton/Roomba980-Python) | MIT | 認証情報の電文の長さ、エラー番号の対応 | `f782597` |
| [home-assistant/core](https://github.com/home-assistant/core)（roomba連携） | Apache-2.0 | 累積面積の単位、清掃中は一時停止してから帰還する手順 | dev（2026-12-29時点） |

roombapy の `vendor_errors.py` にはiRobot社の文章が含まれるため、流用していません。

外部のライブラリは使っていません。
