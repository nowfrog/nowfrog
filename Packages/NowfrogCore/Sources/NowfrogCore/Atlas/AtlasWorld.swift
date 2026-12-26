import Foundation

/// The seven continents, for "3 / 7 continents". Countries by ISO 3166-1 alpha-3 (Natural Earth's code where ISO has
/// none: Kosovo KOS, Northern Cyprus CYN, Somaliland SOL). Transcontinental countries count where most people live
/// (Russia in Europe, Turkey in Asia, Egypt in Africa).
public enum AtlasContinent: String, CaseIterable, Sendable, Codable {
    case africa, antarctica, asia, europe, northAmerica, oceania, southAmerica

    public var title: String {
        switch self {
        case .africa: return "Africa"
        case .antarctica: return "Antarctica"
        case .asia: return "Asia"
        case .europe: return "Europe"
        case .northAmerica: return "North America"
        case .oceania: return "Oceania"
        case .southAmerica: return "South America"
        }
    }

    public static func of(_ iso3: String) -> AtlasContinent? { table[iso3.uppercased()] }

    private static let lists: [(AtlasContinent, String)] = [
        (.africa, """
        DZA AGO BEN BWA BFA BDI CPV CMR CAF TCD COM COD COG CIV DJI EGY GNQ ERI SWZ ETH GAB GMB GHA GIN GNB KEN LSO LBR \
        LBY MDG MWI MLI MRT MUS MYT MAR MOZ NAM NER NGA REU RWA SHN STP SEN SYC SLE SOM SOL ZAF SSD SDS SDN TZA TGO TUN \
        UGA ESH SAH ZMB ZWE IOT ATF
        """),
        (.antarctica, "ATA BVT HMD SGS"),
        (.asia, """
        AFG ARM AZE BHR BGD BTN BRN KHM CHN CYP CYN GEO HKG IND IDN IRN IRQ ISR JPN JOR KAZ KWT KGZ LAO LBN MAC MYS MDV \
        MNG MMR NPL PRK OMN PAK PSE PSX PHL QAT SAU SGP KOR LKA SYR TWN TJK THA TLS TUR TKM ARE UZB VNM YEM KAS
        """),
        (.europe, """
        ALA ALB AND AUT BLR BEL BIH BGR HRV CZE DNK EST FRO FIN FRA DEU GIB GRC GGY HUN ISL IRL IMN ITA JEY KOS LVA LIE \
        LTU LUX MLT MDA MCO MNE NLD MKD NOR POL PRT ROU RUS SMR SRB SVK SVN ESP SJM SWE CHE UKR GBR VAT
        """),
        (.northAmerica, """
        AIA ATG ABW BHS BRB BLZ BMU BES VGB CAN CYM CRI CUB CUW DMA DOM SLV GRL GRD GLP GTM HTI HND JAM MTQ MEX MSR NIC \
        PAN PRI BLM KNA LCA MAF SPM VCT SXM TTO TCA USA VIR UMI CLP
        """),
        (.oceania, """
        ASM AUS COK FJI PYF GUM KIR MHL FSM NRU NCL NZL NIU NFK MNP PLW PNG PCN WSM SLB TKL TON TUV VUT WLF CXR CCK
        """),
        (.southAmerica, "ARG BOL BRA CHL COL ECU FLK GUF GUY PRY PER SUR URY VEN"),
    ]

    private static let table: [String: AtlasContinent] = {
        var t: [String: AtlasContinent] = [:]
        for (c, list) in lists {
            for code in list.split(whereSeparator: { $0 == " " || $0 == "\n" }) { t[String(code)] = c }
        }
        return t
    }()

    public static let total = AtlasContinent.allCases.count
}

/// The bottom card of the globe: the world as a whole. Per-country numbers live in the country sheet.
public struct AtlasWorldStats: Sendable, Equatable {
    public var countries: Int
    /// Sovereign states the share is counted on (UN members and observers).
    public var worldCountries: Int
    public var continents: [AtlasContinent]
    public var regions: Int
    public var places: Int
    public var firstDay: String?
    public var lastDay: String?
    public var photos: Int

    public static let worldCountryCount = 195

    /// Share of the world's countries visited, 0...1.
    public var share: Double { worldCountries > 0 ? min(1, Double(countries) / Double(worldCountries)) : 0 }

    /// "12%"; "<1%" for a start.
    public var sharePercent: String {
        let p = share * 100
        if countries > 0 && p < 1 { return "<1%" }
        return "\(Int(p.rounded()))%"
    }

