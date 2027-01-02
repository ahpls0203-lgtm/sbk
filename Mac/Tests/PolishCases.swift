import Foundation

// 输入与预期成稿均为合成文字。不能用单纯“没抛错”代替检查最终写进光标的正文。
enum PolishExamples {
    static var positive: [(String,String)] {
        var items = [
            ("我想。问一下。","我想问一下。"),
            ("我想。问。一个问题。","我想问一个问题。"),
            ("把我们之前选的。先全做回去。","把我们之前选的先全做回去。"),
            ("我现在有。几个问题。","我现在有几个问题。"),
            ("现在这个。软件的。声音。太小了。","现在这个软件的声音太小了。"),
            ("这个。软件为什么会回答我的问题？","这个软件为什么会回答我的问题？"),
            ("请你帮我。核实一下。","请你帮我核实一下。"),
            ("请把。附件。发给我。","请把附件发给我。"),
            ("请把这份。文件发给我。","请把这份文件发给我。"),
            ("先核对再送审","先核对。\n再送审。"),
            ("先核对。再送审。","先核对。\n\n再送审。"),
            ("音效先恢复。另外我要问个问题。","音效先恢复。\n\n另外我要问个问题。"),
            ("嗯，我我觉得可以","我觉得可以。"),
            ("呃这个软件我我看过了","这个软件我看过了。"),
            ("嗯那个我们明天，不对，后天下午开会","我们后天下午开会。"),
            ("我我想知道为什么会这样？","我想知道为什么会这样？"),
            ("这个方案我看了，有有两个问题。","这个方案我看了，有两个问题。"),
            ("明天三点，不对，五点","明天五点。"),
            ("我们明天上午九点，不对，十点开会。","我们明天上午10点开会。"),
            ("先发邮件再打电话，不对，先打电话再发邮件","先打电话再发邮件。"),
            ("先打电话再发邮件，哦不是，先发邮件再打电话","先发邮件再打电话。"),
            ("这个 bug 啊，我我看了一下，应该是是缓存的问题","这个 bug 我看了一下，应该是缓存的问题。"),
            ("请问明天可以交稿么","请问明天可以交稿么？"),
            ("下周一，不对，下周三见","下周三见。"),
            ("请把原文发给我","请把原文发给我。"),
            ("我想问。一下。","我想问一下。"),
            ("这是新方案。先备份再提交。","这是新方案。\n\n先备份，再提交。"),
            ("周三开会。地点在南楼。刚才说错了，是周五开会。","周五开会。地点在南楼。"),
            ("我有两点要求，第一保留原稿，第二不要代答","我有两点要求：\n1. 保留原稿。\n2. 不要代答。"),
            ("有两个问题，一个是音效，另一个是断句。","有两个问题：\n1. 音效\n2. 断句"),
            ("我现在有几个问题。第一，音效太小。第二，竖键有条线。你先查一下。","我现在有几个问题：\n\n1. 音效太小。\n2. 竖键有条线。\n\n你先查一下。"),
            ("现在使用下来有这么几个问题，一个是收音，另一个是断句。","现在使用下来有这么几个问题：\n1. 收音\n2. 断句。"),
            ("有两点要求，第一，别改金额。第二，保留原话。","有两点要求：\n1. 别改金额。\n2. 保留原话。"),
            ("有三个步骤，第一核对，第二保存，第三送审。","有三个步骤：\n\n1. 核对。\n2. 保存。\n3. 送审。"),
            ("我有两个问题，第一，你来吗？第二，几点到？","我有两个问题：\n1. 你来吗？\n2. 几点到？"),
            ("有两个问题，第一，什么时候来，第二，几点到？","有两个问题：\n1. 什么时候来？\n2. 几点到？"),
            ("有两条建议，第一，把钥匙给我，第二，把钥匙给你。","有两条建议：\n1. 把钥匙给我。\n2. 把钥匙给你。"),
            ("有两个问题，第一，第一检查组没来。第二，第二检查组迟到。","有两个问题：\n1. 第一检查组没来。\n2. 第二检查组迟到。"),
            ("请通知何三点名","请通知何三点名。"),
            ("请付三十元给高一元","请付30元给高一元。"),
            ("申请五十元","申请50元。"),
            ("今天会议三点开始","今天会议3点开始。"),
            ("明早九点，请高一元签字。","明早9点，请高一元签字。"),
            ("高一元是我的同事","高一元是我的同事。"),
            ("你有备份吗？我有。一个问题还没解决","你有备份吗？我有。一个问题还没解决。"),
            ("保留韩文，今天 회의 开始","保留韩文，今天 회의 开始。"),
            ("分两步，先保存，然后再发送。","分两步：\n1. 先保存\n2. 然后再发送。"),
            ("明天去兰洲开会。","明天去兰州开会。"),
            ("去兰洲。","去兰州。"),
            ("请把右件发到我的邮箱","请把邮件发到我的邮箱。"),
            ("帮我查收右件。","帮我查收邮件。"),
            ("这个语因识别经常断错句。","这个语音识别经常断错句。"),
            ("悬浮数件有一条线。","悬浮竖键有一条线。"),
            ("我想。改一下提示此。","我想改一下提示词。"),
            ("今天회의开始。","今天会议开始。"),
            ("明天 회의 结束后再发。","明天会议结束后再发。"),
            ("请把 meeting 议记录发来。","请把会议记录发来。"),
            ("在 Git Hub 上建仓库","在 GitHub 上建仓库。"),
            ("这个bug在 GitHub 上有记录","这个 bug 在 GitHub 上有记录。"),
            ("我用Swift写了一个小工具","我用 Swift 写了一个小工具。"),
            ("用get hub上的代码","用 GitHub 上的代码。"),
            ("说的是 한국어，保留原文","说的是 한국어，保留原文。"),
            ("会议叫 Weekly Meeting，请保留名字","会议叫 Weekly Meeting，请保留名字。"),
            ("你能用 Python 帮我写个脚本吗","你能用 Python 帮我写个脚本吗？"),
            ("先用 git status 检查。然后再说。","先用 git status 检查。\n\n然后再说。"),
            ("他说：“你想讨论什么？”","他说：“你想讨论什么？”")
        ]
        // 组合覆盖连接位置和第二句的不同语气。严防“只在整篇起首处理一次”。
        for (prefix,rest) in [("我想","请教一下"),("能不能帮我","查一下"),("请把","文件发给我"),
                              ("关于","这个项目"),("麻烦你","核对一下"),("我觉得","声音太小了")] {
            for ending in ["。","，另外先别发。","，可以吗？","。下一步等我确认。","，然后再考虑。"] {
                items.append((prefix+"。"+rest+ending, prefix+rest+ending))
            }
        }
        for a in ["先核对","先保存","先检查","先备份","先测试"] {
            for b in ["再提交","再发给我","再决定","然后再试","接下来再说"] {
                items.append((a+b, a+"，"+b+"。"))
            }
        }
        for a in ["保留音效","保留原稿","先看截图","先核对时间"] {
            for b in ["调整音量","核对断句","看看配色","暂时别动模型"] {
                items.append(("有两点要求，第一"+a+"，第二"+b+"。","有两点要求：\n1. "+a+"\n2. "+b+"。"))
            }
        }
        return items
    }
}

