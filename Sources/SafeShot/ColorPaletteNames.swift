import Foundation
import os

/// Perceptual CIELAB (CIEDE2000) color naming engine with ~185 curated bilingual
/// design, botanical, mineral, and UI color names.
enum ColorPaletteNames {
  struct Entry {
    let zh: String
    let en: String
    let l: Double
    let a: Double
    let b: Double
    let c: Double
  }

  private static let srgbLinear: [Double] = (0..<256).map { i in
    let c = Double(i) / 255.0
    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
  }

  private static let indexCache = OSAllocatedUnfairLock(initialState: [UInt32: Int]())

  private static func srgbToLab(_ r8: UInt8, _ g8: UInt8, _ b8: UInt8) -> (Double, Double, Double) {
    let r = srgbLinear[Int(r8)]
    let g = srgbLinear[Int(g8)]
    let b = srgbLinear[Int(b8)]

    // sRGB -> CIE XYZ (D65)
    let x = (r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047
    let y = (r * 0.2126729 + g * 0.7151522 + b * 0.0721750) / 1.00000
    let z = (r * 0.0193339 + g * 0.1191920 + b * 0.9503041) / 1.08883

    @inline(__always)
    func f(_ t: Double) -> Double {
      t > 0.008856 ? cbrt(t) : (7.787 * t + 16.0 / 116.0)
    }
    let fx = f(x)
    let fy = f(y)
    let fz = f(z)
    return (116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))
  }

  @inline(__always)
  private static func pow7(_ x: Double) -> Double {
    let x2 = x * x
    let x4 = x2 * x2
    return x4 * x2 * x
  }

  /// CIEDE2000 perceptual color difference (ΔE00).
  private static func ciede2000(
    _ l1: Double, _ a1: Double, _ b1: Double, _ c1: Double,
    _ l2: Double, _ a2: Double, _ b2: Double, _ c2: Double
  ) -> Double {
    let rad2deg = 180.0 / Double.pi
    let deg2rad = Double.pi / 180.0

    let cBar = 0.5 * (c1 + c2)
    let cBar7 = pow7(cBar)
    let g = 0.5 * (1.0 - sqrt(cBar7 / (cBar7 + 6103515625.0))) // 25^7

    let a1p = (1.0 + g) * a1
    let a2p = (1.0 + g) * a2
    let c1p = sqrt(a1p * a1p + b1 * b1)
    let c2p = sqrt(a2p * a2p + b2 * b2)

    @inline(__always)
    func hueDeg(_ b: Double, _ ap: Double) -> Double {
      if abs(b) < 1e-10 && abs(ap) < 1e-10 { return 0 }
      var h = atan2(b, ap) * rad2deg
      if h < 0 { h += 360.0 }
      return h
    }
    let h1p = hueDeg(b1, a1p)
    let h2p = hueDeg(b2, a2p)

    let dLp = l2 - l1
    let dCp = c2p - c1p

    let dhp: Double
    if c1p * c2p == 0 {
      dhp = 0
    } else if abs(h2p - h1p) <= 180.0 {
      dhp = h2p - h1p
    } else if h2p - h1p > 180.0 {
      dhp = h2p - h1p - 360.0
    } else {
      dhp = h2p - h1p + 360.0
    }
    let dHp = 2.0 * sqrt(c1p * c2p) * sin(0.5 * dhp * deg2rad)

    let lBarP = 0.5 * (l1 + l2)
    let cBarP = 0.5 * (c1p + c2p)
    let hBarP: Double
    if c1p * c2p == 0 {
      hBarP = h1p + h2p
    } else if abs(h1p - h2p) <= 180.0 {
      hBarP = 0.5 * (h1p + h2p)
    } else if h1p + h2p < 360.0 {
      hBarP = 0.5 * (h1p + h2p + 360.0)
    } else {
      hBarP = 0.5 * (h1p + h2p - 360.0)
    }

    let t =
      1.0
      - 0.17 * cos((hBarP - 30.0) * deg2rad)
      + 0.24 * cos((2.0 * hBarP) * deg2rad)
      + 0.32 * cos((3.0 * hBarP + 6.0) * deg2rad)
      - 0.20 * cos((4.0 * hBarP - 63.0) * deg2rad)

    let dt = (hBarP - 275.0) / 25.0
    let dTheta = 30.0 * exp(-(dt * dt))
    let cBarP7 = pow7(cBarP)
    let rc = 2.0 * sqrt(cBarP7 / (cBarP7 + 6103515625.0))
    let lMinus50Sq = (lBarP - 50.0) * (lBarP - 50.0)
    let sl = 1.0 + (0.015 * lMinus50Sq) / sqrt(20.0 + lMinus50Sq)
    let sc = 1.0 + 0.045 * cBarP
    let sh = 1.0 + 0.015 * cBarP * t
    let rt = -sin(2.0 * dTheta * deg2rad) * rc

    let termL = dLp / sl
    let termC = dCp / sc
    let termH = dHp / sh
    return sqrt(termL * termL + termC * termC + termH * termH + rt * termC * termH)
  }