    public static func compute(_ stats: AtlasStats) -> AtlasWorldStats {
        let continents = Set(stats.countries.compactMap { AtlasContinent.of($0.id) })
        return AtlasWorldStats(countries: stats.countries.count, worldCountries: worldCountryCount,
                               continents: AtlasContinent.allCases.filter { continents.contains($0) },
                               regions: stats.regions, places: stats.units, firstDay: stats.firstDay,
                               lastDay: stats.countries.compactMap(\.lastDay).max(), photos: stats.photos)
    }
}

/// One country, for its sheet: what the globe's card no longer shows.
public struct AtlasCountryDetail: Sendable, Equatable {
    public struct Region: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var units: Int
        public var days: Int
        /// Marked by hand as a whole.
        public var marked: Bool
    }

    public var id: String
    public var name: String
    public var iso2: String
    public var flag: String
    public var firstDay: String?
    public var lastDay: String?
    /// Years with a dated visit, oldest first.
    public var years: [Int]
    public var photos: Int
    public var days: Int
    public var units: Int
    public var totalUnits: Int
    public var unitLabel: String
    public var regionLabel: String
    public var totalRegions: Int
    /// Visited regions, most units first.
    public var regions: [Region]
    /// Visited units, most days first (the comuni in Italy).
    public var visitedUnits: [AtlasUnit]
    public var marked: Bool
    public var visited: Bool

    /// "58 / 7,896 comuni".
    public var unitsHeadline: String { "\(AtlasStats.number(units)) / \(AtlasStats.number(totalUnits)) \(unitLabel)" }
    /// "11 / 20 regioni".
    public var regionsHeadline: String {
        "\(AtlasStats.number(regions.count)) / \(AtlasStats.number(max(totalRegions, regions.count))) \(regionLabel)"
    }

    /// The details of `id` in the merged file for `year` (nil: every year); `country` describes it when the file does
    /// not know it (no photos, no marks: a country of the world layer).
    public static func make(_ id: String, file: AtlasFile, year: Int? = nil, country: AtlasCountry? = nil)
        -> AtlasCountryDetail {
        let c = file.country(id) ?? country ?? AtlasCountry(id: id, name: id)
        let units = file.units.filter { $0.c == id && $0.visited(in: year) }
        let regionNames = Dictionary(file.regions.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var byRegion: [String: [AtlasUnit]] = [:]
        for u in units {
            if let r = u.r { byRegion[r, default: []].append(u) }
        }
        let markedRegions: Set<String> = year == nil
            ? file.markedRegions.filter { file.region($0)?.c == id || $0.hasPrefix(id + ".") } : []
        var regions: [Region] = byRegion.map { r, us in
            Region(id: r, name: regionNames[r] ?? r, units: us.count, days: Set(us.flatMap { $0.days(in: year) }).count,
                   marked: markedRegions.contains(r))
        }
        for r in markedRegions where byRegion[r] == nil {
            regions.append(Region(id: r, name: regionNames[r] ?? r, units: 0, days: 0, marked: true))
        }
        regions.sort { ($0.units, $1.name) > ($1.units, $0.name) }
        let days = units.flatMap { $0.days(in: year) }
        let photos = units.reduce(0) { $0 + AtlasStats.photosCount($1, year: year) }
        let marked = year == nil && file.markedCountries.contains(id)
        let sortedUnits = units.sorted { ($0.days(in: year).count, $1.name) > ($1.days(in: year).count, $0.name) }
        return AtlasCountryDetail(id: id, name: c.name, iso2: c.iso2, flag: flagEmoji(c.iso2), firstDay: days.min(),
                                  lastDay: days.max(), years: Array(Set(days.compactMap { Int($0.prefix(4)) })).sorted(),
                                  photos: photos, days: Set(days).count, units: units.count,
                                  totalUnits: max(c.totalUnits, units.count), unitLabel: c.unitLabel,
                                  regionLabel: c.regionLabel, totalRegions: c.totalRegions, regions: regions,
                                  visitedUnits: sortedUnits, marked: marked,
                                  visited: !units.isEmpty || marked || !markedRegions.isEmpty)
    }

    /// The flag as an emoji from the ISO alpha-2 code ("it" → 🇮🇹); a white flag when there is none.
    public static func flagEmoji(_ iso2: String) -> String {
        let code = iso2.uppercased()
        guard code.count == 2, code.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else { return "🏳️" }
        var s = ""
        for u in code.unicodeScalars {
            if let r = Unicode.Scalar(0x1F1E6 + u.value - 65) { s.unicodeScalars.append(r) }
        }
        return s
    }
}
