// Fills the gray hole in a picture with what could be behind it: FLUX.2 klein 4B, run by MLX on this Mac.
// A program of its own, so that stopping it frees all its memory at once. It opens no network connection.
//
//   safelight-fill MODELS WORDS [NOISE]
//
// MODELS: folder with transformer.safetensors and vae.safetensors. WORDS: what the model is asked, already
// put through its text model (512 by 7680 half floats; words.py makes them). NOISE: what to start from instead of the
// seed, to compare with other programs.
// On stdin, for each picture: "SLF1", width, height, seed (32 bits each), then RGB bytes. On stdout:
// what it is, two numbers, a length (32 bits each), then that many bytes. It ends when stdin closes.
import Flux2Core
import Foundation
import MLX
import MLXNN

enum Say: UInt32 { case ready = 1, step, picture, problem }

let out = dup(1)
dup2(2, 1)  // the libraries print; keep that out of the answers

func write(_ data: Data) {
    data.withUnsafeBytes { p in
        var at = 0
        while at < p.count {
            let n = Foundation.write(out, p.baseAddress! + at, p.count - at)
            if n <= 0 { exit(0) }  // nobody is listening
            at += n
        }
    }
}

func say(_ what: Say, _ a: Int = 0, _ b: Int = 0, _ body: Data = Data()) {
    var head = Data()
    for v in [what.rawValue, UInt32(a), UInt32(b), UInt32(body.count)] { withUnsafeBytes(of: v.littleEndian) { head.append(contentsOf: $0) } }
    write(head + body)
}

func read(_ count: Int) -> Data? {
    var got = Data(count: count)
    var at = 0
    while at < count {
        let n = got.withUnsafeMutableBytes { Foundation.read(0, $0.baseAddress! + at, count - at) }
        if n <= 0 { return nil }
        at += n
    }
    return got
}