  private static let rawPalette: [(UInt8, UInt8, UInt8, String, String)] = [
    // Canonical anchors (exact match with core UI & test swatches)
    (255, 255, 255, "纯白", "Pure White"),
    (0, 0, 0, "纯黑", "Pure Black"),
    (128, 128, 128, "中灰", "Gray"),
    (239, 68, 68, "红色", "Red"),
    (56, 189, 248, "天蓝", "Sky Blue"),
    (37, 99, 235, "蓝色", "Blue"),
    (34, 197, 94, "绿色", "Green"),
    (251, 191, 36, "琥珀黄", "Amber"),
    (236, 72, 153, "粉色", "Pink"),
    (120, 53, 15, "棕色", "Brown"),

    // Neutrals, Whites & Grays
    (250, 250, 250, "雪白", "Snow"),
    (255, 255, 240, "象牙白", "Ivory"),
    (244, 241, 234, "珍珠白", "Pearl"),
    (237, 234, 222, "云母白", "Alabaster"),
    (250, 240, 230, "亚麻白", "Linen"),
    (227, 218, 201, "燕麦色", "Oatmeal"),
    (245, 245, 220, "米杏色", "Beige"),
    (229, 231, 235, "雾灰", "Mist Gray"),
    (212, 212, 216, "铂金灰", "Platinum"),
    (192, 192, 192, "银灰", "Silver"),
    (161, 161, 170, "鸽子灰", "Dove Gray"),
    (158, 149, 142, "暖灰", "Warm Gray"),
    (142, 154, 175, "冷灰", "Cool Gray"),
    (113, 113, 122, "水泥灰", "Concrete"),
    (100, 116, 139, "石板灰", "Slate Gray"),
    (71, 85, 105, "深石板", "Deep Slate"),
    (51, 65, 85, "暗青灰", "Dark Slate"),
    (42, 52, 57, "铅灰", "Gunmetal"),
    (39, 39, 42, "炭灰", "Charcoal"),
    (20, 20, 24, "黑曜石", "Obsidian"),
    (72, 60, 50, "灰褐", "Taupe"),

    // Greens & Botanicals
    (138, 154, 134, "鼠尾草绿", "Sage Green"),
    (178, 194, 174, "浅鼠尾草", "Pale Sage"),
    (126, 148, 136, "莫兰迪绿", "Muted Sage"),
    (172, 225, 175, "青瓷绿", "Celadon"),
    (95, 133, 117, "桉树绿", "Eucalyptus"),
    (116, 161, 46, "抹茶绿", "Matcha"),
    (147, 197, 114, "开心果绿", "Pistachio"),
    (62, 180, 137, "薄荷绿", "Mint"),
    (170, 240, 209, "冰薄荷", "Ice Mint"),
    (102, 221, 170, "碧玉绿", "Aquamarine"),
    (86, 130, 3, "牛油果绿", "Avocado"),
    (110, 127, 75, "苔藓绿", "Moss Green"),
    (128, 128, 0, "橄榄绿", "Olive"),
    (85, 107, 47, "暗橄榄", "Dark Olive"),
    (75, 83, 32, "军绿", "Army Green"),
    (16, 185, 129, "翡翠绿", "Emerald"),
    (11, 218, 81, "孔雀石绿", "Malachite"),
    (48, 213, 200, "松石绿", "Turquoise"),
    (34, 139, 34, "森林绿", "Forest Green"),
    (1, 121, 111, "松针绿", "Pine Green"),
    (11, 59, 36, "墨绿", "Deep Fir"),
    (163, 230, 53, "嫩芽绿", "Sprout"),
    (132, 204, 22, "青柠绿", "Lime"),
    (191, 255, 0, "黄绿", "Chartreuse"),
    (120, 146, 98, "竹青", "Bamboo Green"),
    (142, 168, 108, "豆绿", "Pea Green"),
    (46, 139, 87, "海藻绿", "Sea Green"),
    (152, 251, 152, "嫩叶绿", "Pale Green"),
    (0, 168, 107, "玉石绿", "Jade"),
    (60, 179, 113, "春草绿", "Spring Green"),
    (21, 128, 61, "深翠绿", "Rich Green"),
    (20, 83, 45, "冷杉绿", "Spruce"),

    // Blues & Cyans
    (0, 47, 167, "克莱因蓝", "Klein Blue"),
    (102, 136, 170, "雾霾蓝", "Dusty Blue"),
    (148, 175, 201, "浅雾蓝", "Haze Blue"),
    (120, 162, 204, "冰川蓝", "Glacier Blue"),
    (137, 207, 240, "婴儿蓝", "Baby Blue"),
    (176, 224, 230, "粉蓝", "Powder Blue"),
    (227, 242, 253, "爱丽丝蓝", "Alice Blue"),
    (100, 149, 237, "矢车菊蓝", "Cornflower"),
    (0, 71, 171, "钴蓝", "Cobalt Blue"),
    (65, 105, 225, "皇家蓝", "Royal Blue"),
    (15, 82, 186, "宝石蓝", "Sapphire"),
    (0, 49, 83, "普鲁士蓝", "Prussian Blue"),
    (25, 25, 112, "午夜蓝", "Midnight Blue"),
    (30, 41, 82, "藏青", "Navy"),
    (10, 35, 66, "深海蓝", "Abyssal Blue"),
    (21, 96, 189, "牛仔蓝", "Denim"),
    (70, 130, 180, "钢青蓝", "Steel Blue"),
    (106, 123, 162, "石板蓝", "Slate Blue"),
    (0, 95, 105, "孔雀蓝", "Peacock Blue"),
    (13, 148, 136, "鸭翅青", "Teal"),
    (15, 76, 92, "深青", "Deep Teal"),
    (8, 145, 178, "湖水蓝", "Lagoon"),
    (0, 204, 204, "知更鸟蓝", "Robin Egg"),
    (0, 123, 167, "天青色", "Cerulean"),
    (0, 127, 255, "蔚蓝", "Azure"),
    (103, 232, 249, "浅水蓝", "Aqua"),
    (0, 191, 255, "琉璃蓝", "Capri Blue"),
    (6, 182, 212, "青色", "Cyan"),
    (186, 230, 253, "晴空蓝", "Ice Blue"),
    (2, 132, 199, "晴海蓝", "Ocean Blue"),
    (30, 58, 138, "群青", "Ultramarine"),

    // Purples & Violets
    (181, 126, 220, "薰衣草紫", "Lavender"),
    (230, 230, 250, "浅薰衣草", "Soft Lavender"),
    (200, 162, 200, "丁香紫", "Lilac"),
    (142, 130, 254, "长春花蓝", "Periwinkle"),
    (167, 139, 250, "紫藤色", "Wisteria"),
    (183, 153, 199, "香芋紫", "Taro"),
    (224, 176, 255, "木槿紫", "Mauve"),
    (105, 78, 230, "鸢尾紫", "Iris"),
    (153, 102, 204, "紫水晶", "Amethyst"),
    (139, 92, 246, "紫罗兰", "Violet"),
    (120, 81, 169, "皇家紫", "Royal Purple"),
    (218, 112, 214, "兰花紫", "Orchid"),
    (142, 69, 133, "梅子紫", "Plum"),
    (112, 26, 117, "桑葚紫", "Mulberry"),
    (88, 28, 135, "葡萄紫", "Grape"),
    (59, 30, 63, "茄皮紫", "Eggplant"),
    (76, 59, 113, "暮光紫", "Twilight"),
    (67, 56, 202, "靛青紫", "Indigo"),
    (124, 58, 237, "电光紫", "Electric Violet"),
    (196, 181, 253, "雪青紫", "Pale Violet"),

    // Reds, Pinks & Corals
    (255, 183, 197, "樱花粉", "Sakura Pink"),
    (244, 194, 194, "裸粉", "Blush Pink"),
    (250, 218, 221, "浅腮红", "Soft Blush"),
    (192, 128, 129, "干燥玫瑰", "Dusty Rose"),
    (185, 122, 126, "豆沙粉", "Cameo Rose"),
    (255, 203, 164, "蜜桃粉", "Peach"),
    (255, 127, 80, "珊瑚橙", "Coral"),
    (240, 128, 128, "浅珊瑚", "Light Coral"),
    (250, 128, 114, "鲑鱼粉", "Salmon"),
    (252, 142, 172, "火烈鸟粉", "Flamingo"),
    (244, 63, 94, "玫瑰红", "Rose"),
    (252, 108, 133, "西瓜红", "Watermelon"),
    (217, 70, 239, "品红", "Magenta"),
    (255, 0, 255, "洋红", "Fuchsia"),
    (225, 29, 72, "海棠红", "Begonia"),
    (227, 66, 52, "朱红", "Vermilion"),
    (255, 36, 0, "猩红", "Scarlet"),
    (220, 20, 60, "绯红", "Crimson"),
    (150, 0, 24, "胭脂红", "Carmine"),
    (153, 0, 18, "樱桃红", "Cherry"),
    (181, 23, 75, "覆盆子红", "Raspberry"),
    (114, 47, 55, "酒红", "Wine Red"),
    (128, 0, 32, "勃艮第红", "Burgundy"),
    (92, 17, 17, "枣红", "Maroon"),
    (183, 65, 14, "铁锈红", "Rust"),
    (226, 114, 91, "赤陶色", "Terracotta"),
    (170, 74, 68, "砖红", "Brick Red"),
    (251, 207, 232, "淡粉", "Pastel Pink"),
    (190, 24, 93, "深玫红", "Deep Rose"),

    // Yellows, Oranges & Earth Tones
    (255, 253, 208, "奶油黄", "Cream"),
    (243, 229, 171, "香草黄", "Vanilla"),
    (246, 233, 142, "鹅黄", "Primrose"),
    (254, 240, 138, "柠檬黄", "Lemon"),
    (255, 239, 0, "金丝雀黄", "Canary"),
    (250, 204, 21, "明黄", "Sunshine"),
    (234, 162, 33, "金盏花黄", "Marigold"),
    (212, 175, 55, "芥末金", "Mustard Gold"),
    (201, 146, 18, "姜黄", "Turmeric"),
    (235, 150, 5, "蜂蜜橙", "Honey"),
    (247, 231, 206, "香槟金", "Champagne"),
    (194, 178, 128, "沙漠金", "Sand"),
    (228, 217, 111, "麦秆黄", "Straw"),
    (189, 183, 107, "卡其色", "Khaki"),
    (223, 211, 182, "浅卡其", "Light Khaki"),
    (193, 154, 107, "驼色", "Camel"),
    (210, 180, 140, "鹿皮棕", "Tan"),
    (251, 206, 177, "杏色", "Apricot"),
    (249, 115, 22, "蜜柑橙", "Tangerine"),
    (255, 107, 0, "鲜橙", "Vibrant Orange"),
    (236, 88, 0, "柿子橙", "Persimmon"),
    (255, 117, 24, "南瓜橙", "Pumpkin"),
    (175, 110, 77, "焦糖色", "Caramel"),
    (210, 105, 30, "肉桂色", "Cinnamon"),
    (204, 119, 34, "赭石色", "Ochre"),
    (205, 127, 50, "古铜色", "Bronze"),
    (149, 69, 53, "栗色", "Chestnut"),
    (110, 38, 14, "红木色", "Mahogany"),
    (123, 75, 58, "可可棕", "Cocoa"),
    (111, 78, 55, "摩卡棕", "Mocha"),
    (60, 40, 30, "浓缩咖啡", "Espresso"),
    (92, 64, 51, "胡桃木", "Walnut"),
    (254, 215, 170, "浅杏橙", "Soft Apricot"),
    (161, 98, 7, "古金棕", "Antique Gold"),
  ]

