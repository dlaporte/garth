import Foundation

/// What Garth knows about models before they are loaded: which designs its engine can run, and which exact files
/// have been tested in the app (Tools/verify, on an iPhone).
enum ModelCatalog {
    /// The architectures of the bundled engine, from src/llama-arch.cpp of the tag in Runtime/build.sh
    /// (prism-b12178-03ec600). Regenerate this list whenever that tag changes.
    static let architectures: Set<String> = [
        "clip", "llama", "llama4", "deci", "falcon", "grok", "gpt2", "gptj", "gptneox", "mpt", "baichuan", "starcoder", "refact", "bert", "modern-bert",
        "nomic-bert", "nomic-bert-moe", "neo-bert", "jina-bert-v2", "jina-bert-v3", "eurobert", "bloom", "stablelm", "qwen", "qwen2", "qwen2moe", "qwen2vl",
        "sensenova_u1", "qwen3", "flint", "qwen3moe", "qwen3next", "qwen3vl", "qwen3vlmoe", "qwen35", "qwen35moe", "dspark", "clef", "vllm-decision2",
        "qwen4exp", "phi2", "phi3", "phimoe", "plamo", "plamo2", "plamo3", "codeshell", "orion", "internlm2", "minicpm", "minicpm3", "gemma", "gemma2",
        "gemma3", "gemma3n", "gemma4", "gemma4-assistant", "gemma-embedding", "gemma-embedding2", "starcoder2", "mamba", "mamba2", "maple", "jamba",
        "falcon-h1", "xverse", "command-r", "cohere2", "cohere2moe", "dbrx", "olmo", "olmo2", "olmoe", "muse-glimmer", "muse-spark", "openelm", "arctic",
        "deepseek", "deepseek2", "deepseek2-ocr", "deepseek32", "deepseek4", "deepseek41", "chatglm", "glm4", "glm4moe", "glm-dsa", "bitnet", "t5",
        "t5encoder", "jais", "jais2", "nemotron", "nemotron_h", "nemotron_h_moe", "exaone", "exaone4", "exaone-moe", "rwkv6", "rwkv6qwen2", "rwkv7", "arwkv7",
        "granite", "granitemoe", "granitehybrid", "graniteswitch", "granite_swa", "chameleon", "wavtokenizer-dec", "plm", "bailingmoe", "bailingmoe2",
        "bailingmoe3", "dots1", "dots3note", "arcee", "afmoe", "laguna", "ernie4_5", "ernie4_5-moe", "hunyuan-moe", "hunyuan-dense", "hunyuan_vl", "hy_v3",
        "hy_v4", "smollm3", "gpt-oss", "lfm2", "lfm2moe", "dream", "smallthinker", "llada", "llada-moe", "seed_oss", "grovemoe", "apertus", "minimax-01",
        "hrm_text", "minimax-m2", "minimax-m3", "cogvlm", "rnd1", "pangu-embedded", "mistral3", "eagle3", "dflash", "mistral4", "paddleocr", "mimo2",
        "step35", "spark2_5", "llama-embed", "maincoder", "maion-coder", "kimi-linear", "kimi-k3", "glm5-next", "talkie", "mellum", "nanbeige", "qwen3tts",
        "pockettts", "k2-horizon", "beam", "kolibri1"
    ]

    /// False only when the file names a design this engine does not have. A file that names none is not judged.
    static func canRun(architecture: String?) -> Bool {
        guard let a = architecture?.lowercased(), !a.isEmpty else { return true }
        return architectures.contains(a) && !helpers.contains(a)
    }
    /// Designs the engine loads only alongside another model (drafters for speculative decoding). They cannot chat on their own.
    private static let helpers: Set<String> = ["dflash"]

    /// One tested file. The checksum is part of the identity: publishers replace files under the same name.
    struct Verified: Equatable {
        let repo: String, file: String, sha256: String
        let tools: Bool         // made correct tool calls in the test; false = tested as chat only
        let vision: Bool        // read the test picture correctly with its vision file
    }

