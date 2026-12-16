namespace VoiceOS.Setup;

/// <summary>A whisper model the app can download, pinned by size and SHA-256.</summary>
public sealed record ModelInfo(string File, string Name, long Bytes, string Sha256, string Note)
{
    /// <summary>Official whisper.cpp model repository on Hugging Face.</summary>
    public string Url => $"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/{File}";

    public string SizeLabel => Bytes >= 1_000_000_000 ? $"{Bytes / 1e9:0.0} GB" : $"{Bytes / 1e6:0} MB";
}

/// <summary>What the PC offers, as far as choosing a model is concerned.</summary>
public sealed record HardwareInfo(double RamGb, int Threads, string CpuName, string? GpuName, long VramMb);

public sealed record Recommendation(ModelInfo Model, string Reason, bool WantsGpuPack);

/// <summary>
/// The models on offer and which one suits a given PC. Pure, so it is tested
/// without the hardware it reasons about.
/// </summary>
public static class ModelCatalog
{
    // Sizes and hashes from huggingface.co/api/models/ggerganov/whisper.cpp/tree/main (LFS oid = SHA-256), 2026-12-16.
    public static readonly ModelInfo[] Models =
    [
        new("ggml-large-v3-turbo.bin", "Large v3 Turbo", 1_624_555_275,
            "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69", "best accuracy, needs an NVIDIA GPU"),
        new("ggml-large-v3-turbo-q5_0.bin", "Large v3 Turbo (compact)", 574_041_195,
            "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2", "near-best accuracy, half the memory"),
        new("ggml-medium.bin", "Medium", 1_533_763_059,
            "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208", "very good, slower than Turbo"),
        new("ggml-small.bin", "Small", 487_601_967,
            "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b", "good, fine on a fast CPU"),
        new("ggml-base.bin", "Base", 147_951_465,
            "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe", "basic, fast on any PC")
    ];

    public static ModelInfo? Find(string file) => Models.FirstOrDefault(m => m.File == file);

    public static Recommendation Recommend(HardwareInfo pc)
    {
        var gpu = pc.GpuName != null
            ? $"Your {pc.GpuName} has {pc.VramMb / 1024.0:0.#} GB of video memory"
            : null;

        if (gpu != null && pc.VramMb >= 4000)
            return new(Find("ggml-large-v3-turbo.bin")!,
                $"{gpu}: enough for the most accurate model, transcribed in about a second.", true);

        if (gpu != null && pc.VramMb >= 2000)
            return new(Find("ggml-large-v3-turbo-q5_0.bin")!,
                $"{gpu}: the compact Turbo fits and stays close to the best accuracy.", true);

        var cpu = $"No NVIDIA GPU{(gpu != null ? " with enough memory" : "")}, so whisper runs on your CPU ({pc.Threads} threads, {pc.RamGb:0} GB RAM)";

        if (pc.Threads >= 8 && pc.RamGb >= 8)
            return new(Find("ggml-small.bin")!,
                $"{cpu}: Small keeps dictation to a few seconds. Larger models would take much longer.", false);

        return new(Find("ggml-base.bin")!,
            $"{cpu}: Base is the one that stays quick on this machine.", false);
    }
}
