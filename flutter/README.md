# WorkCalendar Flutter 1.0.0-alpha.11+37

Windows x64 与 Android ARM64 独立开发预览。分发包不附个人记录。Windows 从空白 userdata/.portable 开始，Android 包名 com.mech.workcalendar.preview7。不要覆盖旧版 data 目录。

## alpha.11 配对与获奖分段

- 两端使用同一预览版，连接同一可信局域网。在电脑的设置里打开“设备配对与数据同步”，开启接收。多个地址时选与手机同网段的地址。Android 在同一页面点“扫码配对电脑”，核对电脑地址和配对码后发出请求，电脑批准。三分钟内一次有效。无摄像头时可展开手动配对，使用含指纹的完整 HTTPS 地址和配对码。仅支持局域网 IPv4。无法连接时检查防火墙和无线网络的设备隔离。
- 扫码只建立配对。拉取从电脑到手机，推送方向相反，首次同步先备份。传输包含原件，请留足空间。只查看图片可以使用“查看电脑上的凭证图片”，按需读取预览，不写入本机记录。Android 可选择“记住这台电脑”，本机用 Android Keystore 加密保存当前授权。电脑重启或关闭接收后需重新扫码。选择“下载离线预览”可缓存整套压缩图片，下载成功后才替换本机的离线相册。相册独立于业务数据和备份，忘记配对不会清空相册。电脑可单独撤销设备授权，关闭接收会使全部授权失效。撤销不删除已传输的数据。
- 获奖按比赛系列、获奖级别、年份或奖项等级分组。多条组首次默认收起。超过 20 条时按当前列表顺序每 20 条分段，首次只展开首段，可单独收放或一键收起各段。普通浏览的开合状态按分组方式和位置保存，搜索与筛选操作不改变正常浏览偏好。旧版的比赛系列折叠偏好在首次使用时读取。
- 经典表格可整行查看。凭证查看器支持另存原件，包括 PDF、HTML 和图片。手机相机画面由应用内置的 jsQR 本地处理。未进行真实 Android 相机、跨设备网络和生产签名验收。
- 验证命令为 `flutter test`、`dart analyze lib test tool`、`dart tool/check_qr.dart | node tool/verify_qr.cjs` 和 Windows 上的 `dart tool/verify_tls.dart`。二维码往返验证采用合成图像，TLS 测试只使用临时库和本机回环。

## 经典首页

未设置界面偏好时默认使用经典首页，明确选择的新版界面继续保留。大窗口采用侧栏和列表，紧凑窗口将筛选收进菜单，比赛信息按卡片换行。Ctrl+F 搜索，Esc 关闭详情或清除筛选。顶部统计、截止提醒、倒计时与时间线均以官网截止日期为准。本月只统计本月尚未截止且未提交、未归档、未放弃的比赛。图表统计从明天起 12 周，不包括今天。

最近导入记录界面导入的时间和计数，不扫描导出目录。测试可用 flutter test test/classic_layout_test.dart，设置 WC_UI_SHOTS 指向已创建的临时目录即可另存合成数据截图。Android 延用 preview7 预览渠道，应用版本为 alpha.11+37。

## 日期和旧数据

以本地自然日为单位。距离官方截止 0 至 7 天时提示，当天仍可提交，次日显示已截止。具体时刻和时区写入截止说明，保留官网原文。没有官网日期时不使用提前提醒日期代填。旧 JSON 的 suggested_deadline 和 deadline_buffer_days 随附加字段保留，计算和界面忽略这两个字段。Markdown 支持官网截止、官方截止或截止列，导出包含截止说明。

## alpha.10 数据操作修复

- 桌面经典获奖页与手机共用编辑页。新记录使用独立 ID。附件的增删选择在点保存后才改变记录引用。取消编辑不修改引用。原件不会因移除引用而删除。
- 经典模式粘贴数据，先查看新增、更新和错误，再确认。预览后数据变化会停止写入。旧格式文本以官网截止列为准。
- 经典比赛编辑支持含冒号的里程碑名称与中文分隔符。无效日期会阻止保存。修改提交方式和文件格式时保留扩展键。详情中可恢复自动状态。
- 本版仍为开发预览，未通过 Android 真机和跨设备验收。Windows 更新需使用 tool/package_update.py 生成带清单的专用更新包，便携 ZIP 仅供全新解压。已在隔离目录验证 alpha.9 到 alpha.10 的更新脚本、错误哈希拒绝和中断日志回退。

## 重建

使用 Flutter 3.47.7、Dart 3.13.5。Windows 安装 Visual Studio 桌面 C++ 工具，并把标准 SQLite x64 动态库所在目录加入 PATH 和 WC_SQLITE_DIR。可用 Python 3.13 x64 的 DLLs 目录。Windows 局域网接收端使用系统自带的 Windows PowerShell 和 .NET Framework 4.8 在内存中生成临时证书，无需单独安装 OpenSSL。Android 使用 JDK 21、Android SDK 36。项目仅配置 preview 渠道及测试签名。

```
flutter pub get
flutter analyze lib test
flutter test
flutter build windows --release
flutter build apk --flavor preview --target-platform android-arm64 --release
```

Windows 运行 dart tool/verify_tls.dart 可核对错误证书拒绝、续传与双向合并。dart tool/large_restore.dart 166 使用 166 个合成文件测试导出、恢复及逐项校验，建议临时目录至少预留 14 GiB。两者只使用合成数据。

## 本地构建环境差异

本次 Windows 采用同一 Flutter 引擎的旧版原生宿主配合重新编译的 AOT、资源和 sqlite3.dll。未在本机从 C++ 重新链接宿主。实际 Android 离线构建使用工作区临时依赖副本。file_selector_android 的 Gradle 插件版本切换至 9.1.0、Kotlin 2.4.0、AndroidX Annotation 1.9.1，open_filex 的临时构建采用 AGP 9.1.0、Kotlin 2.4.0 和 androidx.core 1.13.1。没有修改全局缓存。在线标准构建与 CI 尚待独立验证。

SQLite 保存最近 20 代成对 JSON 快照，另保留兼容 JSON、回滚日志与文件快照。尚未改成逐行关系表。原始附件按引用导出，ZIP 走文件流。旧 Android JSON 只适用于小库。对话记录按需保存在本机明文文件，切换服务前可清空。开发预览不得用于替换生产安装。

## 迁移和配对验证

- `dart tool/check_legacy.dart "旧版数据目录" "另一份数据目录"` 只读预检，汇总记录、非空字段差异、原件及同名同哈希数量。
- `dart tool/roundtrip_legacy.dart "旧版数据目录"` 在系统临时目录内执行导入、重开、导出、恢复、再次重开及逐项校验。建议空闲空间大于原件总量的三倍。跳过图片缩略图生成。正常结束删除临时副本，异常断电可能残留敏感文件。
- 拉取时如打开合并，可逐项选择对端非空字段，列表整体选择，凭证只追加，本机手动状态优先。核对期间发生本机写入会中止。推送遇到接收端记录较新或同时间内容不一致会拒绝该批次。配对双方使用同版客户端，断点暂存文件在 sync-staging，取消后可重新配对续传。
