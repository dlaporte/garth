import Foundation

// Mac test for the download-side core (HFClient, GGUFHeader, FitEstimator); needs the network, not the llama framework.
//   swiftc -O Sources/Core/HFClient.swift Sources/Core/GGUFHeader.swift Sources/Core/FitEstimator.swift Sources/Core/ModelRef.swift Sources/Core/ToolCatalog.swift Sources/Core/Calc.swift Sources/Core/PromptRenderer.swift Sources/Core/ChatCore.swift Harness/coretest.swift -o /tmp/coretest
// Usage: coretest [extra-local.gguf ...]
@main enum CoreTest {
    static var failures = 0

    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { failures += 1 }
        print("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : "  [\(detail)]")")
    }
    static func live(_ name: String, _ body: () async throws -> Void) async {
        do { try await body() } catch { check(name, false, "threw \(error)") }
    }

    static func main() async {
        // MARK: calculator and tool-call parsing (no network)
        let sums: [(String, Double)] = [("2,340 + 1", 2341), ("max(3,250)", 250), ("min(5,100)", 5), ("1,000,000 / 4", 250000), ("(1,500 + 500) * 2", 4000)]
        for (e, want) in sums { let got = try? Calc.evaluate(e); check("calc \(e)", got == want, "\(String(describing: got))") }
        check("convert keeps small results", ((try? Calc.convert(value: "1", from: "mm", to: "km")) ?? "").hasSuffix("= 0.000001 km"), (try? Calc.convert(value: "1", from: "mm", to: "km")) ?? "threw")
        let cutCall = "<tool_call>\n<function=create_event>\n<parameter=title>\nLunch\n</parameter>\n<parameter=start>\n2026-11-2"
        check("a cut-off call is shown while streaming", PromptRenderer.parse(raw: cutCall, thinking: false, partial: true).toolCalls.count == 1)
        check("a cut-off call is not returned when finished", PromptRenderer.parse(raw: cutCall, thinking: false).toolCalls.isEmpty)
        check("a closed call is returned", PromptRenderer.parse(raw: cutCall + "7\n</parameter>\n</function>\n</tool_call>", thinking: false).toolCalls.first?.arguments["start"] == "2026-11-27")

        // MARK: parseLink
        let links: [(String, String?, String?, String?)] = [
            ("ggml-org/gemma-3-1b-it-GGUF", "ggml-org/gemma-3-1b-it-GGUF", nil, nil),
            ("ggml-org/gemma-3-1b-it-GGUF:Q4_K_M", "ggml-org/gemma-3-1b-it-GGUF", nil, "Q4_K_M"),
            ("hf.co/ggml-org/gemma-3-1b-it-GGUF", "ggml-org/gemma-3-1b-it-GGUF", nil, nil),
            ("hf.co/ggml-org/gemma-3-1b-it-GGUF:Q8_0", "ggml-org/gemma-3-1b-it-GGUF", nil, "Q8_0"),
            ("https://huggingface.co/ggml-org/gemma-3-1b-it-GGUF", "ggml-org/gemma-3-1b-it-GGUF", nil, nil),
            ("  https://huggingface.co/ggml-org/gemma-3-1b-it-GGUF/ \n", "ggml-org/gemma-3-1b-it-GGUF", nil, nil),
            ("https://huggingface.co/a/b/blob/main/file.gguf", "a/b", "file.gguf", nil),
            ("https://huggingface.co/a/b/resolve/main/sub/dir/file.gguf?download=true", "a/b", "sub/dir/file.gguf", nil),
            ("https://huggingface.co/a/b/resolve/main/my%20file.gguf", "a/b", "my file.gguf", nil),
            ("https://huggingface.co/a/b/tree/main", "a/b", nil, nil),
            ("http://www.huggingface.co/a/b.c-d_e", "a/b.c-d_e", nil, nil),
            ("a/b/sub/file.gguf", "a/b", "sub/file.gguf", nil),
            ("gemma", nil, nil, nil), ("", nil, nil, nil), ("two words/here", nil, nil, nil),
            ("https://example.com/a/b", nil, nil, nil), ("https://huggingface.co/a", nil, nil, nil),
            ("https://huggingface.co/datasets/a/b", nil, nil, nil), ("https://huggingface.co/a/b/blob/main/README.md", nil, nil, nil),
            ("a/b/c", nil, nil, nil), ("a/b:", nil, nil, nil), ("/a/b", nil, nil, nil),
        ]
        for (text, repo, file, quant) in links {
            let p = HFClient.parseLink(text)
            check("parseLink \(text.debugDescription)", p?.repo == repo && p?.file == file && p?.quant == quant, "\(String(describing: p))")
        }
        check("downloadURL", HFClient.downloadURL(repo: "a/b", file: "sub/my file.gguf", revision: nil).absoluteString == "https://huggingface.co/a/b/resolve/main/sub/my%20file.gguf"
              && HFClient.downloadURL(repo: "a/b", file: "f.gguf", revision: "abc").absoluteString == "https://huggingface.co/a/b/resolve/abc/f.gguf")

        // MARK: quantName
        let quants = [("gemma-3-1b-it-Q4_K_M.gguf", "Q4_K_M"), ("Ternary-Bonsai-2.5-27B-PTQ1_0.gguf", "PTQ1_0"),
                      ("Ternary-Bonsai-2.5-27B-PTQ1_0-mtp.gguf", "PTQ1_0"), ("Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf", "Q8_0"),
                      ("Ternary-Bonsai-2.5-27B-mmproj-BF16.gguf", "BF16"), ("mmproj-model-f16.gguf", "F16"), ("gemma-3-4b-it-f16.gguf", "F16"),
                      ("gemma-4-12b-it-UD-Q4_K_XL.gguf", "UD-Q4_K_XL"), ("gemma-4-12b-it-IQ4_NL.gguf", "IQ4_NL"), ("gemma-4-12b-it-UD-IQ3_XXS.gguf", "UD-IQ3_XXS"),
                      ("sub/dir/model.Q6_K.gguf", "Q6_K"), ("gemma-4-12b-it-qat-q4_0.gguf", "Q4_0"), ("Ternary-Bonsai-2.5-27B-Q2_0.gguf", "Q2_0"),
                      ("BF16/gemma-4-26B-A4B-it-BF16-00001-of-00002.gguf", "BF16"), ("gemma-4-E2B-it.gguf", ""), ("Qwen3-27B.gguf", ""), ("mmproj-F32.gguf", "F32")]
        for (name, want) in quants { check("quantName \(name)", HFClient.quantName(name) == want, HFClient.quantName(name)) }
        let bpw = ["PTQ1_0", "Q2_0", "IQ3_XXS", "Q4_K_M", "UD-Q4_K_XL", "Q5_K_M", "Q6_K", "Q8_0", "F16"].map { HFClient.bitsPerWeight($0) ?? -1 }
        check("bitsPerWeight ordering", bpw == bpw.sorted() && bpw[0] > 0 && HFClient.bitsPerWeight("") == nil, "\(bpw)")

        // MARK: live repo
        // This Mac's firewall holds connections from binaries it has not seen; curl is allowed, so fall back to it as
        // the socket layer. Everything above the socket (URLs, ranges, decoding) is still the real code.
        var probe = URLRequest(url: URL(string: HFClient.host + "/api/models?limit=1")!, timeoutInterval: 6)
        probe.setValue("garth/1", forHTTPHeaderField: "User-Agent")
        if (try? await URLSession.shared.data(for: probe)) == nil {
            print("NOTE URLSession cannot reach huggingface.co from this binary; using /usr/bin/curl as the transport")
            HFClient.transport = curl
            GGUFHeader.transport = { req in let (d, s) = try await curl(req); return (s == 206 ? d : Data(), s) }
        } else { print("NOTE using URLSession") }
        await live("repo gemma-3-1b") {
            let r = try await HFClient.repo("ggml-org/gemma-3-1b-it-GGUF")
            let f = r.files.first { $0.name == "gemma-3-1b-it-Q4_K_M.gguf" }
            check("repo gemma-3-1b file size + sha256", f?.size == 806058240 && f?.sha256?.hasPrefix("8ccc5cd1f1b36025") == true, "\(String(describing: f))")
            check("repo gemma-3-1b gguf block", r.architecture == "gemma3" && r.contextLength == 32768 && r.chatTemplate?.isEmpty == false && !r.gated && r.revision?.count == 40,
                  "arch \(r.architecture ?? "-") ctx \(r.contextLength ?? 0) rev \(r.revision ?? "-")")
            check("gguf.total is the parameter count", (900_000_000...1_100_000_000).contains(r.parameterCount ?? 0), "\(r.parameterCount ?? 0)")
        }
        await live("repo Bonsai") {
            let r = try await HFClient.repo("prism-ml/Ternary-Bonsai-2.5-27B-GGUF")
            let c = HFClient.choices(r)
            for x in c { print("     \(x.quant.padding(toLength: 8, withPad: " ", startingAt: 0)) \(x.model.size)  \(x.model.name)  + \(x.mmproj?.name ?? "-")") }
            let p = c.first { $0.model.name == "Ternary-Bonsai-2.5-27B-PTQ1_0.gguf" }
            check("Bonsai choices pair the Q8_0 mmproj", p?.quant == "PTQ1_0" && p?.model.size == 5_993_834_848 && p?.mmproj?.name == "Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf" && p?.mmproj?.size == 629_246_976,
                  "\(c.count) choices, params \(r.parameterCount ?? 0)")
            check("Bonsai choices sorted, no mmproj as model", c.first?.model.name == "Ternary-Bonsai-2.5-27B-PTQ1_0.gguf" && !c.contains { $0.model.name.contains("mmproj") }
                  && c.map(\.model.size) == c.map(\.model.size).sorted())
        }
        await live("repo gemma-3-4b") {
            let c = HFClient.choices(try await HFClient.repo("ggml-org/gemma-3-4b-it-GGUF"))
            check("gemma-3-4b choices", c.map(\.quant) == ["Q4_K_M", "Q8_0", "F16"] && c.allSatisfy { $0.mmproj?.name == "mmproj-model-f16.gguf" }, c.map { "\($0.quant)+\($0.mmproj?.name ?? "-")" }.joined(separator: " "))
        }
        await live("repo unsloth gemma-4-12b") {
            let c = HFClient.choices(try await HFClient.repo("unsloth/gemma-4-12b-it-GGUF"))
            check("unsloth choices skip mtp heads, pair mmproj-F16 (same-quant BF16 for the BF16 model)", !c.isEmpty && !c.contains { $0.model.name.lowercased().contains("mtp") } && c.allSatisfy { $0.mmproj?.name == ($0.quant == "BF16" ? "mmproj-BF16.gguf" : "mmproj-F16.gguf") },
                  "\(c.count) choices, smallest \(c.first?.model.name ?? "-")")
        }
        await live("repo missing") {
            do { _ = try await HFClient.repo("nope-zz/doesnotexist-zz"); check("missing repo throws", false) } catch { check("missing repo throws", true, "\(error)") }
        }

        // MARK: live search
        await live("search gemma") {
            let r = try await HFClient.search("gemma", limit: 10)
            for x in r.prefix(5) { print("     \(x.id)  dl \(x.downloads)  params \(x.parameterCount ?? 0)  ctx \(x.contextLength ?? 0)  files \(x.files.count)") }
            check("search gemma", r.count >= 5 && r.count <= 10 && r.allSatisfy { !$0.files.isEmpty } && r.map(\.downloads) == r.map(\.downloads).sorted(by: >), "\(r.count) repos")
            check("search results carry gguf metadata, not sizes", r.contains { $0.parameterCount != nil && $0.architecture != nil } && r.allSatisfy { $0.files.allSatisfy { $0.size == 0 } })
        }
        await live("search trending") {
            let r = try await HFClient.search("")
            for x in r.prefix(5) { print("     \(x.id)  dl \(x.downloads)  likes \(x.likes)") }
            check("search trending", r.count >= 5, "\(r.count) repos")
        }

        // MARK: headers
        var gemmaRemote: GGUFInfo?
        await live("remote header") {
            let url = HFClient.downloadURL(repo: "ggml-org/gemma-3-1b-it-GGUF", file: "gemma-3-1b-it-Q4_K_M.gguf", revision: nil)
            let t = Date()
            let (info, bytes) = try await GGUFHeader.fetch(remote: url)
            gemmaRemote = info
            check("remote header gemma-3-1b Q4_K_M", info.architecture == "gemma3" && info.blockCount == 26 && info.embeddingLength == 1152 && info.headCount == 4 && info.headCountKV == 1
                  && info.keyLength == 256 && info.contextLength == 32768 && info.fileType == 15 && info.chatTemplate?.isEmpty == false,
                  String(format: "%.1fs, fetched %d bytes (metadata ends at 6,512,946)", Date().timeIntervalSince(t), bytes))
            let small = try await GGUFHeader.read(remote: url, maxBytes: 1 << 20)
            check("remote header capped at 1 MB returns the partial info", small.blockCount == 26 && small.chatTemplate == nil)
        }
        // Run from the repository root. The Bonsai file is checked when it is there; files named on the command line must be.
        var locals = [("model/Ternary-Bonsai-2.5-27B-PTQ1_0.gguf", false)]
        locals += CommandLine.arguments.dropFirst().map { ($0, true) }
        var bonsai: GGUFInfo?
        for (path, required) in locals {
            let name = (path as NSString).lastPathComponent
            guard FileManager.default.fileExists(atPath: path) else { if required { check("local header \(name)", false, "file missing") } else { print("SKIP local header \(name) (not present)") }; continue }
            do {
                let t = Date()
                let i = try GGUFHeader.read(local: URL(fileURLWithPath: path))
                print("     \(name): arch \(i.architecture ?? "-") name \(i.name ?? "-") blocks \(i.blockCount ?? -1) embd \(i.embeddingLength ?? -1) heads \(i.headCount ?? -1)/\(i.headCountKV ?? -1) "
                      + "key/value \(i.keyLength ?? -1)/\(i.valueLength ?? -1) interval \(i.fullAttentionInterval ?? -1) ctx \(i.contextLength ?? -1) ftype \(i.fileType ?? -1) "
                      + "params \(i.parameterCount ?? -1) template \(i.chatTemplate?.count ?? 0) chars")
                check("local header \(name)", i.architecture != nil && i.blockCount != nil && i.contextLength != nil && i.chatTemplate != nil, String(format: "%.0f ms", Date().timeIntervalSince(t) * 1000))
                if name.contains("Bonsai") {
                    bonsai = i
                    check("Bonsai header values", i.architecture == "qwen35" && i.blockCount == 64 && i.embeddingLength == 5120 && i.headCount == 24 && i.headCountKV == 4
                          && i.keyLength == 256 && i.valueLength == 256 && i.fullAttentionInterval == 4 && i.contextLength == 262144 && i.fileType == 143)
                }
                if name == "g.gguf", let r = gemmaRemote { check("remote header equals local header", r == i) }
                // truncation: every cut must come back incomplete, never crash
                let whole = try Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped)
                var ok = true
                for cut in [0, 3, 4, 7, 8, 23, 24, 31, 40, 64, 500, 1000, 1300, 100_000, 3_000_000, 6_000_000] where cut < whole.count {
                    let (part, complete) = GGUFHeader.parse(whole.prefix(cut))
                    if complete || (cut >= 1300 && part.blockCount == nil) { ok = false; print("     cut \(cut): complete=\(complete) blocks=\(String(describing: part.blockCount))") }
                }
                check("truncated prefixes of \(name) parse as incomplete", ok)
            } catch { check("local header \(name)", false, "threw \(error)") }
        }
        var junk = Data("GGUF".utf8); junk.append(contentsOf: [3, 0, 0, 0] + [UInt8](repeating: 0xff, count: 40))
        check("garbage lengths do not crash", GGUFHeader.parse(junk).complete == false && GGUFHeader.parse(Data("nope".utf8)).complete == false)
        // a real-looking start (magic, version 3, 1 tensor, 5 values) that stops after 64 bytes
        let stub = Data("GGUF".utf8) + Data([3, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0]) + Data(count: 40)
        check("a 64-byte header is incomplete", GGUFHeader.parse(stub).complete == false)

        // MARK: recommended sampling
        check("params file is read", ModelSampling(json: ["temperature": 1.0, "top_k": 64, "top_p": 0.95, "repeat_penalty": 1.0, "stop": ["<eos>"]]) == ModelSampling(temperature: 1, topP: 0.95, topK: 64, repeatPenalty: 1))
        check("an empty generation config gives nothing", ModelSampling(json: ["bos_token_id": 1, "eos_token_id": 2]) == nil)
        check("greedy test settings are not advice", ModelSampling(json: ["do_sample": false, "temperature": 0.0]) == nil)
        check("set values override the defaults, the rest stay", ModelSampling(temperature: 0.6, topK: 20).applied(to: SamplingParams()) == { var p = SamplingParams(); p.temperature = 0.6; p.topK = 20; return p }())
        await live("recommended sampling from Hugging Face") {
            if case .found(let s, let from) = await HFClient.recommendedSampling(repo: "unsloth/Qwen3-4B-GGUF") {
                check("the repo's own params file is used", s.temperature == 0.6 && s.topK == 20 && s.topP == 0.95 && from == "unsloth/Qwen3-4B-GGUF", "\(s) from \(from)")
            } else { check("the repo's own params file is used", false, "nothing found") }
            if case .found(let s, let from) = await HFClient.recommendedSampling(repo: "bartowski/Qwen_Qwen3-4B-GGUF") {
                check("otherwise the original model's generation config", s.temperature == 0.6 && from == "Qwen/Qwen3-4B", "\(s) from \(from)")
            } else { check("otherwise the original model's generation config", false, "nothing found") }
            if case .found(let s, let from) = await HFClient.recommendedSampling(repo: "ggml-org/gemma-3-4b-it-GGUF") {
                check("a gated original falls back to another conversion's params", s.temperature == 1.0 && s.topK == 64 && from == "unsloth/gemma-3-4b-it-GGUF", "\(s) from \(from)")
            } else { check("a gated original falls back to another conversion's params", false, "nothing found") }
        }

        // MARK: fit
        let budget = DeviceBudget(gpuBytes: 8 << 30)
        let model: Int64 = 5_993_834_848, params: Int64 = 26_895_998_464
        func show(_ name: String, _ e: FitEstimate, _ want: [FitLevel]) {
            check("fit \(name) → \(want.map(\.rawValue).joined(separator: "/"))", want.contains(e.level),
                  String(format: "%@: total %.3f GB = %.1f%% of budget, cache %.3f GB, %.1f tok/s", e.level.rawValue, Double(e.totalBytes) / 1e9, 100 * Double(e.totalBytes) / Double(budget.gpuBytes), Double(e.cacheBytes) / 1e9, e.tokensPerSecond))
        }
        if bonsai == nil { check("Bonsai header available for the fit fixtures", false) }
        for (label, info) in [("header", bonsai), ("no header", nil)] {
            show("27B + mmproj @16384 compact (\(label))", FitEstimator.estimate(modelBytes: model, mmprojBytes: 629_000_000, context: 16384, info: info, parameterCount: params, budget: budget), [.tight])
            show("27B @4096 (\(label))", FitEstimator.estimate(modelBytes: model, mmprojBytes: 0, context: 4096, info: info, parameterCount: params, budget: budget), [.tight, .runsWell])
            show("27B @65536 full precision (\(label))", FitEstimator.estimate(modelBytes: model, mmprojBytes: 0, context: 65536, info: info, parameterCount: params, budget: budget, compact: false), [.wontFit])
        }
        show("0.8 GB model @8192", FitEstimator.estimate(modelBytes: 800_000_000, mmprojBytes: 0, context: 8192, info: nil, parameterCount: nil, budget: budget), [.runsWell])
        show("0.8 GB gemma-3-1b @8192 (remote header)", FitEstimator.estimate(modelBytes: 806_058_240, mmprojBytes: 0, context: 8192, info: gemmaRemote, parameterCount: nil, budget: budget), [.runsWell])
        show("12 GB model @4096", FitEstimator.estimate(modelBytes: 12_000_000_000, mmprojBytes: 0, context: 4096, info: nil, parameterCount: nil, budget: budget), [.wontFit])
        let e = FitEstimator.estimate(modelBytes: model, mmprojBytes: 0, context: 4096, info: bonsai, parameterCount: nil, budget: budget)
        check("speed 11 tok/s at 6.0 GB", abs(e.tokensPerSecond - 11) < 0.1, String(format: "%.2f", e.tokensPerSecond))
        check("kv formula: 16 attention layers × 4 heads × (256+256) × f16", FitEstimator.kvBytes(context: 16384, info: bonsai, parameterCount: nil, compact: false) == 2 * 16 * 16384 * 4 * 256 * 2 || bonsai == nil)
        check("FitLevel order", FitLevel.runsWell < .tight && FitLevel.tight < .wontFit && [FitLevel.wontFit, .runsWell, .tight].sorted() == [.runsWell, .tight, .wontFit])
        let best27 = FitEstimator.bestContext(modelBytes: model, mmprojBytes: 629_000_000, trainedContext: 262144, info: bonsai, parameterCount: params, budget: budget)
        let best12 = FitEstimator.bestContext(modelBytes: 12_000_000_000, mmprojBytes: 0, trainedContext: nil, info: nil, parameterCount: nil, budget: budget)
        let bestSmall = FitEstimator.bestContext(modelBytes: 800_000_000, mmprojBytes: 0, trainedContext: 8192, info: nil, parameterCount: nil, budget: budget)
        check("bestContext", best27 == 16384 && best12 == 4096 && bestSmall == 8192, "27B \(best27), 12 GB \(best12), small trained-8k \(bestSmall)")

        // Other iPhones, simulated: the same estimate with a smaller graphics budget. Not a test on those phones.
        for gb in [4, 6, 8] {
            let b = DeviceBudget(gpuBytes: Int64(gb) << 30)
            let row = [("0.8 GB", 800_000_000, 0), ("2.5 GB", 2_500_000_000, 0), ("5.0 GB", 5_000_000_000, 0), ("6.0 + 0.6 GB", Int(model), 629_000_000)].map { name, bytes, proj -> String in
                let c = FitEstimator.bestContext(modelBytes: Int64(bytes), mmprojBytes: Int64(proj), trainedContext: 131072, info: nil, parameterCount: nil, budget: b, compact: false)
                let e = FitEstimator.estimate(modelBytes: Int64(bytes), mmprojBytes: Int64(proj), context: c, info: nil, parameterCount: nil, budget: b, compact: false)
                return "\(name): \(e.level.rawValue) at \(c / 1024)K (\(Int(Double(e.totalBytes) / Double(b.gpuBytes) * 100))%)"
            }.joined(separator: " | ")
            print("simulated \(gb) GB graphics budget -> \(row)")
        }
        let small = DeviceBudget(gpuBytes: 4 << 30)
        check("a 6.6 GB model is refused on a 4 GB budget", FitEstimator.estimate(modelBytes: model, mmprojBytes: 629_000_000, context: 4096, info: nil, parameterCount: nil, budget: small).level == .wontFit)
        check("a 0.8 GB model runs well on a 4 GB budget", FitEstimator.estimate(modelBytes: 800_000_000, mmprojBytes: 0, context: 4096, info: nil, parameterCount: nil, budget: small).level == .runsWell)

        // a models.json written before per-model options existed must still load
        let old = #"{"id":"g.gguf","kind":"gguf","name":"Gemma 3 4B","file":"g.gguf","bytes":2489757856,"mmprojBytes":0,"quant":"Q4_K_M","format":"template","supportsTools":true,"supportsThinking":false,"parameterCount":3880263168}"#
        let dec = try? JSONDecoder().decode(ModelRef.self, from: Data(old.utf8))
        check("old model record decodes", dec != nil && dec?.fewerTools == nil && dec?.context == nil)
        check("small model defaults to the short tool list", dec?.usesFewerTools == true)
        var bon = ModelRef(id: "b", name: "Bonsai", bytes: 5_993_834_848, format: .bonsai); bon.fewerTools = true
        check("bonsai keeps the full tool list", !bon.usesFewerTools)
        check("large model keeps the full list", !ModelRef(id: "x", name: "x", bytes: 9_000_000_000, parameterCount: 27_000_000_000).usesFewerTools)
        let gone = #"{"models":["# + old.replacingOccurrences(of: #""kind":"gguf""#, with: #""kind":"appleCloud""#).replacingOccurrences(of: "g.gguf", with: "apple-cloud") + "," + old + #"],"active":"g.gguf"}"#
        struct Entry: Decodable { let value: ModelRef?; init(from d: Decoder) { value = try? ModelRef(from: d) } }
        struct File: Decodable { let models: [Entry] }
        check("a removed model kind is skipped, the rest kept", (try? JSONDecoder().decode(File.self, from: Data(gone.utf8)))?.models.compactMap(\.value).map(\.id) == ["g.gguf"])
        check("bonsai toggles are untouched", ModelRef(id: "b", name: "b", format: .bonsai).toggles(ToolToggles()) == ToolToggles())
        let full = ToolCatalog.specs(ToolToggles()).count, short = ToolCatalog.specs(ToolToggles().reduced).count
        check("short list is shorter and keeps calculate", short < full && ToolCatalog.specs(ToolToggles().reduced).contains { $0.name == "calculate" }, "\(short) of \(full)")

        // MARK: turns handed to a chat template (no network). Strict templates such as Gemma's refuse turns that do not alternate.
        func u(_ t: String) -> [String: Any] { ["role": "user", "content": t] }
        func a(_ t: String) -> [String: Any] { ["role": "assistant", "content": t] }
        func shape(_ m: [[String: Any]]) -> String { PromptRenderer.alternating(m).map { "\(($0["role"] as? String ?? "?").prefix(1)):\($0["content"] as? String ?? "")" }.joined(separator: "|") }
        let sys: [String: Any] = ["role": "system", "content": "S"]
        check("alternating turns are untouched", shape([sys, u("1"), a("2"), u("3")]) == "s:S|u:1|a:2|u:3")
        check("two user turns in a row become one", shape([sys, u("1"), u("2")]) == "s:S|u:1\n\n2", shape([sys, u("1"), u("2")]))
        check("two replies in a row become one", shape([u("1"), a("2"), a("3"), u("4")]) == "u:1|a:2\n\n3|u:4")
        check("a reply before any user turn is dropped", shape([sys, a("0"), u("1")]) == "s:S|u:1")
        let call: [String: Any] = ["role": "assistant", "content": "", "tool_calls": [["id": "c"]]]
        let result: [String: Any] = ["role": "tool", "content": "r"]
        check("tool calls and results keep their turns", shape([u("1"), call, result, a("2")]) == "u:1|a:|t:r|a:2", shape([u("1"), call, result, a("2")]))
        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}

func curl(_ req: URLRequest) async throws -> (Data, Int) {
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("coretest-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: out) }
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    p.arguments = ["-s", "-L", "-g", "--max-time", "120", "-o", out.path, "-w", "%{http_code}"]
        + (req.allHTTPHeaderFields ?? [:]).flatMap { ["-H", "\($0.key): \($0.value)"] } + [req.url!.absoluteString]
    p.standardOutput = pipe
    try p.run()
    let code = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    return ((try? Data(contentsOf: out)) ?? Data(), Int(code) ?? 0)
}