func fail(_ why: String) -> Never {
    say(.problem, 0, 0, Data(why.utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count >= 3 else { fail("usage: safelight-fill MODELS WORDS [NOISE]") }
let models = URL(fileURLWithPath: args[1])
let kind = DType.bfloat16
let talk = getenv("SAFELIGHT_FILL_TALK") != nil

/// The package computes step numbers and positions in 32 bits, and one 32 bit number turns all that follows
/// into 32 bits, twice as slow and large. These are the layers right after.
final class Narrow: Linear {
    override func callAsFunction(_ x: MLXArray) -> MLXArray { super.callAsFunction(x.asType(kind)) }
}

func load() throws -> (Flux2Transformer2DModel, AutoencoderKLFlux2, MLXArray) {
    let words = try Data(contentsOf: URL(fileURLWithPath: args[2]))
    guard words.count == 512 * 7680 * 2 else { fail("the words file is damaged") }
    let net = Flux2Transformer2DModel(config: .klein4B, memoryOptimization: .light)
    var weights = try Flux2WeightLoader.loadWeights(from: models.appendingPathComponent("transformer.safetensors"))
    try Flux2WeightLoader.applyTransformerWeights(&weights, to: net)
    weights.removeAll()
    net.update(parameters: net.mapParameters { $0.asType(kind) })  // the package makes them float16
    let narrow = net.leafModules().flattened().compactMap { name, layer -> (String, Module)? in
        guard let l = layer as? Linear, name == "timeGuidanceEmbed.timestepEmbedder.linear1" || name.hasSuffix(".attn.toOut") || name.hasSuffix(".toAddOut") else { return nil }
        return (name, Narrow(weight: l.weight, bias: l.bias))
    }
    net.update(modules: ModuleChildren.unflattened(narrow))
    // No visible difference to 16 bits, for half the memory.
    quantize(model: net, groupSize: 64, bits: 8) { _, layer in !(layer is Narrow) }
    let vae = AutoencoderKLFlux2(config: .flux2Dev)
    try Flux2WeightLoader.applyVAEWeights(try Flux2WeightLoader.loadWeights(from: models.appendingPathComponent("vae.safetensors")), to: vae)
    eval(net.parameters(), vae.parameters())
    return (net, vae, MLXArray(words, [1, 512, 7680], type: Float16.self).asType(kind))
}

func fill(_ net: Flux2Transformer2DModel, _ vae: AutoencoderKLFlux2, _ words: MLXArray, _ rgb: Data, _ w: Int, _ h: Int, _ seed: UInt64) -> Data {
    let picture = MLXArray(rgb, [1, h, w, 3], type: UInt8.self).asType(.float32).transposed(0, 3, 1, 2) / 127.5 - 1
    let mean = vae.batchNormRunningMean, spread = vae.batchNormRunningVar
    let seen = LatentUtils.packPatchifiedToSequence(LatentUtils.normalizeLatentsWithBatchNorm(
        LatentUtils.packLatentsToPatchified(vae.encode(picture, samplePosterior: false)), runningMean: mean, runningVar: spread)).asType(kind)
    eval(seen)
    var x: MLXArray
    if args.count > 3, let noise = try? Data(contentsOf: URL(fileURLWithPath: args[3])) {
        x = MLXArray(noise, [1, 128, h / 16, w / 16], type: Float32.self)
    } else {
        x = LatentUtils.generatePatchifiedLatents(height: h, width: w, seed: seed)
    }
    x = LatentUtils.packPatchifiedToSequence(x)
    let count = x.shape[1]
    let ids = concatenated([LatentUtils.generateImagePositionIDs(height: h, width: w),
                            LatentUtils.generateReferenceImagePositionIDs(latentHeights: [h / 16], latentWidths: [w / 16])], axis: 0)
    let wordIds = LatentUtils.generateTextPositionIDs(length: words.shape[1])
    let plan = FlowMatchEulerScheduler()
    plan.setTimesteps(numInferenceSteps: 4, imageSeqLen: count)
    let steps = plan.sigmas.count - 1
    for i in 0..<steps {
        let went = net(hiddenStates: concatenated([x.asType(kind), seen], axis: 1), encoderHiddenStates: words,
                       timestep: MLXArray([plan.sigmas[i]]), guidance: nil, imgIds: ids, txtIds: wordIds)
        if i == 0, talk { fputs("the network answers in \(went.dtype)\n", stderr) }
        x = plan.step(modelOutput: went[0..., 0..<count, 0...].asType(.float32), timestep: plan.sigmas[i], sample: x)
        eval(x)
        say(.step, i + 1, steps)
    }
    let done = LatentUtils.unpatchifyLatents(LatentUtils.denormalizeLatentsWithBatchNorm(
        LatentUtils.unpackSequenceToPatchified(x, height: h, width: w), runningMean: mean, runningVar: spread))
    let bytes = clip((vae.decode(done) + 1) * 127.5 + 0.5, min: 0, max: 255).squeezed(axis: 0).transposed(1, 2, 0).asType(.uint8)
    eval(bytes)
    return Data(bytes.asArray(UInt8.self))
}

do {
    let (net, vae, words) = try load()
    MLX.Memory.clearCache()
    say(.ready)
    while let head = read(16) {
        let n = head.withUnsafeBytes { p in (0..<4).map { UInt32(littleEndian: p.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) } }
        let w = Int(n[1]), h = Int(n[2])
        guard head.prefix(4) == Data("SLF1".utf8), w >= 64, h >= 64, w <= 2048, h <= 2048, w % 16 == 0, h % 16 == 0 else { fail("a request that makes no sense") }
        guard let rgb = read(w * h * 3) else { break }
        let made = fill(net, vae, words, rgb, w, h, UInt64(n[3]))
        say(.picture, w, h, made)
        MLX.Memory.clearCache()
        if talk { fputs("most memory \(MLX.Memory.peakMemory / 1_000_000) MB\n", stderr) }
    }
} catch { fail("\(error)") }
