# 言漾 VoxRipple · Mac

在设置的听写页选择 Apple 本机中文或千问，保存设置。已配置时冷启动只显示菜单栏图标，访达重新打开可回到设置。
允许麦克风后可用菜单听写。允许输入监控并启用全局按键后，轻按右 Option 开录，再按结束。Esc 取消。
录音时单独按空格可停止、整理并写入。这个开关独立生效。关闭时、空闲、组合键和录音前已按住的空格放行。
只有输入监控时仍能用触发键，成稿可在 Mac 按 ⌘V 粘贴。拦截空格和光标直写还需辅助功能，未授权时从菜单停止并整理。
按键结束可保留原稿或整理后写入。本机整理会去除明确口头语、合并部分重复并整理标点。
Streaming 实时识别搭配本机或 Qwen Flash 整理。云整理另外上传文字。切换设备、模型、整理方式和触发键后请保存。
[Message](https://help.aliyun.com/zh/model-studio/qwen-asr-message-client-events) 任务开始即启用中间结果与句末整理。
[Omni](https://help.aliyun.com/zh/model-studio/qwen-omni) 停录后发送整段 WAV，Base64 须小于 10 MB，约 3 分 54 秒。超限即停，不截断。
后两种路线都只返回成稿，不将预览当作第二份原稿，不自动改用其他模型。
润色失败不会写入或重发。菜单「上次听写」只显示固定类别，可用「重新复制上次成稿」取回原稿。
按[百炼错误码](https://help.aliyun.com/zh/model-studio/error-code)区分额度或账户状态和限流，单独的 HTTP 403 只提示访问受限。
菜单显示「已复制」时，在目标处按 ⌘V（Command + V）。提示「写入未确认」或「写入未核验」时请先检查最后的目标，避免重复粘贴。
若同时显示「已复制」，仅在确认缺稿后按 ⌘V。期间有新复制或进入敏感输入时保留原板，可切换到安全位置后从菜单取回成稿。
「最近听写回执」仅在内存列出最近三次判定阶段、剪贴板处理和所选提示音，不记录正文、目标或时间。退出即清空。
设置页另保留最近三次故障的分钟和固定分类，阶段由分类推导。可手动清空。不会保存听写正文、目标、录音或服务回显。

升级前在各个旧版本的菜单中复制并保存暂存稿，逐一退出，再打开新版。菜单首行可核对版本。
若旧版在新版运行中打开，新版会暂停。请点「查看保留稿」手动保存，再退出重开。不会自动退出其他版本或补写。

## 构建与隔离自检

飞汐清透版的母图、配色映射和浅深 SVG 在 [Artwork](../Artwork/)。构建直接复制 `Resources` 中的 ICNS 原件。
访达和应用主图固定用浅色 `VoicePen.icns`。设置页在深色外观下显示 `VoicePenDark.icns`，菜单栏保留单色状态图。

目标为 Apple 芯片、macOS 26 及以上。构建需要相应 Swift 工具链、Python 3 和 Tingting 合成声音。
自有代码采用 GPL-3.0-only。第三方许可保留在随包声明中。发布源码不包含个人配置、构建身份或签名材料。
本机识别仅使用已装的简体中文 SpeechTranscriber，不自动下载模型。

- `Scripts/package.sh` 构建、签名、自检、导出实际控件、制作 ZIP 并独立解包重测。
- `Scripts/test.sh --existing` 静态检查生产包，只在临时用户目录运行改标识重签的副本。原签名不变。
- `Scripts/isolated.sh "dist/言漾 VoxRipple.app" --check` 经 CMSampleBuffer 和采集回调将内置短句送入本机识别，测试只用独立文本框、专用剪贴板和内存构造的键事件。
- 将上条的 `--check` 换成 `--preview` 可在 `.build/preview/` 导出合成驱动的悬浮窗与深浅设置控件图。演示、检查和导出均不能重入真实设置。
- `Scripts/instances.sh` 用专属标识的无窗口替身复测并发启动、旧版先后打开和进程退出释放锁。
- 解压 `dist/言漾 VoxRipple-Mac.zip` 可独立运行。源码用户也可执行 `Scripts/install.sh 目标目录` 复制已构建应用，不覆盖同名文件。
- 使用本地临时签名，未做 Developer ID 公证。重新构建后系统可能要求重新授权。

## 悬浮窗玻璃

158 × 44 pt 的胶囊居中出现在鼠标所在屏幕的可用顶边下方，随系统切换浅色和深色。真实声音推动玻璃中段起伏，折光约在 88 和 152 毫秒后分别到达肩部和圆端。
讲话时，白色亮头沿柔和的七色细边顺时针移动，彩色尾迹逐渐淡去。新增有效文字越快，流光越快。停顿后迟到的新字仍可点亮，重复、标点和回退不加速。
持续有声却无新字时边缘转暖，收尾、整理和核验中保持细亮边。开启「减少动态效果」后不移动、不震动。
一道珠白光表示已核验。文稿放大镜表示未确认但已复制，眼睛表示先核对目标，缺稿从菜单取回。三种未确认情况均使用轻和声，不震动。
仅复制时显示双页，明确失败或仅暂存时显示相应图形并短震。浮窗不显示文字，详情见菜单。

设置中可开关提示音。Mac 构建显式用 `Scripts/Tones.py --mac` 生成和声，默认模式保留手机原音色。收到首个有效音频块才播放开录声，切换输出时停播。
播放不改变系统音量和默认输出，播放器没有接入识别流。扬声器声音仍可能由麦克风拾取，建议使用耳机或关闭提示音。
手机听写时，两端各自按本机开关播放提示音。

本地试用版借鉴 [Silica](https://github.com/Jenesh11/Silica) 的透明材质、外置阴影和绘制外观，
以及 [LiquidType](https://github.com/LuliYanng/LiquidType) 的胶囊布局与材质更新。
沿胶囊弧长改写 [Beam](https://github.com/tornikegomareli/beam/blob/e692c1d893e373ac92b7ece5ddf78452387cf18c/Sources/Beam/Shaders/Comet.metal) 的亮芯和单向尾迹。
来源版本和 MIT 许可见 [ThirdPartyNotices.txt](ThirdPartyNotices.txt)，随应用放在 Resources。
内侧分层辉光参考 [Aurora](https://github.com/tornikegomareli/Aurora/blob/a3f9296a1e7744529b69d8a9f9e360bf3c8c81bf/Sources/Aurora/AuroraGlow.metal) 的边缘收束原理，用 Core Graphics 独立绘制，未引入其源码或着色器。

默认仅在悬浮窗子类响应非公开的外观查询，维持活动态折射。它始终不能成为键盘或主窗口，不接收鼠标。
系统更新可能改变这些查询，造成折射减弱或显示异常。本地试用不等于适合上架。
执行 `PUBLIC_GLASS=1 Scripts/test.sh` 可重新构建并验证纯公开版本，彻底移除兼容方法。
如需打包纯公开版，可用 `PUBLIC_GLASS=1 Scripts/package.sh`。公开版在非活动状态下可能显得更雾。

独立实窗对照可用 `-D GLASS_STUDY` 编译 `Sources/{Flow,Panel}.swift Tests/GlassStudy.swift` 和自有探针，
遍历 `GlassMode.allCases` 调用 `HUD(material:)`。产品只调用 `HUD()`，不会编入对照入口。

## 实现范围

直接使用 [Apple Speech](https://developer.apple.com/documentation/speech/speechanalyzer) 和 [AppKit 玻璃视图](https://developer.apple.com/documentation/appkit/nsglasseffectview)。
[Voltip](https://github.com/sunerpy/voltip) 的 Rust、Tauri、CMake 跨端依赖超出桌面首版需要。
参考 [SpeakMore](https://github.com/zephyr4123/speakmore/tree/v0.21.0/native/mac) 的修饰键设备位和 [TypeCarrier](https://github.com/AK22AK/TypeCarrier/blob/master/Apps/macOS/Services/PasteInjector.swift) 的剪贴板版本保护思路，未引入第三方代码。

云端使用北京地域，遵循[百炼流式识别协议](https://help.aliyun.com/zh/model-studio/qwen-audio-asr-streaming-websocket-api)。
Message 须在高级选项指定北京业务空间 ID。其他路线可留空，默认使用 `dashscope.aliyuncs.com`，填写 ID 则仅连接对应北京专属域名。不会自动切换地址。
可粘贴或主动选择文字剪辑、UTF-8 单密钥文本。保存设置时写入并核对本应用钥匙串，不验证联网权限。
可在保存前主动检测识别，再按需单独检测云整理，仅发送内置合成句的音频或文字，可能计费。绿灯仅表示该次已核对，修改配置后需重测。
识别已通过而云整理受限时，请明确选择本机整理或仅原稿，避免覆盖此前可用配置。
本地格式校验按 [RFC 6750 §2.1](https://www.rfc-editor.org/rfc/rfc6750.html#section-2.1) 的字符集接受单个 `sk-` 密钥。
前缀后至少有 16 个英文字母、数字或 `._~+/-`，可在末尾带 `=` 填充。整项至多 512 字节，拒绝两项完整密钥直接拼接。
本版导入密钥、勾选启用千问并保存，核对通过即可待命。同版启动或系统会话恢复后自动静默读取本版条目。
首击可等候已在进行的准备工作，最多 650 毫秒。超时、切换焦点或取消后不会迟到开录。恢复本身永远不开麦。
静默读取使用请求级 LAContext 和文件钥匙串兼容保护，后者参考
[Voltip 的 macOS 实现](https://github.com/sunerpy/voltip/blob/v0.3.3/crates/voltip-identity/src/macos_keychain.rs)。
文件钥匙串的交互标志在进程内共享，应用串行处理百炼和配对钥匙串调用，仅在读取期间限制交互，随后恢复原值。
单独编译涉及 Writing.swift 的探针时需要在 Mac 目录加 `-import-objc-header Sources/Quiet.h`。
借鉴 [Voltip v0.3.3](https://github.com/sunerpy/voltip/blob/v0.3.3/crates/voltip-identity/src/per_build.rs)
的签名分项与 [SpeakMore v0.21.0](https://github.com/zephyr4123/speakmore/blob/v0.21.0/src/app/keys/key-store.mjs)
的配置标记与取密分离。使用系统 Security API，不复制上游代码。偏好仅记录保存过的签名标记。
不同签名（包括两种玻璃构建）各自保存、解锁、移除自己的条目。旧项保留，首次换版需主动导入。
同一进程内，Mac 与手机共用本次读取的密钥。锁屏、睡眠、切换用户或本机识别、更换密钥、版本冲突、退出都会清除授权缓存。
本机模式保存密钥不会切换服务。旧版缺业务空间的配置需要明确启用千问并保存后才能上送。
离线自检不验证真麦克风、系统全局按键、真实千问服务或实际用户目标。润色失败只保留原稿。学习本次短稿中的同音纠正需主动开启，向千问提供热词另须授权。

## 网页选区

[WebKit 的辅助功能实现](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/accessibility/mac/WebAccessibilityObjectWrapperMac.mm#L2669-L2696) 分开判断值与选区能否写入。
[网页只读属性](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/accessibility/AccessibilityNodeObject.cpp#L4529-L4542) 也影响可写性。仅凭选区属性可设无法确认编辑成功。
网页编辑框无论是否为空，都要核对焦点、角色、可写性、选区、原值与进程，才尝试一次定向单行输入。
网页多行、能力不明或超出已测长度时，按菜单提示手动粘贴。只投递一次，AX 写入回执不明时也只读核对同一目标。
两次相隔的完整读回均匹配才显示珠白扫光。若第二次短暂无值，短等后仍要求连续两次匹配。目标变化、内容回退或敏感输入均停止核验。

## 手机直连

异地初次连接需要两端预置同一个受信会合站。菜单选「跨网配对…」，准备页只显示操作和状态。
首次导出线路指纹，由站点管理员登记。点「核对登记并显示配对码…」后，站点须让两条临时连接完成会合与随机值往返。
只向本人手机展示随后出现的二维码。用手机三点菜单扫码或手动输入，双方的六位数字完全一致才点「允许配对」。
配对码单次有效 90 秒，切换文字与二维码不续时。取消、超时、换码或锁屏后，旧码失效。线路在解除配对前沿用。
仅跨网配对的手机只能听写和确认本轮投递。重开可用「连接手机 → 已配对 · 开启跨网」，换机或改同网需先解除配对。

同网初次连接时，在菜单选择「连接手机」，选择局域网或现有私有隧道地址，点「开启连接」（预置站点版为「开启同网」）。端口为 TCP 38917。
准备时可能需要钥匙串授权，可取消准备或关闭窗口。取消后即使授权完成，也不会开启这次连接。
在手机三点菜单扫码，或手动粘贴 Mac 显示的完整配对码。只在双方数字一致时允许配对。
首次信任绑定单次邀请和完整证书摘要。邀请最长 90 秒，Mac 只接受一部已批准手机。
Mac 钥匙串独立保存身份，手机使用 AndroidKeyStore 签名，重新连接时用新随机挑战验明身份。
手动关闭后须主动重开。解锁只恢复已获允许且原来开启的连接，不会恢复录音。已配对无需扫码，在手机三点菜单点「重新连接」。换机时在 Mac 点「换机或解除配对」并确认，再在手机解除。
同网连接后勾选「本次允许使用触控板」，需有辅助功能权限。手机首页空白处可点选、滚动、拖选，收音中可切换焦点。停录、编辑和交付时暂停触控，断开时释放拖选并撤销本次授权。
待机时长按手机语音键下半部，滑选 Mac 退格、复制或粘贴。终端、密码框和未知快捷键受保护。
手机录音使用 Mac 所选方式，Mac 同步显示无字浮窗，不打开桌面麦克风。Mac 在首个有效音频块播一次开录声，只有核验写入才播成功音。可在任一端单独关闭提示音。手机剪贴文字和图片不进模型。
两端预置相同会合站并同网连接后，在 Mac 点「开启跨网备用」，手机「连接线路」选「同网优先，跨网备用」。
同网和跨网共用一个手机会话。跨网只允许本次听写和确认投递，不开放触控板或剪贴通道。普通包仍可同网使用。
部署者可点「导出线路指纹…」，保存的 txt 仅含原线路 ASCII 字符串的 SHA-256 小写十六进制摘要和行末换行。
确认解除配对会断开旧线路。重新配对后应导出新指纹并在站点替换旧记录。
手机单图限静态 PNG / JPEG，手机重编码后加密传输，Mac 复核尺寸与格式。单图仅留板供手动 ⌘V，
不自动粘贴，敏感输入和期间新复制均受保护。旧式自管转发仅在同网完成配对后可选，参见[自管连接](../Remote/README.md)。
只在读回成功时确认写入，回执丢失先查看目标。

本月原价估算只使用[识别结束回执](https://help.aliyun.com/zh/model-studio/qwen-audio-asr-streaming-server-events)
和润色返回的令牌数，按北京地域[识别价格](https://help.aliyun.com/zh/model-studio/qwen-audio-3-1-asr-flash-streaming)
与[润色分档](https://help.aliyun.com/zh/model-studio/qwen-flash)计算。分档以 1 K 为 1024 个令牌。
不计折扣、缓存优惠及缺失或中断请求，仅供核对。纯本机识别与整理不调用云服务。

在 Mac 目录执行 `Scripts/loop.sh --build && Scripts/loop.sh --test` 可复测两种语言的同机回环。
测试应用与产品独立编译。测试只监听回环地址，用临时身份、合成短句、独立文本框、专用板和模拟触控出口。
