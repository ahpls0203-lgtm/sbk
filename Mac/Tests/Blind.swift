import Foundation

// 每条原稿的展示顺序独立打乱。评分表无模型和时延，单独的揭盲文件不含原文。
@main struct Blind {
    struct Sample:Codable { let text:String; let style:String }
    struct Card:Codable {
        let id:UUID, source:String, answer:String
        var accuracy:Int?, fluency:Int?, usable:Int?
    }
    struct Key:Codable {
        let id:UUID, model:String, ms:Int, failed:Bool, cause:String?
    }
    struct Run:Codable { let live:Bool; let expected:Int; let keys:[Key] }
    static func main() async {
        do { try await execute() }
        catch { fputs("未完成。请核对输入格式、授权、目标目录及评分范围。不会重试请求。\n",stderr); exit(1) }
    }
    static func execute() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let flag = args.first, ["--demo","--live","--score"].contains(flag),
              args.count == (flag == "--live" ? 3 : 2), let path = args.last else {
            print("用法：blind.sh --demo 新目录 | --live 脱敏样本.json 新目录 | --score 已评分目录")
            exit(2)
        }
        let dir = URL(fileURLWithPath:path,isDirectory:true)
        let form = dir.appendingPathComponent("评分.json")
        let key = dir.appendingPathComponent("揭盲.json")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        if flag == "--score" {
            let cards = try decoder.decode([Card].self,from:Data(contentsOf:form))
            let run = try decoder.decode(Run.self,from:Data(contentsOf:key))
            guard cards.count == run.expected, cards.count == run.keys.count, !cards.isEmpty,
                  Set(cards.map(\.id)).count == cards.count else { throw Notice("盲测未完成") }
            var scores = [String:[Int]](), delays = [String:[Int]](), failures = [String:Int]()
            for card in cards {
                guard let entry = run.keys.first(where:{$0.id == card.id}),
                      let a=card.accuracy, let f=card.fluency, let u=card.usable,
                      [a,f,u].allSatisfy({(0...5).contains($0)}) else { throw Notice("评分未完成") }
                let failed = entry.failed || a == 0
                if failed { failures[entry.model,default:0] += 1 }
                scores[entry.model,default:[]].append(failed ? 0 : 10*a+5*f+5*u)
                delays[entry.model,default:[]].append(entry.ms)
            }
            if !run.live { print("离线流程检查，不产生模型名次"); return }
            var totals = [String:Double]()
            for model in PolishModel.candidates {
                let id = model.rawValue
                guard let values = scores[id], let times = delays[id]?.sorted(), values.count*3 == cards.count else { exit(2) }
                let total = values.reduce(0,+)
                let p95 = times[Int(ceil(Double(times.count)*0.95))-1]
                let p50 = times[(times.count-1)/2]
                let quality = Double(total)/Double(values.count)
                // 总分中质量占九成。等待时间按全稿返回计，1 秒和 2 秒分别是中位数和尾延迟的半分点。
                let composite = quality*0.9 + 6/(1+Double(p50)/1000) + 4/(1+Double(p95)/2000)
                print(id,"均分",quality,"失败",failures[id,default:0],"p50/p95 毫秒",p50,p95,"综合",String(format:"%.2f",composite))
                if failures[id,default:0] == 0 && values.allSatisfy({$0>0}) { totals[id]=composite }
            }
            let first = totals.filter{$0.value == totals.values.max()}
            print(first.count == 1 ? "本批优胜 "+first.first!.key : "无唯一优胜")
            return
        }
        let live = flag == "--live"
        let samples = live ? try decoder.decode([Sample].self,from:Data(contentsOf:URL(fileURLWithPath:args[1]))) :
            [Sample(text:"嗯，我们然后然后明天见",style:"chat"), Sample(text:"项目预算不超过3.10万元",style:"document")]
        let env = ProcessInfo.processInfo.environment
        let styles:[String:WritingStyle] = ["chat":.chat,"document":.document,"code":.code]
        guard !samples.isEmpty, samples.allSatisfy({styles[$0.style] != nil && !$0.text.isEmpty && $0.text.utf8.count <= 32768}),
              !FileManager.default.fileExists(atPath:dir.path) else { throw Notice("无效输入") }
        if live {
            guard env["VOXRIPPLE_LIVE_REQUESTS"] == String(samples.count*3),
                  Bailian.valid(env["DASHSCOPE_WORKSPACE"] ?? "") else {
                print("真实调用将向百炼北京发送每条原稿三次，共",samples.count*3,"次，可能计费。未发送。")
                exit(2)
            }
        }
        let secret = live ? try KeyInput.single(env["DASHSCOPE_API_KEY"] ?? "") : "offline"
        if live && secret.hasPrefix("sk-sp-") {
            print("套餐专用凭据不用于通用免费额度测试，未发送请求。")
            exit(2)
        }
        var client = try Bailian(workspace:live ? env["DASHSCOPE_WORKSPACE"]! : "ws-demo",key:secret,hints:[])
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        var cards = [Card](), keys = [Key]()
        var denied=Set<PolishModel>()
        for row in samples {
            client.style = styles[row.style]!
            for model in PolishModel.candidates.shuffled() {
                if denied.contains(model) { continue }
                let id = UUID()
                client.polishModel = model
                let t = ProcessInfo.processInfo.systemUptime
                var result:String?, cause:String?
                do { result = live ? try await client.polish(row.text) : try Refine.local(row.text) }
                catch { cause=String(describing:PolishFailure.classify(error)) }
                let delay = Int((ProcessInfo.processInfo.systemUptime-t)*1000)
                cards.append(Card(id:id,source:row.text,answer:result ?? "〔无可提交正文〕",accuracy:live ? -1:5,
                                  fluency:live ? -1:5,usable:live ? -1:5))
                keys.append(Key(id:id,model:model.rawValue,ms:delay,failed:result == nil,cause:cause))
                try encoder.encode(Run(live:live,expected:samples.count*PolishModel.candidates.count,keys:keys))
                    .write(to:key,options:.atomic)
                try encoder.encode(cards).write(to:form,options:.atomic)
                if live && cause=="access" { denied.insert(model) }
                if live && (cause=="quota" || cause=="limited" ||
                            (keys.count==3 && keys.allSatisfy({ $0.failed && $0.cause != "protection" }))) {
                    throw Notice("调用受限，停止余下请求")
                }
            }
        }
        guard denied.isEmpty else { throw Notice("部分模型无权限，不得把缺失成绩纳入总榜") }
        print(live ? "仅分发评分.json，逐项将 -1 改为 0 至 5 分" : "离线演练完成，未调用模型")
    }
}