    /// Each loaded, answered a plain question and, where marked, used the calculator and unit converter and read a picture.
    static let verified: [Verified] = [
        Verified(repo: "LiquidAI/LFM2-1.2B-GGUF", file: "LFM2-1.2B-Q4_K_M.gguf", sha256: "55175400e3f509a9616227afeffd58d87e80b9f628a5d3d54ada884d85221fed", tools: false, vision: false),
        Verified(repo: "unsloth/gemma-3-1b-it-GGUF", file: "gemma-3-1b-it-Q4_K_M.gguf", sha256: "8270790f3ab69fdfe860b7b64008d9a19986d8df7e407bb018184caa08798ebd", tools: false, vision: false),
        Verified(repo: "prism-ml/Ternary-Bonsai-2-4B-gguf", file: "Ternary-Bonsai-2-4B-PTQ1_0.gguf", sha256: "56711263ec9a9ffeaa74a3a0e58dece8127cf9268404746c721113ca76994d60", tools: true, vision: true),
        Verified(repo: "unsloth/Qwen3-1.7B-GGUF", file: "Qwen3-1.7B-Q4_K_M.gguf", sha256: "b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897", tools: true, vision: false),
        Verified(repo: "unsloth/SmolLM3-3B-GGUF", file: "SmolLM3-3B-Q4_K_M.gguf", sha256: "4de907d2d388a5508fb7cb443a06effe14cce3518b0a78d3bdd9e74d9edce989", tools: false, vision: false),
        Verified(repo: "prism-ml/Ternary-Bonsai-2-9B-gguf", file: "Ternary-Bonsai-2-9B-PTQ1_0.gguf", sha256: "3561df7ac7d26a71ffa991ac2db740b10841c3a350aa2676ccd3ff5d428b4e8b", tools: true, vision: true),
        Verified(repo: "LiquidAI/LFM2-2.6B-GGUF", file: "LFM2-2.6B-Q4_K_M.gguf", sha256: "384bc877b6c37064982f96885bef69e4475919f5969218ed4e3b9399ae0340df", tools: false, vision: false),
        Verified(repo: "unsloth/Llama-3.2-3B-Instruct-GGUF", file: "Llama-3.2-3B-Instruct-Q4_K_M.gguf", sha256: "6c99cc00ae910f6a532a80022cb4bc1939094527a089c29294b841c0bd87f74d", tools: false, vision: false),
        Verified(repo: "unsloth/Ministral-3-3B-Instruct-2512-GGUF", file: "Ministral-3-3B-Instruct-2512-Q4_K_M.gguf", sha256: "fd46fc371ff0509bfa8657ac956b7de8534d7d9baaa4947975c0648c3aa397f4", tools: true, vision: true),
        Verified(repo: "unsloth/Phi-4-mini-instruct-GGUF", file: "Phi-4-mini-instruct-Q4_K_M.gguf", sha256: "88c00229914083cd112853aab84ed51b87bdf6b9ce42f532d8c85c7c63b1730a", tools: false, vision: false),
        Verified(repo: "unsloth/Qwen3-4B-Instruct-2507-GGUF", file: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf", sha256: "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597", tools: true, vision: false),
        Verified(repo: "unsloth/Qwen3-VL-4B-Instruct-GGUF", file: "Qwen3-VL-4B-Instruct-Q4_K_M.gguf", sha256: "d4dcd426bfba75752a312b266b80fec8136fbaca13c62d93b7ac41fa67f0492b", tools: true, vision: true),
        Verified(repo: "unsloth/granite-4.0-h-tiny-GGUF", file: "granite-4.0-h-tiny-Q4_K_M.gguf", sha256: "d9baffe0c4c061e699ddeb8a51271f1e1bab29579a27ad3f213bf621a30b24ee", tools: true, vision: false),
        Verified(repo: "unsloth/gemma-3n-E4B-it-GGUF", file: "gemma-3n-E4B-it-Q4_K_M.gguf", sha256: "43b489bb77a81bda85180e7c490d40ad7f1d5c2ce654c9b05e15e104bd3c777e", tools: false, vision: false),
        Verified(repo: "unsloth/Qwen3-8B-GGUF", file: "Qwen3-8B-Q4_K_M.gguf", sha256: "120307ba529eb2439d6c430d94104dabd578497bc7bfe7e322b5d9933b449bd4", tools: true, vision: false),
        Verified(repo: "unsloth/NVIDIA-Nemotron-3.5-Bolt-E4B-GGUF", file: "NVIDIA-Nemotron-3.5-Bolt-E4B-UD-Q4_K_XL.gguf", sha256: "84ff34f5834b929043f5ae74799e8d562d4056998f6a5923ceb44831e8ad84d6", tools: true, vision: true),
        Verified(repo: "prism-ml/Ternary-Bonsai-2.5-27B-GGUF", file: "Ternary-Bonsai-2.5-27B-PTQ1_0.gguf", sha256: "929560ec9d37cf3cadd4b00cc87b51c570082a628dd830b4692dc0b2ed18dbbe", tools: true, vision: true),
        // the ggml-org copy is the one that was tested; Unsloth's file of the same name was not
        Verified(repo: "ggml-org/gemma-3-4b-it-GGUF", file: "gemma-3-4b-it-Q4_K_M.gguf", sha256: "882e8d2db44dc554fb0ea5077cb7e4bc49e7342a1f0da57901c0802ea21a0863", tools: false, vision: true),
    ]

    /// The tested entry for a file, or nil. `file` may carry a folder; a known checksum has to match.
    static func verified(repo: String?, file: String, sha256: String?) -> Verified? {
        guard let repo = repo?.lowercased() else { return nil }
        let name = (file as NSString).lastPathComponent
        return verified.first { $0.repo.lowercased() == repo && $0.file == name && (sha256 == nil || sha256?.lowercased() == $0.sha256) }
    }

    static func isVerified(repo: String) -> Bool { verified.contains { $0.repo.lowercased() == repo.lowercased() } }
}
