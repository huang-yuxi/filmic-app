import Foundation
import simd

/// Top-level manifest decoded from `recipes.json`.
public struct RecipeManifest: Codable, Sendable {
    public let schemaVersion: Int
    public let lutSize: Int
    public let lutInputSpace: String
    public let lutOutputSpace: String
    public let recipes: [FilmRecipe]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case lutSize = "lut_size"
        case lutInputSpace = "lut_input_space"
        case lutOutputSpace = "lut_output_space"
        case recipes
    }

    public static func load(from url: URL) throws -> RecipeManifest {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(RecipeManifest.self, from: data)
    }
}

/// Complete physical film stock recipe driving the Metal GPU pipeline.
public struct FilmRecipe: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let short: String
    public let tagline: String
    public let category: String
    public let filmProfile: String
    public let printProfile: String
    public let isBW: Bool
    public let scanFilm: Bool
    public let lutFile: String
    public let lutSize: Int
    public let lutInputSpace: String
    public let lutOutputSpace: String
    public let shadowLift: Float
    public let exposureEVBias: Float
    public let halationAmount: Float
    public let halationRGBStrength: [Float]
    public let halationSigmaUm: Float
    public let diffusionStrength: Float
    public let grainActive: Bool
    public let grainParticleAreaUm2: Float
    public let filmFormatMM: Float
    public let accentHex: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case short
        case tagline
        case category
        case filmProfile = "film_profile"
        case printProfile = "print_profile"
        case isBW = "is_bw"
        case scanFilm = "scan_film"
        case lutFile = "lut_file"
        case lutSize = "lut_size"
        case lutInputSpace = "lut_input_space"
        case lutOutputSpace = "lut_output_space"
        case shadowLift = "shadow_lift"
        case exposureEVBias = "exposure_ev_bias"
        case halationAmount = "halation_amount"
        case halationRGBStrength = "halation_rgb_strength"
        case halationSigmaUm = "halation_sigma_um"
        case diffusionStrength = "diffusion_strength"
        case grainActive = "grain_active"
        case grainParticleAreaUm2 = "grain_particle_area_um2"
        case filmFormatMM = "film_format_mm"
        case accentHex = "accent_hex"
    }

    public var halationRGBVector: SIMD3<Float> {
        let r = halationRGBStrength.count > 0 ? halationRGBStrength[0] : 0.08
        let g = halationRGBStrength.count > 1 ? halationRGBStrength[1] : 0.025
        let b = halationRGBStrength.count > 2 ? halationRGBStrength[2] : 0.005
        return SIMD3<Float>(r, g, b)
    }

    public init(
        id: String,
        name: String,
        short: String,
        tagline: String,
        category: String,
        filmProfile: String,
        printProfile: String,
        isBW: Bool = false,
        scanFilm: Bool = false,
        lutFile: String,
        lutSize: Int = 33,
        lutInputSpace: String = "ACEScct",
        lutOutputSpace: String = "sRGB",
        shadowLift: Float = 0.95,
        exposureEVBias: Float = 0.75,
        halationAmount: Float = 1.0,
        halationRGBStrength: [Float] = [0.12, 0.035, 0.006],
        halationSigmaUm: Float = 55.0,
        diffusionStrength: Float = 0.0,
        grainActive: Bool = true,
        grainParticleAreaUm2: Float = 0.18,
        filmFormatMM: Float = 35.0,
        accentHex: String = "#E6B88A"
    ) {
        self.id = id
        self.name = name
        self.short = short
        self.tagline = tagline
        self.category = category
        self.filmProfile = filmProfile
        self.printProfile = printProfile
        self.isBW = isBW
        self.scanFilm = scanFilm
        self.lutFile = lutFile
        self.lutSize = lutSize
        self.lutInputSpace = lutInputSpace
        self.lutOutputSpace = lutOutputSpace
        self.shadowLift = shadowLift
        self.exposureEVBias = exposureEVBias
        self.halationAmount = halationAmount
        self.halationRGBStrength = halationRGBStrength
        self.halationSigmaUm = halationSigmaUm
        self.diffusionStrength = diffusionStrength
        self.grainActive = grainActive
        self.grainParticleAreaUm2 = grainParticleAreaUm2
        self.filmFormatMM = filmFormatMM
        self.accentHex = accentHex
    }
}
