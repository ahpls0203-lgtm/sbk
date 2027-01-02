# 言漾 · Mac

> [!WARNING]
> **0.3.53（构建 69）是源码预发布版。普通听写可能覆盖刚复制的内容。**
> 若 Mac 失去焦点、没有可写位置，或无法确认写入结果，成稿可能替换当时的非保密剪贴板内容，包括听写期间的新复制。
> 仅由应用承诺稍后提供的文件、超过 16 MiB 的内容和临时剪贴板也可能无法恢复。请先另存重要内容，在空白测试窗口试用，停录后先核对目标和剪贴板，避免重复粘贴。

本次没有发布 Mac 安装包。自行构建默认采用本地临时签名，未经过 Apple 公证。请先备份暂存稿和旧版本，切换签名后可能需要重新确认权限和密钥访问。

在设置的听写页选择 Apple 本机中文或千问，保存设置。已配置时冷启动只显示菜单栏图标，访达重新打开可回到设置。
允许麦克风后可用菜单听写。允许输入监控并启用全局按键后，轻按右 Option 开录，再按结束。Esc 取消。
录音时单独按空格可停止、整理并写入。这个开关独立生效。关闭时、空闲、组合键和录音前已按住的空格放行。
只有输入监控时仍能用触发键，成稿可在 Mac 按 ⌘V 粘贴。拦截空格和光标直写还需辅助功能，未授权时从菜单停止并整理。
按键结束可保留原稿或整理后写入。本机整理会去除明确口头语、合并部分重复并整理标点。
Streaming 和 Paraformer v2 可选本机整理或云整理。云整理另发文字，切换备用识别需手动选择。切换设备、模型、整理方式和触发键后请保存。
[Message](https://help.aliyun.com/zh/model-studio/qwen-asr-message-client-events) 任务开始即启用中间结果与句末整理。
[Omni](https://help.aliyun.com/zh/model-studio/qwen-omni) 停录后发送整段 WAV，Base64 须小于 10 MB，约 3 分 54 秒。超限即停，不截断。
[Omni Realtime](https://help.aliyun.com/zh/model-studio/omni-realtime-websocket-access) 边录边上传，停录后提交并接收流式正文。和 Message 一样需要北京业务空间 ID。
Message、Omni 和 Omni Realtime 只提供成稿，录音时放行空格。任何路线均不自动重投。
Streaming、Message 和 Paraformer v2 支持[连接复用](https://help.aliyun.com/zh/model-studio/speech-recognition-best-practices)。解锁后可预热，空闲约 18 秒释放。
在「热词」页开启光标上文后，最多发出前 48 字，热词需单独开启。Paraformer 识别阶段不带这两项。
听写云润色异常时只投一次本机整理稿或原稿。菜单「最近听写回执」可以按顺序取回最近三条 Mac 普通听写原稿，清除暂存稿或退出即清空。仅成稿模式和选区改写不进入原稿列表。
按[百炼错误码](https://help.aliyun.com/zh/model-studio/error-code)区分额度或账户状态和限流，单独的 HTTP 403 只提示访问受限。
菜单显示「已复制」时，在目标处按 ⌘V（Command + V）。提示「写入未确认」或「写入未核验」时请先检查最后的目标，避免重复粘贴。
若同时显示「已复制」，仅在确认缺稿后按 ⌘V。普通听写自动备板会替换当时的非保密内容，包括中途新复制的文字或文件。敏感输入时请切换到安全位置后从菜单取回成稿。
「最近听写回执」仅在内存列出最近三次判定阶段、剪贴板处理和所选提示音，不记录正文、目标或时间。退出即清空。
设置页另保留最近三次故障的分钟和固定分类，阶段由分类推导。可手动清空。不会保存听写正文、目标、录音或服务回显。

升级前在各个旧版本的菜单中复制并保存暂存稿，逐一退出，再打开新版。菜单首行可核对版本。
若旧版在新版运行中打开，新版会暂停。请点「查看保留稿」手动保存，再退出重开。不会自动退出其他版本或补写。

## 选中文字，语音改写

在「百炼」保存本版密钥，允许麦克风和辅助功能。主动改写时，Streaming、Paraformer v2 沿用当前识别方式。
Apple 本机中文使用已安装的本机模型识别指令，只有选区和指令文字提交百炼。Message、Omni 和 Omni Realtime 改用 Streaming 听取指令原话。
改写不改变日常听写路线，也不附带热词或光标上下文。
从菜单「改写选中」单独选择改写键，例如右 Control。需已允许输入监控并启用按键。默认仅菜单，普通语音键保持原听写行为。

1. 选中一段可编辑文字，轻按改写键，或点「用百炼改写选中文字」。胶囊显示「改写选中 · N字」后说出指令。
2. 再轻按改写键或从菜单停止。监听启用时可按 Esc 取消。按应用类别提供风格，不传窗口标题。
   默认 `deepseek-v4.1-flash-1214`，可单独选择 `qwen4-max` 高精。改写模型不改变普通整理设置，调用可能产生费用。
3. 保持原焦点和选区。完成后只定向粘贴一次，撤销由宿主应用处理。菜单「最近听写回执 → 复制改写前原文」可取回原文。
   稿件只在内存中暂存，下次成稿会替换它。焦点、选区或剪贴板有变化时先看目标，再从菜单取回成稿。

若模型原样返回，会提示「无需修改，原选区未动」，不粘贴、不播放失败音。
仅接受单个非空选区，选中原文最多 65536 字节、语音指令最多 8192 字节。优先使用 AXSelectedText。
缺少选中文字时，先做多类型内存快照，定向发送 ⌘C，读回后恢复。投递前复核焦点和选区。能读取正文及选区范围时直接逐字比对，缺少可靠读回时仍须再次 ⌘C。拒绝密码框、安全输入、终端和不可安全备份的剪贴板。
宿主执行的 ⌘C 可能被第三方剪贴板历史工具或系统同步观察到，恢复旧板不能清除外部副本。敏感素材请勿使用云改写。

交互参考 [SelectedTextKit](https://github.com/tisfeng/SelectedTextKit)、[Voicr](https://voicr.pro/)、
[VoiceInk](https://github.com/Beingpax/VoiceInk)。未引入它们的包或源码。沿用本项目的定向投递、完整流式回执与原稿保护。
[百炼参数说明](https://help.aliyun.com/zh/model-studio/deep-thinking)对应 `enable_thinking=false` 和 `stream=true`。
离线签名清单导入、主备站切换和 Android 契约见 [Remote](../Remote/README.md)。

## 构建与隔离自检

飞汐清透版的母图、配色映射和浅深 SVG 在 [Artwork](../Artwork/)。构建直接复制 `Resources` 中的 ICNS 原件。
访达和应用主图固定用浅色 `VoicePen.icns`。设置页在深色外观下显示 `VoicePenDark.icns`，菜单栏保留单色状态图。

目标为 Apple 芯片、macOS 26 及以上。构建需要相应 Swift 工具链、Python 3 和 Tingting 合成声音。
自有代码采用 GPL-3.0-only。第三方许可保留在随包声明中。发布源码不包含个人配置、构建身份或签名材料。
本机识别仅使用已装的简体中文 SpeechTranscriber，不自动下载模型。

- `Scripts/package.sh` 构建、签名、自检、导出实际控件、制作 ZIP 并独立解包重测。
- `Scripts/test.sh --existing` 静态检查生产包，只在临时用户目录运行改标识重签的副本。原签名不变。
- `Scripts/isolated.sh "dist/言漾.app" --check` 经 CMSampleBuffer 和采集回调将内置短句送入本机识别，在隔离输入框读回。
- 将参数换成 `--unit` 可用临时测试副本复测专用板、合成键事件、投递和精修。发行包剥离 Check.swift。
- 将上条的 `--check` 换成 `--preview` 可在 `.build/preview/` 导出合成驱动的悬浮窗与深浅设置控件图。演示、检查和导出均不能重入真实设置。
- `Scripts/instances.sh` 用专属标识的无窗口替身复测并发启动、旧版先后打开和进程退出释放锁。
- 解压 `dist/言漾-Mac.zip` 可独立运行。源码用户也可执行 `Scripts/install.sh 目标目录` 复制已构建应用，不覆盖同名文件。
- 使用本地临时签名，未做 Developer ID 公证。重新构建后系统可能要求重新授权。

## 悬浮窗玻璃

158 × 44 pt 的胶囊居中出现在鼠标所在屏幕的可用顶边下方，随系统切换浅色和深色。真实声音推动玻璃中段起伏，折光约在 88 和 152 毫秒后分别到达肩部和圆端。
冷白高光、接触阴影与银白水线随底色变化。说话时由透明的 Display P3 Metal 图层绘制紫银双浪，静音即隐藏。入场和收拢各约 195 毫秒。改写字数在[原生玻璃容器](https://developer.apple.com/documentation/appkit/nsglasseffectcontainerview/contentview)内融出、融回。
设置和连接手机窗口的底材在窗后合成，分段导航与主操作使用 regular 玻璃。减少透明度或增强对比度时使用实底。
讲话时，冷钛紫银双浪沿胶囊边缘扫过。声压控制亮度，新增有效文字使流光短暂加速。静音后恢复无色素晶，重复、标点和回退不加速。
持续有声却无新字时边缘转暖，收尾、整理和核验中保持细亮边。开启「减少动态效果」后用约 130 毫秒淡入淡出，取消位移和震动。
一道珠白光表示已核验。未确认时先核对目标，缺稿从菜单取回。三种未确认情况均使用轻和声，不震动。
仅复制、失败或暂存保留轻提醒与菜单详情。普通听写浮窗不显示文字。独立改写时显示选区字数，详情见菜单。

设置中可开关提示音、调整音量并试听。Mac 构建显式用 `Scripts/Tones.py --mac` 生成和声，默认模式保留手机原音色。收到首个有效音频块才播放开录声，切换输出时停播。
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
可在保存前主动检测识别，再按需单独检测润色，仅发送内置合成句的音频或文字，可能计费。绿灯仅表示该次已核对，修改配置后需重测。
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
离线自检不验证真麦克风、系统全局按键、真实千问服务或实际用户目标。改写失败保留原选区。学习本次短稿中的同音纠正需主动开启，向千问提供热词另须授权。

## 网页选区

[WebKit 的辅助功能实现](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/accessibility/mac/WebAccessibilityObjectWrapperMac.mm#L2669-L2696) 分开判断值与选区能否写入。
[网页只读属性](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/accessibility/AccessibilityNodeObject.cpp#L4529-L4542) 也影响可写性。仅凭选区属性可设无法确认编辑成功。
按 [Electron 官方指引](https://www.electronjs.org/docs/latest/tutorial/accessibility) 在应用根节点请求辅助功能树。网页重绘后复核同进程、同窗口和当前安全编辑焦点。
网页及多进程聊天框优先临时粘贴，定向发送一次 ⌘V，不模拟回车。
发键前才快照当前剪贴板，核验成功后还原。终端和无原值可核对的目标等待约 400 ms 后备板，提示核对写入，不自动重投。
临时粘贴标记为 `org.nspasteboard.TransientType`。Finder 有本地文件地址时保留主数据，跳过附带的文件承诺。密码管理器保密板不读取、不覆盖。
只有文件承诺、缺少主数据、快照超过 16 MiB 或有非保密临时标记时，直接用成稿替换当前剪贴板，向合格目标定向粘贴一次。改写仍要求选区和剪贴板版本一致。
还原旧内容前核对 changeCount。第三方工具可能留存瞬态内容，终端也可能将换行当作执行，使用前留意焦点。
两次相隔的完整读回均匹配才显示珠白扫光。若第二次短暂无值，短等后仍要求连续两次匹配。目标变化、内容回退或敏感输入均停止核验。

## 手机直连

异地初次连接需要两端选用同一个受信会合站，可预置或按 [离线清单说明](../Remote/README.md)导入。菜单选「跨网配对…」，准备页只显示操作和状态。
首次导出线路指纹，由站点管理员登记。点「核对登记并显示配对码…」后，站点须让两条临时连接完成会合与随机值往返。
只向本人手机展示随后出现的二维码。用手机三点菜单扫码或手动输入，双方的六位数字完全一致才点「允许配对」。
配对码单次有效 90 秒，切换文字与二维码不续时。取消、超时、换码或锁屏后，旧码失效。线路在解除配对前沿用。
仅跨网配对的手机只能听写和确认本轮投递。重开可用「连接手机 → 已配对 · 开启跨网」，换机或改同网需先解除配对。

同网初次连接时，在菜单选择「连接手机」，选择局域网或现有私有隧道地址，点「开启连接」（有受信站点时为「开启同网」）。端口为 TCP 38917。
准备时可能需要钥匙串授权，可取消准备或关闭窗口。取消后即使授权完成，也不会开启这次连接。
在手机三点菜单扫码，或手动粘贴 Mac 显示的完整配对码。只在双方数字一致时允许配对。
首次信任绑定单次邀请和完整证书摘要。邀请最长 90 秒，Mac 只接受一部已批准手机。
Mac 钥匙串独立保存身份，手机使用 AndroidKeyStore 签名，重新连接时用新随机挑战验明身份。
手动关闭后须主动重开。解锁只恢复已获允许且原来开启的连接，不会恢复录音。已配对无需扫码，在手机三点菜单点「重新连接」。换机时在 Mac 点「换机或解除配对」并确认，再在手机解除。
同网连接后勾选「本次允许使用触控板」，需有辅助功能权限。手机首页空白处可点选、滚动、拖选，收音中可切换焦点。停录、编辑和交付时暂停触控，断开时释放拖选并撤销本次授权。
待机时长按手机语音键下半部，滑选 Mac 退格、复制或粘贴。终端、密码框和未知快捷键受保护。
手机录音使用 Mac 所选方式，Mac 同步显示无字浮窗，不打开桌面麦克风。Mac 在首个有效音频块播一次开录声，只有核验写入才播成功音。可在任一端单独关闭提示音。手机剪贴文字和图片不进模型。
两端选用相同会合站并跨网勾选「本次允许跨网触控板」。同网连接后，在 Mac 点「开启跨网备用」，手机「连接线路」选「同网优先，跨网备用」。
同网和跨网共用一个手机会话。跨网默认只开启听写，另勾选「本次允许跨网触控板」才可操作，禁止跨网剪贴板与传图。普通包仍可同网使用。
部署者可点「导出线路指纹…」，保存的 txt 仅含原线路 ASCII 字符串的 SHA-256 小写十六进制摘要和行末换行。
确认解除配对会断开旧线路。重新配对后应导出新指纹并在站点替换旧记录。
手机单图限静态 PNG / JPEG，手机重编码后加密传输，Mac 复核尺寸与格式。单图仅留板供手动 ⌘V，
不自动粘贴，敏感输入和期间新复制均受保护。旧式自管转发仅在同网完成配对后可选，参见[自管连接](../Remote/README.md)。
只在读回成功时确认写入，回执丢失先查看目标。

本月原价估算只使用[识别结束回执](https://help.aliyun.com/zh/model-studio/qwen-audio-asr-streaming-server-events)
和润色返回的令牌数，按北京地域[识别价格](https://help.aliyun.com/zh/model-studio/qwen-audio-3-1-asr-flash-streaming)
与[模型价格](https://help.aliyun.com/zh/model-studio/model-pricing)估算。缺少单价或完整用量时标记为不完整。
不计折扣、缓存优惠及缺失或中断请求，仅供核对。纯本机识别与整理不调用云服务。

在 Mac 目录执行 `Scripts/loop.sh --build && Scripts/loop.sh --test` 可复测两种语言的同机回环。
测试应用与产品独立编译。测试只监听回环地址，用临时身份、合成短句、独立文本框、专用板和模拟触控出口。

## 中文口语精修盲测

在 Mac 目录运行 `Scripts/blind.sh --demo 演练目录`，再运行 `Scripts/blind.sh --score 演练目录`。离线演练不排名。
真实测试使用经授权、脱敏的中文口语转写 JSON 数组。每项如 `{"text":"嗯，明天去兰州","style":"chat"}`，场景可选 chat、document、code。
建议覆盖方言同音、停顿改口、专名、金额、日期、网址和否定句，同一份原稿交给三个候选各一次。
获准后在本机提供 `DASHSCOPE_WORKSPACE`、`DASHSCOPE_API_KEY`，另设 `VOXRIPPLE_LIVE_REQUESTS` 为样本数的三倍。
`Scripts/blind.sh --live 样本.json 新目录` 会向北京区发送文字，可能计费。切勿将密钥、样本和结果提交到仓库。
三个候选为 `qwen4-35b-a3b`、`deepseek-v4.1-flash-1214` 和 [`qwen4-max`](https://help.aliyun.com/zh/model-studio/qwen4-max)，均关闭思考、流式响应，temperature 为 0.1。
默认仍在本机整理。新配置的云精修默认 DeepSeek V4.1 Flash，高精档 Max，低成本档 35B。保留旧配置选项。实测前核对北京区业务空间、通用密钥、免费额度及用完即停。脚本拒绝套餐专用密钥。
只看评分.json，将 accuracy、fluency、usable 改为 0–5 分。评分完成后执行 `Scripts/blind.sh --score 新目录`。
质量按准确性、流畅度、可用性分别占 50%、25%、25% 计算。失败或零准确性记零且失去夺冠资格，同分不定冠。
综合分为质量均分 × 0.9 + 6/(1+p50/1000) + 4/(1+p95/2000)，延迟取整稿毫秒数。评分工具不会修改应用设置。
固定合成样音另用仓库根目录下的 `bash 验证/北京实测.sh streaming` 或 `realtime`。需另设北京业务空间专属 `QWEN_BASE_URL`、通用密钥和 `VOXRIPPLE_FREE_PROBE=1`。脚本不查询剩余额度，执行会消耗用量。

## 本机签名与升级

日常安装固定使用同一枚本机钥匙串中的有效代码签名身份、应用标识和安装位置。
用 `security find-identity -v -p codesigning` 在本机选择完整证书指纹，
通过环境变量 `SBK_SIGN_IDENTITY` 传给 Scripts/build.sh 或 Scripts/package.sh。
不把私钥、指纹或口令写入仓库。未指定时仅供临时测试，使用 ad hoc 签名。
升级前用 `codesign -dr - 应用路径` 核对旧版指定要求，用 `codesign --verify --strict -R='旧版要求表达式' 新版路径` 实测匹配。
从 ad hoc 首次迁移、证书或指定要求变化时可能需要重新授权。保留旧包，勿清空 TCC。
新包仍须在目标机核实麦克风、辅助功能、输入监控及右 Option。参见 [Apple 代码签名](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac/)。