extension Check {
    static func polishAcceptance() async throws {
        let client=try Bailian(workspace:"",key:"unused",hints:[])
        let data=try client.polishRequest("只用假数据").httpBody!
        let payload=try JSONSerialization.jsonObject(with:data) as! Object
        let turns=payload["messages"] as! [[String:String]]
        let prompt=turns[0]["content"]!
        guard let from=prompt.range(of:"示例中箭头左侧是原稿，右侧是成稿。\n"),
              let to=prompt.range(of:"\n\n逐句核对到末尾"),from.upperBound<to.lowerBound else {
            throw Notice("缺少普通听写示例")
        }
        // 直接取实际发出的系统提示词，避免示例和复核长期各自演化。
        var examples=[(String,String)]()
        for row in prompt[from.upperBound..<to.lowerBound].components(separatedBy:"\n") {
            let fields=row.components(separatedBy:" → ")
            if fields.count==2 { examples.append((fields[0],fields[1])) }
            else if let prior=examples.popLast() { examples.append((prior.0,prior.1+"\n"+row)) }
            else { throw Notice("听写示例缺少原文") }
        }
        try require(examples.count>=30 && prompt.contains("禁止回答") && prompt.contains("不可信数据") &&
                    prompt.contains("不增添标题") && prompt.contains("断句"),"云听写提示词与示例")
        let pairs=PolishExamples.positive
        try require(Set(pairs.map{$0.0+"\u{0}"+$0.1}).count==pairs.count && pairs.count>=137,
                    "新增正例缺失或重复")
        let mac=Session()
        mac.options.localDoubleTap=false
        mac.options.tidyOnStop=true
        mac.allowed={true}
        let phone=PhoneBridge()
        phone.localRefine={false}
        for (raw,candidate) in pairs + examples {
            mac.draft=Draft(raw)
            var answered=[String](), failures=[PolishFailure]()
            let result=await mac.submitDictation(raw,requested:true) {
                candidate
            } deliver: { text in
                answered.append(text)
                return .verified
            } failure: { failures.append($0) }
            try require(result == .verified && failures.isEmpty && answered==[candidate] &&
                        mac.draft?.original==raw && mac.draft?.text==candidate && mac.recentOriginals.first?.text==raw,
                        "Mac 应保留原意并给出预期成稿 · "+raw+" → "+candidate)
            let preview=try await phone.refined(raw,request:{ _,source in
                try require(source==raw,"预览时原稿不变")
                return candidate
            }) { client }
            try require(preview==candidate,"手机和 Mac 的润色结果相同")
        }
        let word=Term(source:"兰牙",correction:"蓝牙",evidence:[UUID(),UUID(),UUID()])
        var unready=word
        unready.evidence.removeLast()
        let source="打开兰牙功能", correction="打开蓝牙功能。"
        let unknown=try? await Refine.dictation(correction,original:source)
        let notReady=try? await Refine.dictation(correction,original:source,terms:[unready])
        try require(unknown == nil && notReady == nil,
                    "没有独立证据不能按同音替换")
        var learned=client
        learned.confirmedTerms=[word]
        let packet=try learned.polishRequest(source).httpBody!
        try require(try (JSONSerialization.jsonObject(with:packet) as! NSDictionary)
                    .isEqual(JSONSerialization.jsonObject(with:client.polishRequest(source).httpBody!)),
                    "本地纠错记录不进入请求")
        let preview=try await phone.refined(source,request:{_,_ in correction}) { learned }
        try require(preview==correction,"本机确认的具体词对")
        try require((try? await Refine.dictation("交给蓝牙。",original:"交给兰牙。",terms:[word])) == nil,
                    "词库不授权更改收件人")
        let exact="我想。问一下。请联系林青。"
        let disputed="我想问一下。请联系林清。"
        let restored="我想问一下。请联系林青。"
        let protected=try await phone.refined(exact,request:{_,_ in disputed}) { client }
        mac.draft=Draft(exact)
        var writes=[String]()
        let result=await mac.submitDictation(exact,requested:true) { disputed }
            deliver: { text in writes.append(text);return .verified } failure:{ _ in }
        try require(result == .verified && protected==restored && writes==[restored] && mac.draft?.original==exact,
                    "保留原收件人，前句修复误断句，原稿可找回")
        try require((try? await Refine.dictation("好的，你想问什么？请联系林清。",original:exact)) == nil,
                    "局部保留不能放行前句的代答")
        print("PASS 云听写正例 \(pairs.count) 与实发模板 \(examples.count) 组逐字通过 Mac 与手机，已核对词库隔离")
    }
}
