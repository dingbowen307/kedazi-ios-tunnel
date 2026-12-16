# 课搭子 iOS（内置 frpc 隧道）

和安卓版一致的能力：App 打开后自动向服务端申请隧道端口，然后在 **App 进程内**运行 frpc，
把本机变成签到出口。网页端调用的仍是 `KedaziTunnel.startTunnel / stopTunnel / getTunnelStatus`，
与安卓插件同名同参数，`web/assets/device-report.js` 不用改。

## 和安卓的区别

安卓是前台服务 + 子进程 `libfrpc.so`；iOS 禁止普通 App 启动子进程，
所以这里把 frp 的 `client.Service` 用 `gomobile bind` 编成 `Frpios.xcframework`，
由 `Sources/TunnelBridge.swift` 直接调用：

```
FrpiosStart(serverAddr, serverPort, token, remotePort) -> String  // 空串=成功
FrpiosStop()
FrpiosStatus() -> String                                          // running / stopped
```

## 工程结构

```
Sources/AppDelegate.swift       入口
Sources/WebViewController.swift WKWebView + JS 桥（KedaziDevice + KedaziTunnel）
Sources/TunnelBridge.swift      WKScriptMessageHandler，调 Frpios*
frpios/main.go                  frp 0.61.0 的 Go 封装（gomobile 输入）
frpios/go.mod / go.sum          依赖锁
.github/workflows/build-ipa.yml macOS 云构建：gomobile bind → xcodebuild → 未签名 IPA
```

## 云构建

推送后自动触发（也可手动 Run workflow）。产出 artifact `kedazi-mobile-unsigned-ipa`，
里面是 `kedazi-mobile-unsigned.ipa`。

构建步骤：
1. `actions/setup-go` 装 Go 1.22.10
2. `go install gomobile` + `gomobile init`
3. `gomobile bind -target=ios,iossimulator -iosversion=13.0 -o ../Frameworks/Frpios.xcframework .`
4. `xcodebuild -project App.xcodeproj -scheme App ... CODE_SIGNING_ALLOWED=NO archive`
5. 打包 `Payload/App.app` 为 IPA

## 已知限制

- iOS 对后台驻留有限制：App 退到后台后系统可能在几十秒到几分钟内挂起进程，
  隧道会随之暂停；回到前台自动恢复。要让 App 真正常驻后台，需要
  Apple 的 `NEPacketTunnelProvider` 扩展 + 付费开发者账号 + 正式签名，不在本工程范围。
- 未签名 IPA 装到真机需要重签（Sideloadly / 爱思助手 / AltStore 等）。
- 所有账号共用服务器上的 `127.0.0.1:10801`，同时只能有一台手机连着这个端口。