  static let palette: [Entry] = rawPalette.map { r, g, b, zh, en in
    let (l, a, bv) = srgbToLab(r, g, b)
    return Entry(zh: zh, en: en, l: l, a: a, b: bv, c: sqrt(a * a + bv * bv))
  }

  static func classify(r: UInt8, g: UInt8, b: UInt8) -> String {
    if r >= 253 && g >= 253 && b >= 253 { return tr("纯白", "Pure White") }
    if r <= 5 && g <= 5 && b <= 5 { return tr("纯黑", "Pure Black") }

    let key = (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
    if let cachedIdx = indexCache.withLock({ $0[key] }) {
      let match = palette[cachedIdx]
      return tr(match.zh, match.en)
    }

    let (l, a, bv) = srgbToLab(r, g, b)
    let c1 = sqrt(a * a + bv * bv)
    var bestIndex = 0
    var bestDist = Double.greatestFiniteMagnitude
    for i in palette.indices {
      let e = palette[i]
      // Fast L* lower-bound pruning before full CIEDE2000
      if abs(e.l - l) > bestDist * 1.4 { continue }
      let d = ciede2000(l, a, bv, c1, e.l, e.a, e.b, e.c)
      if d < bestDist {
        bestDist = d
        bestIndex = i
        if d < 0.01 { break }
      }
    }
    let resolvedIndex = bestIndex
    indexCache.withLock { cache in
      if cache.count >= 16384 { cache.removeAll(keepingCapacity: true) }
      cache[key] = resolvedIndex
    }
    let match = palette[resolvedIndex]
    return tr(match.zh, match.en)
  }

  /// Uncached exact CIEDE2000 classification for benchmarking & verification.
  static func classifyUncached(r: UInt8, g: UInt8, b: UInt8) -> String {
    if r >= 253 && g >= 253 && b >= 253 { return tr("纯白", "Pure White") }
    if r <= 5 && g <= 5 && b <= 5 { return tr("纯黑", "Pure Black") }
    let (l, a, bv) = srgbToLab(r, g, b)
    let c1 = sqrt(a * a + bv * bv)
    var bestIndex = 0
    var bestDist = Double.greatestFiniteMagnitude
    for i in palette.indices {
      let e = palette[i]
      if abs(e.l - l) > bestDist * 1.4 { continue }
      let d = ciede2000(l, a, bv, c1, e.l, e.a, e.b, e.c)
      if d < bestDist {
        bestDist = d
        bestIndex = i
        if d < 0.01 { break }
      }
    }
    let match = palette[bestIndex]
    return tr(match.zh, match.en)
  }
}
