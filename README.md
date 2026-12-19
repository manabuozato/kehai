# kehai wo kese

[Windows 11 開発者向けプレビュー 0.3.8（未署名）](https://github.com/manabuozato/kehai/releases/tag/windows-v0.3.8) · [Windows build and test instructions](Windows/README.md)

A virtual camera for Mac and Windows 11 that keeps you small on the other person’s screen. [Download the Mac beta or Windows preview](https://kehaiwokese.app/#release). The app and website use Japanese when it is your first language preference and English otherwise.

<img src="Assets/kehaiCharacter.png" align="right" width="96" alt="真顔のkehai wo kese">

相手の画面に、どでかく映りたくない！

Web会議で、自分を白い画面のすみに小さく映すMacとWindows 11用の仮想カメラです。
「まあ ふつうに」「ちょこん」「すーん」「けはいをけせ」から選んで、位置や大きさ、濃さ、色の鮮やかさを調整できます。

[公式サイトで試す・無料ベータ版を入手](https://kehaiwokese.app/#release)　[不具合を報告する](https://github.com/manabuozato/kehai/issues)

「詳細」の「たまに」から「ぬるぬる」まで、人物の動きは約10秒に1回から最大30fpsまで調整できます。

## MacでZoomを使う

Appleシリコン搭載のMac、macOS 15以降。OBSやアカウント登録は不要です。

1. 公式サイトのDMGを開き、kehai wo keseを「アプリケーション」にドラッグします。DMGを取り出し、コピーしたkehai wo keseを起動します。
2. システム設定の「一般」→「ログイン項目と機能拡張」→「カメラ機能拡張」でkehai wo keseをオンにします。管理対象のMacでは管理者の承認が必要な場合があります。
3. 気分を選び、カメラの使用を許可します。Zoomのビデオ設定で「kehai wo kese」を選び、背景やぼかしをオフにします。会議前に映像を確認してください。

[Mac版 0.9.15 ベータ](https://github.com/manabuozato/kehai/releases/tag/macos-v0.9.15)では、照明の変化で人物認識が繰り返し動くのを抑えました。最初に1人で映ると、後から横に入った人の映り込みを減らします。初めから重なっている場合や、急に近づいた場合は映ることがあります。

メニューバーの「作者にひとこと」から感想や改善案を選べます。「送る」を押すと選択した項目のコードだけが公式サイトに届きます。「おごる。」はブラウザで公式サイトを開きます。

気分の選択画面かプレビューを手前にして ⌘Q を押すと、メニューバーの常駐部分も終了します。赤い閉じるボタンはウインドウだけを閉じます。

プレビューを閉じても会議中は映像が続きます。「けはいをけせ」でもカメラは動いています。映像を送らないときは会議側でビデオをオフにしてください。映像処理はMac内で行い、kehai wo keseは映像を保存・外部送信しません。[設定と診断ログについて](Camera/Privacy.txt)

## ソースから確認する

AppleシリコンのMacにmacOS 15対応のSwiftコンパイラとSDKを用意し、ターミナルで実行します。

```sh
git clone https://github.com/manabuozato/kehai.git
cd kehai
bash Camera/build.sh check
```

アプリと拡張をコンパイルし、拡張・描画のテストとバンドルの署名検証を行います。checkの出力は構造確認専用です。インストールや配布には使えません。

- White.swift はメニューバーとアプリの起動・終了、Panel.swift は気分の選択と調整画面を担当します。
- Layout.swift は配置と設定、Localization.swift は日英の表示処理を担当します。
- Capture.swift と Video.swift はカメラ入力と人物の合成を担当します。
- Camera/main.swift はCore Media I/O Camera Extension、Camera/Activation.swift は拡張の有効化を担当します。Whiteは開発時の旧名です。
- 独自の署名版を作る場合はホスト、拡張、App Group、署名要件の識別子を自分のチーム用に揃えてください。旧識別子は `git grep -n jp.manabuozato` で探せます。公式版との衝突を避けるため、仮想デバイスの識別子も変更してください。
- Camera/build.sh の release は、Developer ID Application証明書、自分のホスト用プロビジョニングプロファイルとSystem Extension権限が必要です。WHITE_TEAM、WHITE_IDENTITY、WHITE_PROFILEをローカルに設定し、必要に応じてWHITE_KEYCHAINを指定します。外部配布前に別途[Appleの公証](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)とチケットの添付を行ってください。

## 改善に参加する

気に入らなかったら、直してください。Issueやプルリクエストを歓迎します。再現手順、macOSとkehai wo keseのバージョンがあると助かります。顔や会議の映像、認証情報は投稿しないでください。

コードは[MIT License](LICENSE)です。アイコンとキャラクターは[素材の利用条件](Assets/NOTICE.md)をご覧ください。


## Code signing policy

Windows builds are currently unsigned and for testing only. No signing service has approved this project yet. [Code signing policy](Windows/README.md#code-signing-policy).
