import Foundation

public enum PresetLibrary {
    public static let builtIn: [Preset] = {
        var punch = EditSettings()
        punch.contrast = 18
        punch.highlights = -25
        punch.shadows = 25
        punch.whites = 15
        punch.blacks = -12
        punch.clarity = 12
        punch.vibrance = 15

        var bw = EditSettings()
        bw.saturation = -100
        bw.contrast = 25
        bw.highlights = -15
        bw.shadows = 15
        bw.whites = 15
        bw.blacks = -15
        bw.clarity = 15
        bw.grainAmount = 15

        var matte = EditSettings()
        matte.contrast = -10
        matte.highlights = -15
        matte.shadows = 20
        matte.blacks = 10
        matte.clarity = -8
        matte.saturation = -12
        matte.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0.0, y: 0.08),
            CurvePoint(x: 0.25, y: 0.27),
            CurvePoint(x: 0.75, y: 0.74),
            CurvePoint(x: 1.0, y: 0.92),
        ])

        var warmPortrait = EditSettings()
        warmPortrait.highlights = -20
        warmPortrait.shadows = 25
        warmPortrait.texture = -12
        warmPortrait.clarity = -10
        warmPortrait.vibrance = 12
        warmPortrait.hsl[.orange] = HSLAdjustment(hue: 0, saturation: 6, luminance: 12)
        warmPortrait.hsl[.red] = HSLAdjustment(hue: 4, saturation: 8, luminance: 4)
        warmPortrait.vignetteAmount = -12

        var coolLandscape = EditSettings()
        coolLandscape.contrast = 15
        coolLandscape.highlights = -30
        coolLandscape.shadows = 20
        coolLandscape.dehaze = 18
        coolLandscape.clarity = 18
        coolLandscape.vibrance = 18
        coolLandscape.hsl[.blue] = HSLAdjustment(hue: -4, saturation: 15, luminance: -6)
        coolLandscape.hsl[.aqua] = HSLAdjustment(hue: 0, saturation: 10, luminance: -4)

        var highContrast = EditSettings()
        highContrast.contrast = 35
        highContrast.whites = 20
        highContrast.blacks = -25
        highContrast.clarity = 20
        highContrast.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0.0, y: 0.0),
            CurvePoint(x: 0.25, y: 0.19),
            CurvePoint(x: 0.5, y: 0.5),
            CurvePoint(x: 0.75, y: 0.81),
            CurvePoint(x: 1.0, y: 1.0),
        ])

        var warmFilm = EditSettings()
        warmFilm.contrast = 10
        warmFilm.highlights = -20
        warmFilm.shadows = 15
        warmFilm.blacks = -10
        warmFilm.vibrance = 10
        warmFilm.saturation = -8
        warmFilm.grainAmount = 20
        warmFilm.vignetteAmount = -15
        warmFilm.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0.0, y: 0.03),
            CurvePoint(x: 0.25, y: 0.23),
            CurvePoint(x: 0.75, y: 0.77),
            CurvePoint(x: 1.0, y: 0.97),
        ])

        return [
            Preset(id: "auto-punch", name: "Auto-ish Punch", settings: punch),
            Preset(id: "bw-classic", name: "B&W Classic", settings: bw),
            Preset(id: "matte-fade", name: "Matte Fade", settings: matte),
            Preset(id: "warm-portrait", name: "Warm Portrait", settings: warmPortrait),
            Preset(id: "cool-landscape", name: "Cool Landscape", settings: coolLandscape),
            Preset(id: "high-contrast", name: "High Contrast", settings: highContrast),
            Preset(id: "warm-film", name: "Warm Film", settings: warmFilm),
        ]
    }()

    public static func apply(_ preset: Preset, to current: EditSettings) -> EditSettings {
        var result = preset.settings
        result.crop = current.crop
        result.temperature = current.temperature
        result.tint = current.tint
        return result
    }
}
