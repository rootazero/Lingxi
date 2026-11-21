import Foundation

/// Offline emoji catalog generated from Unicode Emoji 18.0 `emoji-test.txt`.
/// The extension owns this data locally; it does not query Apple emoji services or the network.
public enum KeyboardPanelCatalog {
    public struct Item: Equatable, Sendable {
        public let value: String
        public let label: String

        public init(_ value: String, label: String? = nil) {
            self.value = value
            self.label = label ?? value
        }
    }

    public enum EmojiCategory: Int, CaseIterable, Equatable, Sendable {
        case frequentlyUsed
        case smileysAndPeople
        case animalsAndNature
        case foodAndDrink
        case activities
        case travelAndPlaces
        case objects
        case symbols
        case flags

        public var title: String {
            switch self {
            case .frequentlyUsed: "Frequently Used"
            case .smileysAndPeople: "Smileys & People"
            case .animalsAndNature: "Animals & Nature"
            case .foodAndDrink: "Food & Drink"
            case .travelAndPlaces: "Travel & Places"
            case .activities: "Activities"
            case .objects: "Objects"
            case .symbols: "Symbols"
            case .flags: "Flags"
            }
        }

        public var symbolName: String {
            switch self {
            case .frequentlyUsed: "clock"
            case .smileysAndPeople: "face.smiling"
            case .animalsAndNature: "teddybear"
            case .foodAndDrink: "fork.knife"
            case .travelAndPlaces: "car"
            case .activities: "soccerball"
            case .objects: "lightbulb"
            case .symbols: "character.book.closed"
            case .flags: "flag"
            }
        }

        public var footerLabel: String {
            switch self {
            case .frequentlyUsed: "★"
            case .smileysAndPeople: "☺︎"
            case .animalsAndNature: "🐻"
            case .foodAndDrink: "🍎"
            case .travelAndPlaces: "🚗"
            case .activities: "⚽"
            case .objects: "💡"
            case .symbols: "❤️"
            case .flags: "🏳️"
            }
        }
    }

    public static func items(for layer: KeyboardInputState.Layer, page: Int = 0, pageSize: Int = 28) -> [Item] {
        guard pageSize > 0 else { return [] }
        if layer == .emoji { return emojiItems(page: page, pageSize: pageSize) }
        let values = allItems(for: layer)
        let maxPage = values.isEmpty ? 0 : (values.count - 1) / pageSize
        let start = min(max(0, page), maxPage) * pageSize
        return Array(values.dropFirst(start).prefix(pageSize))
    }

    public static func items(for layer: KeyboardInputState.Layer,
                            category: EmojiCategory, page: Int = 0, pageSize: Int = 28) -> [Item] {
        guard pageSize > 0 else { return [] }
        if layer == .emoji || layer == .emoticons {
            let values = layer == .emoji ? emojiItems(for: category) : emoticonItems(for: category)
            let maxPage = values.isEmpty ? 0 : (values.count - 1) / pageSize
            let start = min(max(0, page), maxPage) * pageSize
            return Array(values.dropFirst(start).prefix(pageSize))
        }
        return items(for: layer, page: page, pageSize: pageSize)
    }

    public static func pageCount(for layer: KeyboardInputState.Layer, pageSize: Int = 28) -> Int {
        guard pageSize > 0 else { return 0 }
        if layer == .emoji { return emojiPageCount(pageSize: pageSize) }
        return max(1, (allItems(for: layer).count + pageSize - 1) / pageSize)
    }

    public static func pageCount(for layer: KeyboardInputState.Layer,
                                 category: EmojiCategory, pageSize: Int = 28) -> Int {
        guard pageSize > 0 else { return 0 }
        if layer == .emoji { return categoryPageCount(emojiItems(for: category), pageSize: pageSize) }
        if layer == .emoticons { return categoryPageCount(emoticonItems(for: category), pageSize: pageSize) }
        return pageCount(for: layer, pageSize: pageSize)
    }

    public static func search(_ query: String, page: Int = 0, pageSize: Int = 40) -> [Item] {
        guard pageSize > 0 else { return [] }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return items(for: .emoji, page: page, pageSize: pageSize) }
        let values = EmojiCategory.allCases.flatMap { emojiItems(for: $0) }
            .filter { $0.value.contains(needle) || $0.label.localizedCaseInsensitiveContains(needle) }
        let start = min(max(0, page), max(0, (values.count - 1) / pageSize)) * pageSize
        return Array(values.dropFirst(start).prefix(pageSize))
    }

    public static func search(_ query: String, layer: KeyboardInputState.Layer,
                              page: Int = 0, pageSize: Int = 40) -> [Item] {
        guard layer != .emoji else { return search(query, page: page, pageSize: pageSize) }
        guard pageSize > 0 else { return [] }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let values = allItems(for: layer)
        guard !needle.isEmpty else { return items(for: layer, page: page, pageSize: pageSize) }
        let matches = values.filter { $0.value.localizedCaseInsensitiveContains(needle) ||
            $0.label.localizedCaseInsensitiveContains(needle) }
        let start = min(max(0, page), max(0, (matches.count - 1) / pageSize)) * pageSize
        return Array(matches.dropFirst(start).prefix(pageSize))
    }

    public static func emojiCategory(forPage page: Int, pageSize: Int = 28) -> EmojiCategory {
        guard pageSize > 0 else { return .frequentlyUsed }
        var remaining = max(0, page)
        for category in EmojiCategory.allCases {
            let count = categoryPageCount(category, pageSize: pageSize)
            if remaining < count { return category }
            remaining -= count
        }
        return .flags
    }

    public static func emojiPageStart(for category: EmojiCategory, pageSize: Int = 28) -> Int {
        guard pageSize > 0, category.rawValue > 0 else { return 0 }
        return EmojiCategory.allCases.prefix(through: category.rawValue - 1)
            .reduce(0) { $0 + categoryPageCount($1, pageSize: pageSize) }
    }

    private static func emojiItems(page: Int, pageSize: Int) -> [Item] {
        var remaining = max(0, page)
        for category in EmojiCategory.allCases {
            let values = emojiItems(for: category)
            let count = max(1, (values.count + pageSize - 1) / pageSize)
            if remaining < count {
                return Array(values.dropFirst(remaining * pageSize).prefix(pageSize))
            }
            remaining -= count
        }
        return []
    }

    private static func emojiPageCount(pageSize: Int) -> Int {
        EmojiCategory.allCases.reduce(0) { $0 + categoryPageCount($1, pageSize: pageSize) }
    }

    private static func categoryPageCount(_ values: [Item], pageSize: Int) -> Int {
        max(1, (values.count + pageSize - 1) / pageSize)
    }

    private static func categoryPageCount(_ category: EmojiCategory, pageSize: Int) -> Int {
        categoryPageCount(emojiItems(for: category), pageSize: pageSize)
    }


    // Curated from the public category structure at https://kaomoji.ru/en/; kept offline for keyboard use.
    private static func emoticonItems(for category: EmojiCategory) -> [Item] {
        switch category {
        case .frequentlyUsed: return [
            "^_^", "T_T", "(´ ∀ ` *)", "٩(◕‿◕｡)۶", "☆*:.｡.o(≧▽≦)o.｡.:*☆",
            "(o^▽^o)", "(⌒▽⌒)☆", "。.:☆*:･'(*⌒―⌒*)))", "ヽ(・∀・)ﾉ",
            "(´｡• ω •｡`)", "(￣ω￣)", "｀;:゛;｀;･(°ε° )", "(o･ω･o)",
            "(ﾉ´ з `)ノ", "(♡μ_μ)", "(*^^*)♡", "☆⌒ヽ(*'､^*)chu",
            "(♡-_-♡)", "(￣ε￣＠)", "ヽ(♡‿♡)ノ", "( ´ ∀ `)ノ～ ♡",
            "(─‿‿─)♡", "(´｡• ᵕ •｡`) ♡", "(*・ω・)ﾉ", "(￣▽￣)ノ",
            "(°▽°)/", "( ´ ∀ ` )ﾉ", "(^-^*)/", "(＠´ー`)ﾉﾞ",
            "(´• ω •`)ﾉ", "( ° ∀ ° )ﾉﾞ",
        ].map { Item($0) }
        // 30 items
        case .smileysAndPeople: return [
            "(* ^ ω ^)", "(´ ∀ ` *)", "٩(◕‿◕｡)۶", "☆*:.｡.o(≧▽≦)o.｡.:*☆",
            "(o^▽^o)", "(⌒▽⌒)☆", "。.:☆*:･'(*⌒―⌒*)))", "ヽ(・∀・)ﾉ",
            "(´｡• ω •｡`)", "(￣ω￣)", "｀;:゛;｀;･(°ε° )", "(o･ω･o)",
            "(ﾉ´ з `)ノ", "(♡μ_μ)", "(*^^*)♡", "☆⌒ヽ(*'､^*)chu",
            "(♡-_-♡)", "(￣ε￣＠)", "ヽ(♡‿♡)ノ", "( ´ ∀ `)ノ～ ♡",
            "(⌒_⌒;)", "(o^ ^o)", "(*/ω＼)", "(*/。＼)",
            "(*/_＼)", "(*ﾉωﾉ)", "(o-_-o)", "(*μ_μ)",
            "(＃`Д´)", "(`皿´＃)", "( ` ω ´ )", "ヽ( `д´*)ノ",
            "(・`ω´・)", "(`ー´)", "ヽ(`⌒´メ)ノ", "凸(`△´＃)",
            "(ノ_<。)", "(-_-)", "(´-ω-`)", ".･ﾟﾟ･(／ω＼)･ﾟﾟ･.",
            "(μ_μ)", "(ﾉД`)", "(-ω-、)", "。゜゜(´Ｏ`) ゜゜。",
            "w(°ｏ°)w", "ヽ(°〇°)ﾉ", "Σ(O_O)", "Σ(°ロ°)",
            "(⊙_⊙)", "(o_O)",
        ].map { Item($0) }
        // 50 items
        case .animalsAndNature: return [
            "(=^･ω･^=)", "(=^･ｪ･^=)", "(=①ω①=)", "( =ω=)..nyaa",
            "(= ; ｪ ; =)", "(=`ω´=)", "(=^‥^=)", "( =ノωヽ=)",
            "(=⌒‿‿⌒=)", "(=^ ◡ ^=)", "( ´(ｴ)ˋ )", "(*￣(ｴ)￣*)",
            "ヽ(￣(ｴ)￣)ﾉ", "(／￣(ｴ)￣)／", "(￣(ｴ)￣)", "ヽ( ˋ(ｴ)´ )ﾉ",
            "∪＾ェ＾∪", "∪･ω･∪", "∪￣-￣∪", "∪･ｪ･∪",
            "Ｕ^皿^Ｕ", "ＵＴｪＴＵ", "／(≧ x ≦)＼", "／(･ × ･)＼",
            "／(=´x`=)＼", "／(^ x ^)＼", "／(=･ x ･=)＼", "／(^ × ^)＼",
            "( ´(00)ˋ )", "(￣(ω)￣)", "ヽ( ˋ(00)´ )ノ", "( ´(oo)ˋ )",
            "(￣Θ￣)", "(`･Θ･´)", "( ˋ Θ ´ )", "(◉Θ◉)",
            "(°)#))<<", "<<", "ζ°)))彡", ">°))))彡",
            "/╲/\\╭(ఠఠ益ఠఠ)╮/\\╱\\", "/╲/\\╭(ರರ⌓ರರ)╮/\\╱\\", "/╲/\\╭༼ ººل͟ºº ༽╮/\\╱\\", "/╲/\\╭( ͡°͡° ͜ʖ ͡°͡°)╮/\\╱\\",
        ].map { Item($0) }
        // 44 items
        case .foodAndDrink: return [
            "(っ˘ڡ˘ς)", "( o˘◡˘o) ┌iii┐", "( ’ω’)旦~~", "( ˘▽˘)っ♨",
            "♨o(>_<)o♨", "( ・ω・)o-{{[〃]}}", "( ・ω・)⊃-[二二]", "( ・・)つ―{}@{}@{}-",
            "( ・・)つ-●●●", "(*´ー`)旦 旦(￣ω￣*)", "(*´з`)口ﾟ｡ﾟ口(・∀・ )", "( o^ ^o)且 且(´ω`*)",
            "( ￣▽￣)[] [](≧▽≦ )", "( *^^)o∀*∀o(^^* )", "( ^^)_旦~~ ~~U_(^^ )", "(*￣▽￣)旦 且(´∀`*)",
            "-●●●-ｃ(・・ )", "( ・・)つ―●○◎-", "(￣﹃￣)", "(๑ᵔ⤙ᵔ๑)",
            "(´ᵔ⤙ᵔ`)",
        ].map { Item($0) }
        // 21 items
        case .activities: return [
            "ヾ(´〇`)ﾉ♪♪♪", "ヘ(￣ω￣ヘ)", "(〜￣▽￣)〜", "〜(￣▽￣〜)",
            "ヽ(o´∀`)ﾉ♪♬", "(ﾉ≧∀≦)ﾉ", "♪ヽ(^^ヽ)♪", "♪(/_ _ )/♪",
            "♪♬((d⌒ω⌒b))♬♪", "└(￣-￣└))", "((┘￣ω￣)┘", "√(￣‥￣√)",
            "( ^^)p_____|_o____q(^^ )", "(／o^)/ °⊥ ＼(^o＼)", "!(;ﾟoﾟ)o/￣￣￣￣￣￣￣~ >ﾟ))))彡", "ヽ(^o^)ρ┳┻┳°σ(^o^)ノ",
            "(／_^)／ ● ＼(^_＼)", "\"( (≡|≡))_／ ＼_((≡|≡) )\"", "( ノ-_-)ノﾞ_□ VS □_ヾ(^-^ヽ)", "ヽ(；^ ^)ノﾞ ．．．...___〇",
            "(=O*_*)=O Q(*_*Q)", "Ю ○三 ＼(￣^￣＼)", "(˙ω˙)🎮(˙∀˙)🎮", "☆ﾐ(o*･ω･)ﾉ",
            "C= C= C= C= C=┌(;・ω・)┘", "─=≡Σ((( つ＞＜)つ", "ε=ε=ε=ε=┌(;￣▽￣)┘", "ε=ε=┌( >_<)┘",
            "C= C= C= C=┌( `ー´)┘", "ε===(っ≧ω≦)っ", "ヽ(￣д￣;)ノ=3=3=3", "。。。ミヽ(。＞＜)ノ",
            "[(－－)]..zzZ", "(－_－) zzZ", "(∪｡∪)｡｡｡zzZ", "(－ω－) zzZ",
            "(￣o￣) zzZZzzZZ", "(( _ _ ))..zzzZZ", "(￣ρ￣)..zzZZ", "(－.－)...zzz",
            "(＿ ＿*) Z z z", "(x . x) ~~zzZ",
        ].map { Item($0) }
        // 42 items
        case .travelAndPlaces: return [
            "(*・ω・)ﾉ", "(￣▽￣)ノ", "(°▽°)/", "( ´ ∀ ` )ﾉ",
            "(^-^*)/", "(＠´ー`)ﾉﾞ", "(´• ω •`)ﾉ", "( ° ∀ ° )ﾉﾞ",
            "ヾ(*'▽'*)", "＼(⌒▽⌒)", "(づ￣ ³￣)づ", "(つ≧▽≦)つ",
            "(つ✧ω✧)つ", "(づ ◕‿◕ )づ", "(⊃｡•́‿•̀｡)⊃", "(つ . •́ _ʖ •̀ .)つ",
            "(っಠ‿ಠ)っ", "(づ◡﹏◡)づ", "⊂(´• ω •`⊂)", "⊂(･ω･*⊂)",
            "(^_~)", "( ﾟｏ⌒)", "(^_-)≡☆", "(^ω~)",
            "(>ω^)", "(~人^)", "(^_-)", "( -_・)",
            "(^_<)〜☆", "(^人<)〜☆", "|･ω･)", "ﾍ(･_|",
            "|ω･)ﾉ", "ヾ(･|", "|д･)", "|_￣))",
            "__φ(．．)", "( ￣ー￣)φ__", "__φ(。。)", "__φ(．．;)",
            "ヾ( `ー´)シφ__", "__〆(￣ー￣ )",
        ].map { Item($0) }
        // 42 items
        case .objects: return [
            "( ・∀・)・・・--------☆", "(/-_・)/D・・・・・------ →", "(^ω^)ノﾞ(((((((((●～*", "( -ω-)／占~~~~~",
            "(/・・)ノ (( く ((へ", "―⊂|=0ヘ(^^ )", "○∞∞∞∞ヽ(^ー^ )", "(; ・_・)――――C",
            "(ಠ o ಠ)¤=[]:::::>", "(*＾＾)/~~~~~~~~~~◎", "￢o(￣-￣ﾒ)", "―(T_T)→",
            "((( ￣□)_／", "(ﾒ` ﾛ ´)︻デ═一", "( ´-ω･)︻┻┳══━一", "(ﾒ￣▽￣)︻┳═一",
            "✴==≡눈٩(`皿´҂)ง", "Q(`⌒´Q)", "(ノ ˘_˘)ノ ζ|||ζ ζ|||ζ ζ|||ζ", "(ﾉ≧∀≦)ﾉ ‥…━━━★",
            "(ﾉ>ω<)ﾉ :｡･:*:･ﾟ’★,｡･:*:･ﾟ’☆", "(ノ°∀°)ノ⌒･*:.｡. .｡.:*･゜ﾟ･*☆", "╰( ͡° ͜ʖ ͡° )つ──☆*:・ﾟ", "(＃￣□￣)o━∈・・━━━━☆",
            "(⊃｡•́‿•̀｡)⊃━✿✿✿✿✿✿", "(∩ᄑ_ᄑ)⊃━☆ﾟ*･｡*･:≡( ε:)", "(/￣ー￣)/~~☆’.･.･:★’.･.･:☆", "(∩` ﾛ ´)⊃━炎炎炎炎炎",
            "(*￣ii￣)", "(￣ﾊ￣*)", "\\(￣ﾊ￣)", "(＾་།＾)",
            "(＾〃＾)", "(￣ ¨ヽ￣)", "(￣ ;￣)", "(￣ ;;￣)",
        ].map { Item($0) }
        // 36 items
        case .symbols: return [
            "( ͡° ͜ʖ ͡°)", "( ͡° ʖ̯ ͡°)", "( ͠° ͟ʖ ͡°)", "( ͡ᵔ ͜ʖ ͡ᵔ)",
            "( . •́ _ʖ •̀ .)", "( ఠ ͟ʖ ఠ)", "( ͡ಠ ʖ̯ ͡ಠ)", "( ಠ ʖ̯ ಠ)",
            "( ಠ ͜ʖ ಠ)", "( ಥ ʖ̯ ಥ)", "( ͡• ͜ʖ ͡• )", "( ･ิ ͜ʖ ･ิ)",
            "( ͡ ͜ʖ ͡ )", "(≖ ͜ʖ≖)", "(ʘ ʖ̯ ʘ)", "(ʘ ͟ʖ ʘ)",
            "(ʘ ͜ʖ ʘ)", "(;´༎ຶٹ༎ຶ`)", "٩(ˊ〇ˋ*)و", "(￣^￣)ゞ",
            "(－‸ლ)", "(╯°益°)╯彡┻━┻", "(╮°-°)╮┳━━┳ ( ╯°□°)╯ ┻━━┻", "┬─┬ノ( º _ ºノ)",
            "(oT-T)尸", "[̲̅$̲̅(̲̅ ͡° ͜ʖ ͡°̲̅)̲̅$̲̅]", "(ಠ_ಠ)", "౦０o ｡ (‾́。‾́ )y~~",
            "(x(x_(x_x(O_o)x_x)_x)x)", "( ･ω･)☞", "(⌐■_■)", "(◕‿◕✿)",
            "( ￣.)o- 【 TV 】", "｀、ヽ｀ヽ｀、ヽ(ノ＞＜)ノ ｀、ヽ｀☂ヽ｀、ヽ", "‿︵‿︵‿︵‿ヽ(°□° )ノ︵‿︵‿︵‿︵", "( • )( • )ԅ(≖‿≖ԅ)",
            "( ＾▽＾)っ✂╰⋃╯", "〜〜(／￣▽)／ 〜ф", "ଘ(੭ˊᵕˋ)੭* ੈ✩‧₊˚", "ଘ(੭ˊ꒳​ˋ)੭✧",
            "_(:3 」∠)_", "∠( ᐛ 」∠)_", "ヽ༼ຈل͜ຈ༽ﾉ", "༼ つ ◕_◕ ༽つ",
            "＼(^o^)／", "＿|￣|○", "／人◕ ‿‿ ◕人＼",
        ].map { Item($0) }
        // 47 items
        case .flags: return [
            "ヾ(・ω・)メ(・ω・)ノ", "ヽ(∀° )人( °∀)ノ", "ヽ( ⌒o⌒)人(⌒-⌒ )ﾉ", "(*^ω^)八(⌒▽⌒)八(-‿‿- )ヽ",
            "＼(＾∀＾)メ(＾∀＾)ノ", "ヾ(￣ー￣(≧ω≦*)ゝ", "ヽ( ⌒ω⌒)人(=^‥^= )ﾉ", "ヽ(≧◡≦)八(o^ ^o)ノ",
            "(*・∀・)爻(・∀・*)", "｡*:☆(・ω・人・ω・)｡:゜☆｡", "o(^^o)(o^^o)(o^^o)(o^^)o", "(((￣(￣(￣▽￣)￣)￣)))",
            "(°(°ω(°ω°(☆ω☆)°ω°)ω°)°)", "ヾ(・ω・`)ノヾ(´・ω・)ノ゛", "Ψ( `∀)(∀´ )Ψ", "(っ˘▽˘)(˘▽˘)˘▽˘ς)",
            "ヽ( ･∀･)ﾉ_θ彡☆Σ(ノ `Д´)ノ", "(*´∇`)┌θ☆(ﾉ>_<)ﾉ", "( ￣ω￣)ノﾞ⌒☆ﾐ(o _ _)o", "(*`0´)θ☆(メ°皿°)ﾉ",
            "(o¬‿¬o )...☆ﾐ(*x_x)", "(╬￣皿￣)=○＃(￣#)３￣)", "(; -_-)――――――C<―_-)", "＜( ￣︿￣)︵θ︵θ︵☆(＞口＜－)",
            "(￣ε(#￣)☆╰╮o(￣▽￣///)", "ヽ(>_<ヽ) ―⊂|=0ヘ(^‿^ )", "ヘ(>_<ヘ) ￢o(￣‿￣ﾒ)", ",,((( ￣□)_／ ＼_(○￣ ))),,",
            "(҂` ﾛ ´)︻デ═一 ＼(º □ º l|l)/", "(╯°Д°)╯︵ /(.□ . ＼)", "(¬_¬'')ԅ(￣ε￣ԅ)", "/( .□.)＼ ︵╰(°益°)╯︵ /(.□. /)",
        ].map { Item($0) }
        // 32 items
        }
    }
    private static func emojiItems(for category: EmojiCategory) -> [Item] {
        switch category {
        case .frequentlyUsed: return [
        Item("❤️"), Item("😏"), Item("😭"), Item("😳"), Item("🤷"), Item("😑"), Item("😀"), Item("🥺"),
        Item("😌"), Item("👌"), Item("😩"), Item("👍"), Item("🙈"), Item("😴"), Item("😃"), Item("😅"),
        Item("😛"), Item("😉"), Item("💕"), Item("✌️"), Item("😎"), Item("😁"), Item("😂"), Item("😜"),
        Item("😂"), Item("😊"), Item("😔"), Item("😉"), Item("🎶"), Item("😋"), Item("😁"), Item("🤣"),
        Item("😍"), Item("😘"), Item("😁"), Item("😌"), Item("👀"), Item("👋"), Item("😆"), Item("🥲"),
        Item("🫶"), Item("🤍"), Item("💖"), Item("✨"), Item("🔥"),
        ]
        case .smileysAndPeople: return [
        Item("😀"), Item("😃"), Item("😄"), Item("😁"), Item("😆"), Item("😅"), Item("🤣"), Item("😂"),
        Item("🙂"), Item("🙃"), Item("🫠"), Item("😉"), Item("😊"), Item("😇"), Item("🥰"),
        Item("😍"), Item("🤩"), Item("😘"), Item("😗"), Item("☺️"), Item("😚"), Item("😙"), Item("🥲"),
        Item("😋"), Item("😛"), Item("😜"), Item("🤪"), Item("😝"), Item("🤑"), Item("🤗"), Item("🤭"),
        Item("🫢"), Item("🫣"), Item("🤫"), Item("🤔"), Item("🫡"), Item("🤐"), Item("🤨"), Item("😐"),
        Item("😑"), Item("😶"), Item("🫥"), Item("😶‍🌫️"), Item("😏"), Item("😒"), Item("🙄"), Item("😬"),
        Item("😮‍💨"), Item("🤥"), Item("🫨"), Item("🙂‍↔️"), Item("🙂‍↕️"), Item("😌"), Item("😔"), Item("😪"),
        Item("🤤"), Item("😴"), Item("🫩"), Item("😷"), Item("🤒"), Item("🤕"), Item("🤢"), Item("🤮"),
        Item("🤧"), Item("🥵"), Item("🥶"), Item("🥴"), Item("😵"), Item("😵‍💫"), Item("🤯"), Item("🤠"),
        Item("🥳"), Item("🥸"), Item("😎"), Item("🤓"), Item("🧐"), Item("😕"), Item("🫤"), Item("😟"),
        Item("🙁"), Item("☹️"), Item("😮"), Item("😯"), Item("😲"), Item("😳"), Item("🫪"), Item("🥺"),
        Item("🥹"), Item("😦"), Item("😧"), Item("😨"), Item("😰"), Item("😥"), Item("😢"), Item("😭"),
        Item("😱"), Item("😖"), Item("😣"), Item("😞"), Item("😓"), Item("😩"), Item("😫"), Item("🥱"),
        Item("😤"), Item("😡"), Item("😠"), Item("🤬"), Item("😈"), Item("👿"), Item("💀"), Item("☠️"),
        Item("💩"), Item("🤡"), Item("👹"), Item("👺"), Item("👻"), Item("👽"), Item("👾"), Item("🤖"),
        Item("😺"), Item("😸"), Item("😹"), Item("😻"), Item("😼"), Item("😽"), Item("🙀"), Item("😿"),
        Item("😾"), Item("🙈"), Item("🙉"), Item("🙊"), Item("💌"), Item("💘"), Item("💝"), Item("💖"),
        Item("💗"), Item("💓"), Item("💞"), Item("💕"), Item("💟"), Item("❣️"), Item("💔"), Item("❤️‍🔥"),
        Item("❤️‍🩹"), Item("❤️"), Item("🩷"), Item("🧡"), Item("💛"), Item("💚"), Item("💙"), Item("🩵"),
        Item("💜"), Item("🤎"), Item("🖤"), Item("🩶"), Item("🤍"), Item("💋"), Item("💯"), Item("💢"),
        Item("🫯"), Item("💥"), Item("💫"), Item("💦"), Item("💨"), Item("🕳️"), Item("💬"), Item("👁️‍🗨️"),
        Item("🗨️"), Item("🗯️"), Item("💭"), Item("💤"), Item("👋"), Item("👋🏻"), Item("👋🏼"), Item("👋🏽"),
        Item("👋🏾"), Item("👋🏿"), Item("🤚"), Item("🤚🏻"), Item("🤚🏼"), Item("🤚🏽"), Item("🤚🏾"), Item("🤚🏿"),
        Item("🖐️"), Item("🖐🏻"), Item("🖐🏼"), Item("🖐🏽"), Item("🖐🏾"), Item("🖐🏿"), Item("✋"), Item("✋🏻"),
        Item("✋🏼"), Item("✋🏽"), Item("✋🏾"), Item("✋🏿"), Item("🖖"), Item("🖖🏻"), Item("🖖🏼"), Item("🖖🏽"),
        Item("🖖🏾"), Item("🖖🏿"), Item("🫱"), Item("🫱🏻"), Item("🫱🏼"), Item("🫱🏽"), Item("🫱🏾"), Item("🫱🏿"),
        Item("🫲"), Item("🫲🏻"), Item("🫲🏼"), Item("🫲🏽"), Item("🫲🏾"), Item("🫲🏿"), Item("🫳"), Item("🫳🏻"),
        Item("🫳🏼"), Item("🫳🏽"), Item("🫳🏾"), Item("🫳🏿"), Item("🫴"), Item("🫴🏻"), Item("🫴🏼"), Item("🫴🏽"),
        Item("🫴🏾"), Item("🫴🏿"), Item("🫷"), Item("🫷🏻"), Item("🫷🏼"), Item("🫷🏽"), Item("🫷🏾"), Item("🫷🏿"),
        Item("🫸"), Item("🫸🏻"), Item("🫸🏼"), Item("🫸🏽"), Item("🫸🏾"), Item("🫸🏿"), Item("👌"), Item("👌🏻"),
        Item("👌🏼"), Item("👌🏽"), Item("👌🏾"), Item("👌🏿"), Item("🤌"), Item("🤌🏻"), Item("🤌🏼"), Item("🤌🏽"),
        Item("🤌🏾"), Item("🤌🏿"), Item("🤏"), Item("🤏🏻"), Item("🤏🏼"), Item("🤏🏽"), Item("🤏🏾"), Item("🤏🏿"),
        Item("✌️"), Item("✌🏻"), Item("✌🏼"), Item("✌🏽"), Item("✌🏾"), Item("✌🏿"), Item("🤞"), Item("🤞🏻"),
        Item("🤞🏼"), Item("🤞🏽"), Item("🤞🏾"), Item("🤞🏿"), Item("🫰"), Item("🫰🏻"), Item("🫰🏼"), Item("🫰🏽"),
        Item("🫰🏾"), Item("🫰🏿"), Item("🤟"), Item("🤟🏻"), Item("🤟🏼"), Item("🤟🏽"), Item("🤟🏾"), Item("🤟🏿"),
        Item("🤘"), Item("🤘🏻"), Item("🤘🏼"), Item("🤘🏽"), Item("🤘🏾"), Item("🤘🏿"), Item("🤙"), Item("🤙🏻"),
        Item("🤙🏼"), Item("🤙🏽"), Item("🤙🏾"), Item("🤙🏿"), Item("👈"), Item("👈🏻"), Item("👈🏼"), Item("👈🏽"),
        Item("👈🏾"), Item("👈🏿"), Item("👉"), Item("👉🏻"), Item("👉🏼"), Item("👉🏽"), Item("👉🏾"), Item("👉🏿"),
        Item("👆"), Item("👆🏻"), Item("👆🏼"), Item("👆🏽"), Item("👆🏾"), Item("👆🏿"), Item("🖕"), Item("🖕🏻"),
        Item("🖕🏼"), Item("🖕🏽"), Item("🖕🏾"), Item("🖕🏿"), Item("👇"), Item("👇🏻"), Item("👇🏼"), Item("👇🏽"),
        Item("👇🏾"), Item("👇🏿"), Item("☝️"), Item("☝🏻"), Item("☝🏼"), Item("☝🏽"), Item("☝🏾"), Item("☝🏿"),
        Item("🫵"), Item("🫵🏻"), Item("🫵🏼"), Item("🫵🏽"), Item("🫵🏾"), Item("🫵🏿"), Item("👍"), Item("👍🏻"),
        Item("👍🏼"), Item("👍🏽"), Item("👍🏾"), Item("👍🏿"), Item("👎"), Item("👎🏻"), Item("👎🏼"), Item("👎🏽"),
        Item("👎🏾"), Item("👎🏿"),
        Item("✊"), Item("✊🏻"),
        Item("✊🏼"), Item("✊🏽"), Item("✊🏾"), Item("✊🏿"), Item("👊"), Item("👊🏻"), Item("👊🏼"), Item("👊🏽"),
        Item("👊🏾"), Item("👊🏿"), Item("🤛"), Item("🤛🏻"), Item("🤛🏼"), Item("🤛🏽"), Item("🤛🏾"), Item("🤛🏿"),
        Item("🤜"), Item("🤜🏻"), Item("🤜🏼"), Item("🤜🏽"), Item("🤜🏾"), Item("🤜🏿"), Item("👏"), Item("👏🏻"),
        Item("👏🏼"), Item("👏🏽"), Item("👏🏾"), Item("👏🏿"), Item("🙌"), Item("🙌🏻"), Item("🙌🏼"), Item("🙌🏽"),
        Item("🙌🏾"), Item("🙌🏿"), Item("🫶"), Item("🫶🏻"), Item("🫶🏼"), Item("🫶🏽"), Item("🫶🏾"), Item("🫶🏿"),
        Item("👐"), Item("👐🏻"), Item("👐🏼"), Item("👐🏽"), Item("👐🏾"), Item("👐🏿"), Item("🤲"), Item("🤲🏻"),
        Item("🤲🏼"), Item("🤲🏽"), Item("🤲🏾"), Item("🤲🏿"), Item("🤝"), Item("🤝🏻"), Item("🤝🏼"), Item("🤝🏽"),
        Item("🤝🏾"), Item("🤝🏿"), Item("🫱🏻‍🫲🏼"), Item("🫱🏻‍🫲🏽"), Item("🫱🏻‍🫲🏾"), Item("🫱🏻‍🫲🏿"), Item("🫱🏼‍🫲🏻"), Item("🫱🏼‍🫲🏽"),
        Item("🫱🏼‍🫲🏾"), Item("🫱🏼‍🫲🏿"), Item("🫱🏽‍🫲🏻"), Item("🫱🏽‍🫲🏼"), Item("🫱🏽‍🫲🏾"), Item("🫱🏽‍🫲🏿"), Item("🫱🏾‍🫲🏻"), Item("🫱🏾‍🫲🏼"),
        Item("🫱🏾‍🫲🏽"), Item("🫱🏾‍🫲🏿"), Item("🫱🏿‍🫲🏻"), Item("🫱🏿‍🫲🏼"), Item("🫱🏿‍🫲🏽"), Item("🫱🏿‍🫲🏾"), Item("🙏"), Item("🙏🏻"),
        Item("🙏🏼"), Item("🙏🏽"), Item("🙏🏾"), Item("🙏🏿"), Item("✍️"), Item("✍🏻"), Item("✍🏼"), Item("✍🏽"),
        Item("✍🏾"), Item("✍🏿"), Item("💅"), Item("💅🏻"), Item("💅🏼"), Item("💅🏽"), Item("💅🏾"), Item("💅🏿"),
        Item("🤳"), Item("🤳🏻"), Item("🤳🏼"), Item("🤳🏽"), Item("🤳🏾"), Item("🤳🏿"), Item("💪"), Item("💪🏻"),
        Item("💪🏼"), Item("💪🏽"), Item("💪🏾"), Item("💪🏿"), Item("🦾"), Item("🦿"), Item("🦵"), Item("🦵🏻"),
        Item("🦵🏼"), Item("🦵🏽"), Item("🦵🏾"), Item("🦵🏿"), Item("🦶"), Item("🦶🏻"), Item("🦶🏼"), Item("🦶🏽"),
        Item("🦶🏾"), Item("🦶🏿"), Item("👂"), Item("👂🏻"), Item("👂🏼"), Item("👂🏽"), Item("👂🏾"), Item("👂🏿"),
        Item("🦻"), Item("🦻🏻"), Item("🦻🏼"), Item("🦻🏽"), Item("🦻🏾"), Item("🦻🏿"), Item("👃"), Item("👃🏻"),
        Item("👃🏼"), Item("👃🏽"), Item("👃🏾"), Item("👃🏿"), Item("🧠"), Item("🫀"), Item("🫁"), Item("🦷"),
        Item("🦴"), Item("👀"), Item("👁️"), Item("👅"), Item("👄"), Item("🫦"), Item("👶"), Item("👶🏻"),
        Item("👶🏼"), Item("👶🏽"), Item("👶🏾"), Item("👶🏿"), Item("🧒"), Item("🧒🏻"), Item("🧒🏼"), Item("🧒🏽"),
        Item("🧒🏾"), Item("🧒🏿"), Item("👦"), Item("👦🏻"), Item("👦🏼"), Item("👦🏽"), Item("👦🏾"), Item("👦🏿"),
        Item("👧"), Item("👧🏻"), Item("👧🏼"), Item("👧🏽"), Item("👧🏾"), Item("👧🏿"), Item("🧑"), Item("🧑🏻"),
        Item("🧑🏼"), Item("🧑🏽"), Item("🧑🏾"), Item("🧑🏿"), Item("👱"), Item("👱🏻"), Item("👱🏼"), Item("👱🏽"),
        Item("👱🏾"), Item("👱🏿"), Item("👨"), Item("👨🏻"), Item("👨🏼"), Item("👨🏽"), Item("👨🏾"), Item("👨🏿"),
        Item("🧔"), Item("🧔🏻"), Item("🧔🏼"), Item("🧔🏽"), Item("🧔🏾"), Item("🧔🏿"), Item("🧔‍♂️"), Item("🧔🏻‍♂️"),
        Item("🧔🏼‍♂️"), Item("🧔🏽‍♂️"), Item("🧔🏾‍♂️"), Item("🧔🏿‍♂️"), Item("🧔‍♀️"), Item("🧔🏻‍♀️"), Item("🧔🏼‍♀️"), Item("🧔🏽‍♀️"),
        Item("🧔🏾‍♀️"), Item("🧔🏿‍♀️"), Item("👨‍🦰"), Item("👨🏻‍🦰"), Item("👨🏼‍🦰"), Item("👨🏽‍🦰"), Item("👨🏾‍🦰"), Item("👨🏿‍🦰"),
        Item("👨‍🦱"), Item("👨🏻‍🦱"), Item("👨🏼‍🦱"), Item("👨🏽‍🦱"), Item("👨🏾‍🦱"), Item("👨🏿‍🦱"), Item("👨‍🦳"), Item("👨🏻‍🦳"),
        Item("👨🏼‍🦳"), Item("👨🏽‍🦳"), Item("👨🏾‍🦳"), Item("👨🏿‍🦳"), Item("👨‍🦲"), Item("👨🏻‍🦲"), Item("👨🏼‍🦲"), Item("👨🏽‍🦲"),
        Item("👨🏾‍🦲"), Item("👨🏿‍🦲"), Item("👩"), Item("👩🏻"), Item("👩🏼"), Item("👩🏽"), Item("👩🏾"), Item("👩🏿"),
        Item("👩‍🦰"), Item("👩🏻‍🦰"), Item("👩🏼‍🦰"), Item("👩🏽‍🦰"), Item("👩🏾‍🦰"), Item("👩🏿‍🦰"), Item("🧑‍🦰"), Item("🧑🏻‍🦰"),
        Item("🧑🏼‍🦰"), Item("🧑🏽‍🦰"), Item("🧑🏾‍🦰"), Item("🧑🏿‍🦰"), Item("👩‍🦱"), Item("👩🏻‍🦱"), Item("👩🏼‍🦱"), Item("👩🏽‍🦱"),
        Item("👩🏾‍🦱"), Item("👩🏿‍🦱"), Item("🧑‍🦱"), Item("🧑🏻‍🦱"), Item("🧑🏼‍🦱"), Item("🧑🏽‍🦱"), Item("🧑🏾‍🦱"), Item("🧑🏿‍🦱"),
        Item("👩‍🦳"), Item("👩🏻‍🦳"), Item("👩🏼‍🦳"), Item("👩🏽‍🦳"), Item("👩🏾‍🦳"), Item("👩🏿‍🦳"), Item("🧑‍🦳"), Item("🧑🏻‍🦳"),
        Item("🧑🏼‍🦳"), Item("🧑🏽‍🦳"), Item("🧑🏾‍🦳"), Item("🧑🏿‍🦳"), Item("👩‍🦲"), Item("👩🏻‍🦲"), Item("👩🏼‍🦲"), Item("👩🏽‍🦲"),
        Item("👩🏾‍🦲"), Item("👩🏿‍🦲"), Item("🧑‍🦲"), Item("🧑🏻‍🦲"), Item("🧑🏼‍🦲"), Item("🧑🏽‍🦲"), Item("🧑🏾‍🦲"), Item("🧑🏿‍🦲"),
        Item("👱‍♀️"), Item("👱🏻‍♀️"), Item("👱🏼‍♀️"), Item("👱🏽‍♀️"), Item("👱🏾‍♀️"), Item("👱🏿‍♀️"), Item("👱‍♂️"), Item("👱🏻‍♂️"),
        Item("👱🏼‍♂️"), Item("👱🏽‍♂️"), Item("👱🏾‍♂️"), Item("👱🏿‍♂️"), Item("🧓"), Item("🧓🏻"), Item("🧓🏼"), Item("🧓🏽"),
        Item("🧓🏾"), Item("🧓🏿"), Item("👴"), Item("👴🏻"), Item("👴🏼"), Item("👴🏽"), Item("👴🏾"), Item("👴🏿"),
        Item("👵"), Item("👵🏻"), Item("👵🏼"), Item("👵🏽"), Item("👵🏾"), Item("👵🏿"), Item("🙍"), Item("🙍🏻"),
        Item("🙍🏼"), Item("🙍🏽"), Item("🙍🏾"), Item("🙍🏿"), Item("🙍‍♂️"), Item("🙍🏻‍♂️"), Item("🙍🏼‍♂️"), Item("🙍🏽‍♂️"),
        Item("🙍🏾‍♂️"), Item("🙍🏿‍♂️"), Item("🙍‍♀️"), Item("🙍🏻‍♀️"), Item("🙍🏼‍♀️"), Item("🙍🏽‍♀️"), Item("🙍🏾‍♀️"), Item("🙍🏿‍♀️"),
        Item("🙎"), Item("🙎🏻"), Item("🙎🏼"), Item("🙎🏽"), Item("🙎🏾"), Item("🙎🏿"), Item("🙎‍♂️"), Item("🙎🏻‍♂️"),
        Item("🙎🏼‍♂️"), Item("🙎🏽‍♂️"), Item("🙎🏾‍♂️"), Item("🙎🏿‍♂️"), Item("🙎‍♀️"), Item("🙎🏻‍♀️"), Item("🙎🏼‍♀️"), Item("🙎🏽‍♀️"),
        Item("🙎🏾‍♀️"), Item("🙎🏿‍♀️"), Item("🙅"), Item("🙅🏻"), Item("🙅🏼"), Item("🙅🏽"), Item("🙅🏾"), Item("🙅🏿"),
        Item("🙅‍♂️"), Item("🙅🏻‍♂️"), Item("🙅🏼‍♂️"), Item("🙅🏽‍♂️"), Item("🙅🏾‍♂️"), Item("🙅🏿‍♂️"), Item("🙅‍♀️"), Item("🙅🏻‍♀️"),
        Item("🙅🏼‍♀️"), Item("🙅🏽‍♀️"), Item("🙅🏾‍♀️"), Item("🙅🏿‍♀️"), Item("🙆"), Item("🙆🏻"), Item("🙆🏼"), Item("🙆🏽"),
        Item("🙆🏾"), Item("🙆🏿"), Item("🙆‍♂️"), Item("🙆🏻‍♂️"), Item("🙆🏼‍♂️"), Item("🙆🏽‍♂️"), Item("🙆🏾‍♂️"), Item("🙆🏿‍♂️"),
        Item("🙆‍♀️"), Item("🙆🏻‍♀️"), Item("🙆🏼‍♀️"), Item("🙆🏽‍♀️"), Item("🙆🏾‍♀️"), Item("🙆🏿‍♀️"), Item("💁"), Item("💁🏻"),
        Item("💁🏼"), Item("💁🏽"), Item("💁🏾"), Item("💁🏿"), Item("💁‍♂️"), Item("💁🏻‍♂️"), Item("💁🏼‍♂️"), Item("💁🏽‍♂️"),
        Item("💁🏾‍♂️"), Item("💁🏿‍♂️"), Item("💁‍♀️"), Item("💁🏻‍♀️"), Item("💁🏼‍♀️"), Item("💁🏽‍♀️"), Item("💁🏾‍♀️"), Item("💁🏿‍♀️"),
        Item("🙋"), Item("🙋🏻"), Item("🙋🏼"), Item("🙋🏽"), Item("🙋🏾"), Item("🙋🏿"), Item("🙋‍♂️"), Item("🙋🏻‍♂️"),
        Item("🙋🏼‍♂️"), Item("🙋🏽‍♂️"), Item("🙋🏾‍♂️"), Item("🙋🏿‍♂️"), Item("🙋‍♀️"), Item("🙋🏻‍♀️"), Item("🙋🏼‍♀️"), Item("🙋🏽‍♀️"),
        Item("🙋🏾‍♀️"), Item("🙋🏿‍♀️"), Item("🧏"), Item("🧏🏻"), Item("🧏🏼"), Item("🧏🏽"), Item("🧏🏾"), Item("🧏🏿"),
        Item("🧏‍♂️"), Item("🧏🏻‍♂️"), Item("🧏🏼‍♂️"), Item("🧏🏽‍♂️"), Item("🧏🏾‍♂️"), Item("🧏🏿‍♂️"), Item("🧏‍♀️"), Item("🧏🏻‍♀️"),
        Item("🧏🏼‍♀️"), Item("🧏🏽‍♀️"), Item("🧏🏾‍♀️"), Item("🧏🏿‍♀️"), Item("🙇"), Item("🙇🏻"), Item("🙇🏼"), Item("🙇🏽"),
        Item("🙇🏾"), Item("🙇🏿"), Item("🙇‍♂️"), Item("🙇🏻‍♂️"), Item("🙇🏼‍♂️"), Item("🙇🏽‍♂️"), Item("🙇🏾‍♂️"), Item("🙇🏿‍♂️"),
        Item("🙇‍♀️"), Item("🙇🏻‍♀️"), Item("🙇🏼‍♀️"), Item("🙇🏽‍♀️"), Item("🙇🏾‍♀️"), Item("🙇🏿‍♀️"), Item("🤦"), Item("🤦🏻"),
        Item("🤦🏼"), Item("🤦🏽"), Item("🤦🏾"), Item("🤦🏿"), Item("🤦‍♂️"), Item("🤦🏻‍♂️"), Item("🤦🏼‍♂️"), Item("🤦🏽‍♂️"),
        Item("🤦🏾‍♂️"), Item("🤦🏿‍♂️"), Item("🤦‍♀️"), Item("🤦🏻‍♀️"), Item("🤦🏼‍♀️"), Item("🤦🏽‍♀️"), Item("🤦🏾‍♀️"), Item("🤦🏿‍♀️"),
        Item("🤷"), Item("🤷🏻"), Item("🤷🏼"), Item("🤷🏽"), Item("🤷🏾"), Item("🤷🏿"), Item("🤷‍♂️"), Item("🤷🏻‍♂️"),
        Item("🤷🏼‍♂️"), Item("🤷🏽‍♂️"), Item("🤷🏾‍♂️"), Item("🤷🏿‍♂️"), Item("🤷‍♀️"), Item("🤷🏻‍♀️"), Item("🤷🏼‍♀️"), Item("🤷🏽‍♀️"),
        Item("🤷🏾‍♀️"), Item("🤷🏿‍♀️"), Item("🧑‍⚕️"), Item("🧑🏻‍⚕️"), Item("🧑🏼‍⚕️"), Item("🧑🏽‍⚕️"), Item("🧑🏾‍⚕️"), Item("🧑🏿‍⚕️"),
        Item("👨‍⚕️"), Item("👨🏻‍⚕️"), Item("👨🏼‍⚕️"), Item("👨🏽‍⚕️"), Item("👨🏾‍⚕️"), Item("👨🏿‍⚕️"), Item("👩‍⚕️"), Item("👩🏻‍⚕️"),
        Item("👩🏼‍⚕️"), Item("👩🏽‍⚕️"), Item("👩🏾‍⚕️"), Item("👩🏿‍⚕️"), Item("🧑‍🎓"), Item("🧑🏻‍🎓"), Item("🧑🏼‍🎓"), Item("🧑🏽‍🎓"),
        Item("🧑🏾‍🎓"), Item("🧑🏿‍🎓"), Item("👨‍🎓"), Item("👨🏻‍🎓"), Item("👨🏼‍🎓"), Item("👨🏽‍🎓"), Item("👨🏾‍🎓"), Item("👨🏿‍🎓"),
        Item("👩‍🎓"), Item("👩🏻‍🎓"), Item("👩🏼‍🎓"), Item("👩🏽‍🎓"), Item("👩🏾‍🎓"), Item("👩🏿‍🎓"), Item("🧑‍🏫"), Item("🧑🏻‍🏫"),
        Item("🧑🏼‍🏫"), Item("🧑🏽‍🏫"), Item("🧑🏾‍🏫"), Item("🧑🏿‍🏫"), Item("👨‍🏫"), Item("👨🏻‍🏫"), Item("👨🏼‍🏫"), Item("👨🏽‍🏫"),
        Item("👨🏾‍🏫"), Item("👨🏿‍🏫"), Item("👩‍🏫"), Item("👩🏻‍🏫"), Item("👩🏼‍🏫"), Item("👩🏽‍🏫"), Item("👩🏾‍🏫"), Item("👩🏿‍🏫"),
        Item("🧑‍⚖️"), Item("🧑🏻‍⚖️"), Item("🧑🏼‍⚖️"), Item("🧑🏽‍⚖️"), Item("🧑🏾‍⚖️"), Item("🧑🏿‍⚖️"), Item("👨‍⚖️"), Item("👨🏻‍⚖️"),
        Item("👨🏼‍⚖️"), Item("👨🏽‍⚖️"), Item("👨🏾‍⚖️"), Item("👨🏿‍⚖️"), Item("👩‍⚖️"), Item("👩🏻‍⚖️"), Item("👩🏼‍⚖️"), Item("👩🏽‍⚖️"),
        Item("👩🏾‍⚖️"), Item("👩🏿‍⚖️"), Item("🧑‍🌾"), Item("🧑🏻‍🌾"), Item("🧑🏼‍🌾"), Item("🧑🏽‍🌾"), Item("🧑🏾‍🌾"), Item("🧑🏿‍🌾"),
        Item("👨‍🌾"), Item("👨🏻‍🌾"), Item("👨🏼‍🌾"), Item("👨🏽‍🌾"), Item("👨🏾‍🌾"), Item("👨🏿‍🌾"), Item("👩‍🌾"), Item("👩🏻‍🌾"),
        Item("👩🏼‍🌾"), Item("👩🏽‍🌾"), Item("👩🏾‍🌾"), Item("👩🏿‍🌾"), Item("🧑‍🍳"), Item("🧑🏻‍🍳"), Item("🧑🏼‍🍳"), Item("🧑🏽‍🍳"),
        Item("🧑🏾‍🍳"), Item("🧑🏿‍🍳"), Item("👨‍🍳"), Item("👨🏻‍🍳"), Item("👨🏼‍🍳"), Item("👨🏽‍🍳"), Item("👨🏾‍🍳"), Item("👨🏿‍🍳"),
        Item("👩‍🍳"), Item("👩🏻‍🍳"), Item("👩🏼‍🍳"), Item("👩🏽‍🍳"), Item("👩🏾‍🍳"), Item("👩🏿‍🍳"), Item("🧑‍🔧"), Item("🧑🏻‍🔧"),
        Item("🧑🏼‍🔧"), Item("🧑🏽‍🔧"), Item("🧑🏾‍🔧"), Item("🧑🏿‍🔧"), Item("👨‍🔧"), Item("👨🏻‍🔧"), Item("👨🏼‍🔧"), Item("👨🏽‍🔧"),
        Item("👨🏾‍🔧"), Item("👨🏿‍🔧"), Item("👩‍🔧"), Item("👩🏻‍🔧"), Item("👩🏼‍🔧"), Item("👩🏽‍🔧"), Item("👩🏾‍🔧"), Item("👩🏿‍🔧"),
        Item("🧑‍🏭"), Item("🧑🏻‍🏭"), Item("🧑🏼‍🏭"), Item("🧑🏽‍🏭"), Item("🧑🏾‍🏭"), Item("🧑🏿‍🏭"), Item("👨‍🏭"), Item("👨🏻‍🏭"),
        Item("👨🏼‍🏭"), Item("👨🏽‍🏭"), Item("👨🏾‍🏭"), Item("👨🏿‍🏭"), Item("👩‍🏭"), Item("👩🏻‍🏭"), Item("👩🏼‍🏭"), Item("👩🏽‍🏭"),
        Item("👩🏾‍🏭"), Item("👩🏿‍🏭"), Item("🧑‍💼"), Item("🧑🏻‍💼"), Item("🧑🏼‍💼"), Item("🧑🏽‍💼"), Item("🧑🏾‍💼"), Item("🧑🏿‍💼"),
        Item("👨‍💼"), Item("👨🏻‍💼"), Item("👨🏼‍💼"), Item("👨🏽‍💼"), Item("👨🏾‍💼"), Item("👨🏿‍💼"), Item("👩‍💼"), Item("👩🏻‍💼"),
        Item("👩🏼‍💼"), Item("👩🏽‍💼"), Item("👩🏾‍💼"), Item("👩🏿‍💼"), Item("🧑‍🔬"), Item("🧑🏻‍🔬"), Item("🧑🏼‍🔬"), Item("🧑🏽‍🔬"),
        Item("🧑🏾‍🔬"), Item("🧑🏿‍🔬"), Item("👨‍🔬"), Item("👨🏻‍🔬"), Item("👨🏼‍🔬"), Item("👨🏽‍🔬"), Item("👨🏾‍🔬"), Item("👨🏿‍🔬"),
        Item("👩‍🔬"), Item("👩🏻‍🔬"), Item("👩🏼‍🔬"), Item("👩🏽‍🔬"), Item("👩🏾‍🔬"), Item("👩🏿‍🔬"), Item("🧑‍💻"), Item("🧑🏻‍💻"),
        Item("🧑🏼‍💻"), Item("🧑🏽‍💻"), Item("🧑🏾‍💻"), Item("🧑🏿‍💻"), Item("👨‍💻"), Item("👨🏻‍💻"), Item("👨🏼‍💻"), Item("👨🏽‍💻"),
        Item("👨🏾‍💻"), Item("👨🏿‍💻"), Item("👩‍💻"), Item("👩🏻‍💻"), Item("👩🏼‍💻"), Item("👩🏽‍💻"), Item("👩🏾‍💻"), Item("👩🏿‍💻"),
        Item("🧑‍🎤"), Item("🧑🏻‍🎤"), Item("🧑🏼‍🎤"), Item("🧑🏽‍🎤"), Item("🧑🏾‍🎤"), Item("🧑🏿‍🎤"), Item("👨‍🎤"), Item("👨🏻‍🎤"),
        Item("👨🏼‍🎤"), Item("👨🏽‍🎤"), Item("👨🏾‍🎤"), Item("👨🏿‍🎤"), Item("👩‍🎤"), Item("👩🏻‍🎤"), Item("👩🏼‍🎤"), Item("👩🏽‍🎤"),
        Item("👩🏾‍🎤"), Item("👩🏿‍🎤"), Item("🧑‍🎨"), Item("🧑🏻‍🎨"), Item("🧑🏼‍🎨"), Item("🧑🏽‍🎨"), Item("🧑🏾‍🎨"), Item("🧑🏿‍🎨"),
        Item("👨‍🎨"), Item("👨🏻‍🎨"), Item("👨🏼‍🎨"), Item("👨🏽‍🎨"), Item("👨🏾‍🎨"), Item("👨🏿‍🎨"), Item("👩‍🎨"), Item("👩🏻‍🎨"),
        Item("👩🏼‍🎨"), Item("👩🏽‍🎨"), Item("👩🏾‍🎨"), Item("👩🏿‍🎨"), Item("🧑‍✈️"), Item("🧑🏻‍✈️"), Item("🧑🏼‍✈️"), Item("🧑🏽‍✈️"),
        Item("🧑🏾‍✈️"), Item("🧑🏿‍✈️"), Item("👨‍✈️"), Item("👨🏻‍✈️"), Item("👨🏼‍✈️"), Item("👨🏽‍✈️"), Item("👨🏾‍✈️"), Item("👨🏿‍✈️"),
        Item("👩‍✈️"), Item("👩🏻‍✈️"), Item("👩🏼‍✈️"), Item("👩🏽‍✈️"), Item("👩🏾‍✈️"), Item("👩🏿‍✈️"), Item("🧑‍🚀"), Item("🧑🏻‍🚀"),
        Item("🧑🏼‍🚀"), Item("🧑🏽‍🚀"), Item("🧑🏾‍🚀"), Item("🧑🏿‍🚀"), Item("👨‍🚀"), Item("👨🏻‍🚀"), Item("👨🏼‍🚀"), Item("👨🏽‍🚀"),
        Item("👨🏾‍🚀"), Item("👨🏿‍🚀"), Item("👩‍🚀"), Item("👩🏻‍🚀"), Item("👩🏼‍🚀"), Item("👩🏽‍🚀"), Item("👩🏾‍🚀"), Item("👩🏿‍🚀"),
        Item("🧑‍🚒"), Item("🧑🏻‍🚒"), Item("🧑🏼‍🚒"), Item("🧑🏽‍🚒"), Item("🧑🏾‍🚒"), Item("🧑🏿‍🚒"), Item("👨‍🚒"), Item("👨🏻‍🚒"),
        Item("👨🏼‍🚒"), Item("👨🏽‍🚒"), Item("👨🏾‍🚒"), Item("👨🏿‍🚒"), Item("👩‍🚒"), Item("👩🏻‍🚒"), Item("👩🏼‍🚒"), Item("👩🏽‍🚒"),
        Item("👩🏾‍🚒"), Item("👩🏿‍🚒"), Item("👮"), Item("👮🏻"), Item("👮🏼"), Item("👮🏽"), Item("👮🏾"), Item("👮🏿"),
        Item("👮‍♂️"), Item("👮🏻‍♂️"), Item("👮🏼‍♂️"), Item("👮🏽‍♂️"), Item("👮🏾‍♂️"), Item("👮🏿‍♂️"), Item("👮‍♀️"), Item("👮🏻‍♀️"),
        Item("👮🏼‍♀️"), Item("👮🏽‍♀️"), Item("👮🏾‍♀️"), Item("👮🏿‍♀️"), Item("🕵️"), Item("🕵🏻"), Item("🕵🏼"), Item("🕵🏽"),
        Item("🕵🏾"), Item("🕵🏿"), Item("🕵️‍♂️"), Item("🕵🏻‍♂️"), Item("🕵🏼‍♂️"), Item("🕵🏽‍♂️"), Item("🕵🏾‍♂️"), Item("🕵🏿‍♂️"),
        Item("🕵️‍♀️"), Item("🕵🏻‍♀️"), Item("🕵🏼‍♀️"), Item("🕵🏽‍♀️"), Item("🕵🏾‍♀️"), Item("🕵🏿‍♀️"), Item("💂"), Item("💂🏻"),
        Item("💂🏼"), Item("💂🏽"), Item("💂🏾"), Item("💂🏿"), Item("💂‍♂️"), Item("💂🏻‍♂️"), Item("💂🏼‍♂️"), Item("💂🏽‍♂️"),
        Item("💂🏾‍♂️"), Item("💂🏿‍♂️"), Item("💂‍♀️"), Item("💂🏻‍♀️"), Item("💂🏼‍♀️"), Item("💂🏽‍♀️"), Item("💂🏾‍♀️"), Item("💂🏿‍♀️"),
        Item("🥷"), Item("🥷🏻"), Item("🥷🏼"), Item("🥷🏽"), Item("🥷🏾"), Item("🥷🏿"), Item("👷"), Item("👷🏻"),
        Item("👷🏼"), Item("👷🏽"), Item("👷🏾"), Item("👷🏿"), Item("👷‍♂️"), Item("👷🏻‍♂️"), Item("👷🏼‍♂️"), Item("👷🏽‍♂️"),
        Item("👷🏾‍♂️"), Item("👷🏿‍♂️"), Item("👷‍♀️"), Item("👷🏻‍♀️"), Item("👷🏼‍♀️"), Item("👷🏽‍♀️"), Item("👷🏾‍♀️"), Item("👷🏿‍♀️"),
        Item("🫅"), Item("🫅🏻"), Item("🫅🏼"), Item("🫅🏽"), Item("🫅🏾"), Item("🫅🏿"), Item("🤴"), Item("🤴🏻"),
        Item("🤴🏼"), Item("🤴🏽"), Item("🤴🏾"), Item("🤴🏿"), Item("👸"), Item("👸🏻"), Item("👸🏼"), Item("👸🏽"),
        Item("👸🏾"), Item("👸🏿"), Item("👳"), Item("👳🏻"), Item("👳🏼"), Item("👳🏽"), Item("👳🏾"), Item("👳🏿"),
        Item("👳‍♂️"), Item("👳🏻‍♂️"), Item("👳🏼‍♂️"), Item("👳🏽‍♂️"), Item("👳🏾‍♂️"), Item("👳🏿‍♂️"), Item("👳‍♀️"), Item("👳🏻‍♀️"),
        Item("👳🏼‍♀️"), Item("👳🏽‍♀️"), Item("👳🏾‍♀️"), Item("👳🏿‍♀️"), Item("👲"), Item("👲🏻"), Item("👲🏼"), Item("👲🏽"),
        Item("👲🏾"), Item("👲🏿"), Item("🧕"), Item("🧕🏻"), Item("🧕🏼"), Item("🧕🏽"), Item("🧕🏾"), Item("🧕🏿"),
        Item("🤵"), Item("🤵🏻"), Item("🤵🏼"), Item("🤵🏽"), Item("🤵🏾"), Item("🤵🏿"), Item("🤵‍♂️"), Item("🤵🏻‍♂️"),
        Item("🤵🏼‍♂️"), Item("🤵🏽‍♂️"), Item("🤵🏾‍♂️"), Item("🤵🏿‍♂️"), Item("🤵‍♀️"), Item("🤵🏻‍♀️"), Item("🤵🏼‍♀️"), Item("🤵🏽‍♀️"),
        Item("🤵🏾‍♀️"), Item("🤵🏿‍♀️"), Item("👰"), Item("👰🏻"), Item("👰🏼"), Item("👰🏽"), Item("👰🏾"), Item("👰🏿"),
        Item("👰‍♂️"), Item("👰🏻‍♂️"), Item("👰🏼‍♂️"), Item("👰🏽‍♂️"), Item("👰🏾‍♂️"), Item("👰🏿‍♂️"), Item("👰‍♀️"), Item("👰🏻‍♀️"),
        Item("👰🏼‍♀️"), Item("👰🏽‍♀️"), Item("👰🏾‍♀️"), Item("👰🏿‍♀️"), Item("🤰"), Item("🤰🏻"), Item("🤰🏼"), Item("🤰🏽"),
        Item("🤰🏾"), Item("🤰🏿"), Item("🫃"), Item("🫃🏻"), Item("🫃🏼"), Item("🫃🏽"), Item("🫃🏾"), Item("🫃🏿"),
        Item("🫄"), Item("🫄🏻"), Item("🫄🏼"), Item("🫄🏽"), Item("🫄🏾"), Item("🫄🏿"), Item("🤱"), Item("🤱🏻"),
        Item("🤱🏼"), Item("🤱🏽"), Item("🤱🏾"), Item("🤱🏿"), Item("👩‍🍼"), Item("👩🏻‍🍼"), Item("👩🏼‍🍼"), Item("👩🏽‍🍼"),
        Item("👩🏾‍🍼"), Item("👩🏿‍🍼"), Item("👨‍🍼"), Item("👨🏻‍🍼"), Item("👨🏼‍🍼"), Item("👨🏽‍🍼"), Item("👨🏾‍🍼"), Item("👨🏿‍🍼"),
        Item("🧑‍🍼"), Item("🧑🏻‍🍼"), Item("🧑🏼‍🍼"), Item("🧑🏽‍🍼"), Item("🧑🏾‍🍼"), Item("🧑🏿‍🍼"), Item("👼"), Item("👼🏻"),
        Item("👼🏼"), Item("👼🏽"), Item("👼🏾"), Item("👼🏿"), Item("🎅"), Item("🎅🏻"), Item("🎅🏼"), Item("🎅🏽"),
        Item("🎅🏾"), Item("🎅🏿"), Item("🤶"), Item("🤶🏻"), Item("🤶🏼"), Item("🤶🏽"), Item("🤶🏾"), Item("🤶🏿"),
        Item("🧑‍🎄"), Item("🧑🏻‍🎄"), Item("🧑🏼‍🎄"), Item("🧑🏽‍🎄"), Item("🧑🏾‍🎄"), Item("🧑🏿‍🎄"), Item("🦸"), Item("🦸🏻"),
        Item("🦸🏼"), Item("🦸🏽"), Item("🦸🏾"), Item("🦸🏿"), Item("🦸‍♂️"), Item("🦸🏻‍♂️"), Item("🦸🏼‍♂️"), Item("🦸🏽‍♂️"),
        Item("🦸🏾‍♂️"), Item("🦸🏿‍♂️"), Item("🦸‍♀️"), Item("🦸🏻‍♀️"), Item("🦸🏼‍♀️"), Item("🦸🏽‍♀️"), Item("🦸🏾‍♀️"), Item("🦸🏿‍♀️"),
        Item("🦹"), Item("🦹🏻"), Item("🦹🏼"), Item("🦹🏽"), Item("🦹🏾"), Item("🦹🏿"), Item("🦹‍♂️"), Item("🦹🏻‍♂️"),
        Item("🦹🏼‍♂️"), Item("🦹🏽‍♂️"), Item("🦹🏾‍♂️"), Item("🦹🏿‍♂️"), Item("🦹‍♀️"), Item("🦹🏻‍♀️"), Item("🦹🏼‍♀️"), Item("🦹🏽‍♀️"),
        Item("🦹🏾‍♀️"), Item("🦹🏿‍♀️"), Item("🧙"), Item("🧙🏻"), Item("🧙🏼"), Item("🧙🏽"), Item("🧙🏾"), Item("🧙🏿"),
        Item("🧙‍♂️"), Item("🧙🏻‍♂️"), Item("🧙🏼‍♂️"), Item("🧙🏽‍♂️"), Item("🧙🏾‍♂️"), Item("🧙🏿‍♂️"), Item("🧙‍♀️"), Item("🧙🏻‍♀️"),
        Item("🧙🏼‍♀️"), Item("🧙🏽‍♀️"), Item("🧙🏾‍♀️"), Item("🧙🏿‍♀️"), Item("🧚"), Item("🧚🏻"), Item("🧚🏼"), Item("🧚🏽"),
        Item("🧚🏾"), Item("🧚🏿"), Item("🧚‍♂️"), Item("🧚🏻‍♂️"), Item("🧚🏼‍♂️"), Item("🧚🏽‍♂️"), Item("🧚🏾‍♂️"), Item("🧚🏿‍♂️"),
        Item("🧚‍♀️"), Item("🧚🏻‍♀️"), Item("🧚🏼‍♀️"), Item("🧚🏽‍♀️"), Item("🧚🏾‍♀️"), Item("🧚🏿‍♀️"), Item("🧛"), Item("🧛🏻"),
        Item("🧛🏼"), Item("🧛🏽"), Item("🧛🏾"), Item("🧛🏿"), Item("🧛‍♂️"), Item("🧛🏻‍♂️"), Item("🧛🏼‍♂️"), Item("🧛🏽‍♂️"),
        Item("🧛🏾‍♂️"), Item("🧛🏿‍♂️"), Item("🧛‍♀️"), Item("🧛🏻‍♀️"), Item("🧛🏼‍♀️"), Item("🧛🏽‍♀️"), Item("🧛🏾‍♀️"), Item("🧛🏿‍♀️"),
        Item("🧜"), Item("🧜🏻"), Item("🧜🏼"), Item("🧜🏽"), Item("🧜🏾"), Item("🧜🏿"), Item("🧜‍♂️"), Item("🧜🏻‍♂️"),
        Item("🧜🏼‍♂️"), Item("🧜🏽‍♂️"), Item("🧜🏾‍♂️"), Item("🧜🏿‍♂️"), Item("🧜‍♀️"), Item("🧜🏻‍♀️"), Item("🧜🏼‍♀️"), Item("🧜🏽‍♀️"),
        Item("🧜🏾‍♀️"), Item("🧜🏿‍♀️"), Item("🧝"), Item("🧝🏻"), Item("🧝🏼"), Item("🧝🏽"), Item("🧝🏾"), Item("🧝🏿"),
        Item("🧝‍♂️"), Item("🧝🏻‍♂️"), Item("🧝🏼‍♂️"), Item("🧝🏽‍♂️"), Item("🧝🏾‍♂️"), Item("🧝🏿‍♂️"), Item("🧝‍♀️"), Item("🧝🏻‍♀️"),
        Item("🧝🏼‍♀️"), Item("🧝🏽‍♀️"), Item("🧝🏾‍♀️"), Item("🧝🏿‍♀️"), Item("🧞"), Item("🧞‍♂️"), Item("🧞‍♀️"), Item("🧟"),
        Item("🧟‍♂️"), Item("🧟‍♀️"), Item("🧌"), Item("🫈"), Item("💆"), Item("💆🏻"), Item("💆🏼"), Item("💆🏽"),
        Item("💆🏾"), Item("💆🏿"), Item("💆‍♂️"), Item("💆🏻‍♂️"), Item("💆🏼‍♂️"), Item("💆🏽‍♂️"), Item("💆🏾‍♂️"), Item("💆🏿‍♂️"),
        Item("💆‍♀️"), Item("💆🏻‍♀️"), Item("💆🏼‍♀️"), Item("💆🏽‍♀️"), Item("💆🏾‍♀️"), Item("💆🏿‍♀️"), Item("💇"), Item("💇🏻"),
        Item("💇🏼"), Item("💇🏽"), Item("💇🏾"), Item("💇🏿"), Item("💇‍♂️"), Item("💇🏻‍♂️"), Item("💇🏼‍♂️"), Item("💇🏽‍♂️"),
        Item("💇🏾‍♂️"), Item("💇🏿‍♂️"), Item("💇‍♀️"), Item("💇🏻‍♀️"), Item("💇🏼‍♀️"), Item("💇🏽‍♀️"), Item("💇🏾‍♀️"), Item("💇🏿‍♀️"),
        Item("🚶"), Item("🚶🏻"), Item("🚶🏼"), Item("🚶🏽"), Item("🚶🏾"), Item("🚶🏿"), Item("🚶‍♂️"), Item("🚶🏻‍♂️"),
        Item("🚶🏼‍♂️"), Item("🚶🏽‍♂️"), Item("🚶🏾‍♂️"), Item("🚶🏿‍♂️"), Item("🚶‍♀️"), Item("🚶🏻‍♀️"), Item("🚶🏼‍♀️"), Item("🚶🏽‍♀️"),
        Item("🚶🏾‍♀️"), Item("🚶🏿‍♀️"), Item("🚶‍➡️"), Item("🚶🏻‍➡️"), Item("🚶🏼‍➡️"), Item("🚶🏽‍➡️"), Item("🚶🏾‍➡️"), Item("🚶🏿‍➡️"),
        Item("🚶‍♀️‍➡️"), Item("🚶🏻‍♀️‍➡️"), Item("🚶🏼‍♀️‍➡️"), Item("🚶🏽‍♀️‍➡️"), Item("🚶🏾‍♀️‍➡️"), Item("🚶🏿‍♀️‍➡️"), Item("🚶‍♂️‍➡️"), Item("🚶🏻‍♂️‍➡️"),
        Item("🚶🏼‍♂️‍➡️"), Item("🚶🏽‍♂️‍➡️"), Item("🚶🏾‍♂️‍➡️"), Item("🚶🏿‍♂️‍➡️"), Item("🧍"), Item("🧍🏻"), Item("🧍🏼"), Item("🧍🏽"),
        Item("🧍🏾"), Item("🧍🏿"), Item("🧍‍♂️"), Item("🧍🏻‍♂️"), Item("🧍🏼‍♂️"), Item("🧍🏽‍♂️"), Item("🧍🏾‍♂️"), Item("🧍🏿‍♂️"),
        Item("🧍‍♀️"), Item("🧍🏻‍♀️"), Item("🧍🏼‍♀️"), Item("🧍🏽‍♀️"), Item("🧍🏾‍♀️"), Item("🧍🏿‍♀️"), Item("🧎"), Item("🧎🏻"),
        Item("🧎🏼"), Item("🧎🏽"), Item("🧎🏾"), Item("🧎🏿"), Item("🧎‍♂️"), Item("🧎🏻‍♂️"), Item("🧎🏼‍♂️"), Item("🧎🏽‍♂️"),
        Item("🧎🏾‍♂️"), Item("🧎🏿‍♂️"), Item("🧎‍♀️"), Item("🧎🏻‍♀️"), Item("🧎🏼‍♀️"), Item("🧎🏽‍♀️"), Item("🧎🏾‍♀️"), Item("🧎🏿‍♀️"),
        Item("🧎‍➡️"), Item("🧎🏻‍➡️"), Item("🧎🏼‍➡️"), Item("🧎🏽‍➡️"), Item("🧎🏾‍➡️"), Item("🧎🏿‍➡️"), Item("🧎‍♀️‍➡️"), Item("🧎🏻‍♀️‍➡️"),
        Item("🧎🏼‍♀️‍➡️"), Item("🧎🏽‍♀️‍➡️"), Item("🧎🏾‍♀️‍➡️"), Item("🧎🏿‍♀️‍➡️"), Item("🧎‍♂️‍➡️"), Item("🧎🏻‍♂️‍➡️"), Item("🧎🏼‍♂️‍➡️"), Item("🧎🏽‍♂️‍➡️"),
        Item("🧎🏾‍♂️‍➡️"), Item("🧎🏿‍♂️‍➡️"), Item("🧑‍🦯"), Item("🧑🏻‍🦯"), Item("🧑🏼‍🦯"), Item("🧑🏽‍🦯"), Item("🧑🏾‍🦯"), Item("🧑🏿‍🦯"),
        Item("🧑‍🦯‍➡️"), Item("🧑🏻‍🦯‍➡️"), Item("🧑🏼‍🦯‍➡️"), Item("🧑🏽‍🦯‍➡️"), Item("🧑🏾‍🦯‍➡️"), Item("🧑🏿‍🦯‍➡️"), Item("👨‍🦯"), Item("👨🏻‍🦯"),
        Item("👨🏼‍🦯"), Item("👨🏽‍🦯"), Item("👨🏾‍🦯"), Item("👨🏿‍🦯"), Item("👨‍🦯‍➡️"), Item("👨🏻‍🦯‍➡️"), Item("👨🏼‍🦯‍➡️"), Item("👨🏽‍🦯‍➡️"),
        Item("👨🏾‍🦯‍➡️"), Item("👨🏿‍🦯‍➡️"), Item("👩‍🦯"), Item("👩🏻‍🦯"), Item("👩🏼‍🦯"), Item("👩🏽‍🦯"), Item("👩🏾‍🦯"), Item("👩🏿‍🦯"),
        Item("👩‍🦯‍➡️"), Item("👩🏻‍🦯‍➡️"), Item("👩🏼‍🦯‍➡️"), Item("👩🏽‍🦯‍➡️"), Item("👩🏾‍🦯‍➡️"), Item("👩🏿‍🦯‍➡️"), Item("🧑‍🦼"), Item("🧑🏻‍🦼"),
        Item("🧑🏼‍🦼"), Item("🧑🏽‍🦼"), Item("🧑🏾‍🦼"), Item("🧑🏿‍🦼"), Item("🧑‍🦼‍➡️"), Item("🧑🏻‍🦼‍➡️"), Item("🧑🏼‍🦼‍➡️"), Item("🧑🏽‍🦼‍➡️"),
        Item("🧑🏾‍🦼‍➡️"), Item("🧑🏿‍🦼‍➡️"), Item("👨‍🦼"), Item("👨🏻‍🦼"), Item("👨🏼‍🦼"), Item("👨🏽‍🦼"), Item("👨🏾‍🦼"), Item("👨🏿‍🦼"),
        Item("👨‍🦼‍➡️"), Item("👨🏻‍🦼‍➡️"), Item("👨🏼‍🦼‍➡️"), Item("👨🏽‍🦼‍➡️"), Item("👨🏾‍🦼‍➡️"), Item("👨🏿‍🦼‍➡️"), Item("👩‍🦼"), Item("👩🏻‍🦼"),
        Item("👩🏼‍🦼"), Item("👩🏽‍🦼"), Item("👩🏾‍🦼"), Item("👩🏿‍🦼"), Item("👩‍🦼‍➡️"), Item("👩🏻‍🦼‍➡️"), Item("👩🏼‍🦼‍➡️"), Item("👩🏽‍🦼‍➡️"),
        Item("👩🏾‍🦼‍➡️"), Item("👩🏿‍🦼‍➡️"), Item("🧑‍🦽"), Item("🧑🏻‍🦽"), Item("🧑🏼‍🦽"), Item("🧑🏽‍🦽"), Item("🧑🏾‍🦽"), Item("🧑🏿‍🦽"),
        Item("🧑‍🦽‍➡️"), Item("🧑🏻‍🦽‍➡️"), Item("🧑🏼‍🦽‍➡️"), Item("🧑🏽‍🦽‍➡️"), Item("🧑🏾‍🦽‍➡️"), Item("🧑🏿‍🦽‍➡️"), Item("👨‍🦽"), Item("👨🏻‍🦽"),
        Item("👨🏼‍🦽"), Item("👨🏽‍🦽"), Item("👨🏾‍🦽"), Item("👨🏿‍🦽"), Item("👨‍🦽‍➡️"), Item("👨🏻‍🦽‍➡️"), Item("👨🏼‍🦽‍➡️"), Item("👨🏽‍🦽‍➡️"),
        Item("👨🏾‍🦽‍➡️"), Item("👨🏿‍🦽‍➡️"), Item("👩‍🦽"), Item("👩🏻‍🦽"), Item("👩🏼‍🦽"), Item("👩🏽‍🦽"), Item("👩🏾‍🦽"), Item("👩🏿‍🦽"),
        Item("👩‍🦽‍➡️"), Item("👩🏻‍🦽‍➡️"), Item("👩🏼‍🦽‍➡️"), Item("👩🏽‍🦽‍➡️"), Item("👩🏾‍🦽‍➡️"), Item("👩🏿‍🦽‍➡️"), Item("🏃"), Item("🏃🏻"),
        Item("🏃🏼"), Item("🏃🏽"), Item("🏃🏾"), Item("🏃🏿"), Item("🏃‍♂️"), Item("🏃🏻‍♂️"), Item("🏃🏼‍♂️"), Item("🏃🏽‍♂️"),
        Item("🏃🏾‍♂️"), Item("🏃🏿‍♂️"), Item("🏃‍♀️"), Item("🏃🏻‍♀️"), Item("🏃🏼‍♀️"), Item("🏃🏽‍♀️"), Item("🏃🏾‍♀️"), Item("🏃🏿‍♀️"),
        Item("🏃‍➡️"), Item("🏃🏻‍➡️"), Item("🏃🏼‍➡️"), Item("🏃🏽‍➡️"), Item("🏃🏾‍➡️"), Item("🏃🏿‍➡️"), Item("🏃‍♀️‍➡️"), Item("🏃🏻‍♀️‍➡️"),
        Item("🏃🏼‍♀️‍➡️"), Item("🏃🏽‍♀️‍➡️"), Item("🏃🏾‍♀️‍➡️"), Item("🏃🏿‍♀️‍➡️"), Item("🏃‍♂️‍➡️"), Item("🏃🏻‍♂️‍➡️"), Item("🏃🏼‍♂️‍➡️"), Item("🏃🏽‍♂️‍➡️"),
        Item("🏃🏾‍♂️‍➡️"), Item("🏃🏿‍♂️‍➡️"), Item("🧑‍🩰"), Item("🧑🏻‍🩰"), Item("🧑🏼‍🩰"), Item("🧑🏽‍🩰"), Item("🧑🏾‍🩰"), Item("🧑🏿‍🩰"),
        Item("💃"), Item("💃🏻"), Item("💃🏼"), Item("💃🏽"), Item("💃🏾"), Item("💃🏿"), Item("🕺"), Item("🕺🏻"),
        Item("🕺🏼"), Item("🕺🏽"), Item("🕺🏾"), Item("🕺🏿"), Item("🕴️"), Item("🕴🏻"), Item("🕴🏼"), Item("🕴🏽"),
        Item("🕴🏾"), Item("🕴🏿"), Item("👯"), Item("👯🏻"), Item("👯🏼"), Item("👯🏽"), Item("👯🏾"), Item("👯🏿"),
        Item("👯‍♂️"), Item("👯🏻‍♂️"), Item("👯🏼‍♂️"), Item("👯🏽‍♂️"), Item("👯🏾‍♂️"), Item("👯🏿‍♂️"), Item("👯‍♀️"), Item("👯🏻‍♀️"),
        Item("👯🏼‍♀️"), Item("👯🏽‍♀️"), Item("👯🏾‍♀️"), Item("👯🏿‍♀️"), Item("🧑🏻‍🐰‍🧑🏼"), Item("🧑🏻‍🐰‍🧑🏽"), Item("🧑🏻‍🐰‍🧑🏾"), Item("🧑🏻‍🐰‍🧑🏿"),
        Item("🧑🏼‍🐰‍🧑🏻"), Item("🧑🏼‍🐰‍🧑🏽"), Item("🧑🏼‍🐰‍🧑🏾"), Item("🧑🏼‍🐰‍🧑🏿"), Item("🧑🏽‍🐰‍🧑🏻"), Item("🧑🏽‍🐰‍🧑🏼"), Item("🧑🏽‍🐰‍🧑🏾"), Item("🧑🏽‍🐰‍🧑🏿"),
        Item("🧑🏾‍🐰‍🧑🏻"), Item("🧑🏾‍🐰‍🧑🏼"), Item("🧑🏾‍🐰‍🧑🏽"), Item("🧑🏾‍🐰‍🧑🏿"), Item("🧑🏿‍🐰‍🧑🏻"), Item("🧑🏿‍🐰‍🧑🏼"), Item("🧑🏿‍🐰‍🧑🏽"), Item("🧑🏿‍🐰‍🧑🏾"),
        Item("👨🏻‍🐰‍👨🏼"), Item("👨🏻‍🐰‍👨🏽"), Item("👨🏻‍🐰‍👨🏾"), Item("👨🏻‍🐰‍👨🏿"), Item("👨🏼‍🐰‍👨🏻"), Item("👨🏼‍🐰‍👨🏽"), Item("👨🏼‍🐰‍👨🏾"), Item("👨🏼‍🐰‍👨🏿"),
        Item("👨🏽‍🐰‍👨🏻"), Item("👨🏽‍🐰‍👨🏼"), Item("👨🏽‍🐰‍👨🏾"), Item("👨🏽‍🐰‍👨🏿"), Item("👨🏾‍🐰‍👨🏻"), Item("👨🏾‍🐰‍👨🏼"), Item("👨🏾‍🐰‍👨🏽"), Item("👨🏾‍🐰‍👨🏿"),
        Item("👨🏿‍🐰‍👨🏻"), Item("👨🏿‍🐰‍👨🏼"), Item("👨🏿‍🐰‍👨🏽"), Item("👨🏿‍🐰‍👨🏾"), Item("👩🏻‍🐰‍👩🏼"), Item("👩🏻‍🐰‍👩🏽"), Item("👩🏻‍🐰‍👩🏾"), Item("👩🏻‍🐰‍👩🏿"),
        Item("👩🏼‍🐰‍👩🏻"), Item("👩🏼‍🐰‍👩🏽"), Item("👩🏼‍🐰‍👩🏾"), Item("👩🏼‍🐰‍👩🏿"), Item("👩🏽‍🐰‍👩🏻"), Item("👩🏽‍🐰‍👩🏼"), Item("👩🏽‍🐰‍👩🏾"), Item("👩🏽‍🐰‍👩🏿"),
        Item("👩🏾‍🐰‍👩🏻"), Item("👩🏾‍🐰‍👩🏼"), Item("👩🏾‍🐰‍👩🏽"), Item("👩🏾‍🐰‍👩🏿"), Item("👩🏿‍🐰‍👩🏻"), Item("👩🏿‍🐰‍👩🏼"), Item("👩🏿‍🐰‍👩🏽"), Item("👩🏿‍🐰‍👩🏾"),
        Item("🧖"), Item("🧖🏻"), Item("🧖🏼"), Item("🧖🏽"), Item("🧖🏾"), Item("🧖🏿"), Item("🧖‍♂️"), Item("🧖🏻‍♂️"),
        Item("🧖🏼‍♂️"), Item("🧖🏽‍♂️"), Item("🧖🏾‍♂️"), Item("🧖🏿‍♂️"), Item("🧖‍♀️"), Item("🧖🏻‍♀️"), Item("🧖🏼‍♀️"), Item("🧖🏽‍♀️"),
        Item("🧖🏾‍♀️"), Item("🧖🏿‍♀️"), Item("🧗"), Item("🧗🏻"), Item("🧗🏼"), Item("🧗🏽"), Item("🧗🏾"), Item("🧗🏿"),
        Item("🧗‍♂️"), Item("🧗🏻‍♂️"), Item("🧗🏼‍♂️"), Item("🧗🏽‍♂️"), Item("🧗🏾‍♂️"), Item("🧗🏿‍♂️"), Item("🧗‍♀️"), Item("🧗🏻‍♀️"),
        Item("🧗🏼‍♀️"), Item("🧗🏽‍♀️"), Item("🧗🏾‍♀️"), Item("🧗🏿‍♀️"), Item("🤺"), Item("🏇"), Item("🏇🏻"), Item("🏇🏼"),
        Item("🏇🏽"), Item("🏇🏾"), Item("🏇🏿"), Item("⛷️"), Item("🏂"), Item("🏂🏻"), Item("🏂🏼"), Item("🏂🏽"),
        Item("🏂🏾"), Item("🏂🏿"), Item("🏌️"), Item("🏌🏻"), Item("🏌🏼"), Item("🏌🏽"), Item("🏌🏾"), Item("🏌🏿"),
        Item("🏌️‍♂️"), Item("🏌🏻‍♂️"), Item("🏌🏼‍♂️"), Item("🏌🏽‍♂️"), Item("🏌🏾‍♂️"), Item("🏌🏿‍♂️"), Item("🏌️‍♀️"), Item("🏌🏻‍♀️"),
        Item("🏌🏼‍♀️"), Item("🏌🏽‍♀️"), Item("🏌🏾‍♀️"), Item("🏌🏿‍♀️"), Item("🏄"), Item("🏄🏻"), Item("🏄🏼"), Item("🏄🏽"),
        Item("🏄🏾"), Item("🏄🏿"), Item("🏄‍♂️"), Item("🏄🏻‍♂️"), Item("🏄🏼‍♂️"), Item("🏄🏽‍♂️"), Item("🏄🏾‍♂️"), Item("🏄🏿‍♂️"),
        Item("🏄‍♀️"), Item("🏄🏻‍♀️"), Item("🏄🏼‍♀️"), Item("🏄🏽‍♀️"), Item("🏄🏾‍♀️"), Item("🏄🏿‍♀️"), Item("🚣"), Item("🚣🏻"),
        Item("🚣🏼"), Item("🚣🏽"), Item("🚣🏾"), Item("🚣🏿"), Item("🚣‍♂️"), Item("🚣🏻‍♂️"), Item("🚣🏼‍♂️"), Item("🚣🏽‍♂️"),
        Item("🚣🏾‍♂️"), Item("🚣🏿‍♂️"), Item("🚣‍♀️"), Item("🚣🏻‍♀️"), Item("🚣🏼‍♀️"), Item("🚣🏽‍♀️"), Item("🚣🏾‍♀️"), Item("🚣🏿‍♀️"),
        Item("🏊"), Item("🏊🏻"), Item("🏊🏼"), Item("🏊🏽"), Item("🏊🏾"), Item("🏊🏿"), Item("🏊‍♂️"), Item("🏊🏻‍♂️"),
        Item("🏊🏼‍♂️"), Item("🏊🏽‍♂️"), Item("🏊🏾‍♂️"), Item("🏊🏿‍♂️"), Item("🏊‍♀️"), Item("🏊🏻‍♀️"), Item("🏊🏼‍♀️"), Item("🏊🏽‍♀️"),
        Item("🏊🏾‍♀️"), Item("🏊🏿‍♀️"), Item("⛹️"), Item("⛹🏻"), Item("⛹🏼"), Item("⛹🏽"), Item("⛹🏾"), Item("⛹🏿"),
        Item("⛹️‍♂️"), Item("⛹🏻‍♂️"), Item("⛹🏼‍♂️"), Item("⛹🏽‍♂️"), Item("⛹🏾‍♂️"), Item("⛹🏿‍♂️"), Item("⛹️‍♀️"), Item("⛹🏻‍♀️"),
        Item("⛹🏼‍♀️"), Item("⛹🏽‍♀️"), Item("⛹🏾‍♀️"), Item("⛹🏿‍♀️"), Item("🏋️"), Item("🏋🏻"), Item("🏋🏼"), Item("🏋🏽"),
        Item("🏋🏾"), Item("🏋🏿"), Item("🏋️‍♂️"), Item("🏋🏻‍♂️"), Item("🏋🏼‍♂️"), Item("🏋🏽‍♂️"), Item("🏋🏾‍♂️"), Item("🏋🏿‍♂️"),
        Item("🏋️‍♀️"), Item("🏋🏻‍♀️"), Item("🏋🏼‍♀️"), Item("🏋🏽‍♀️"), Item("🏋🏾‍♀️"), Item("🏋🏿‍♀️"), Item("🚴"), Item("🚴🏻"),
        Item("🚴🏼"), Item("🚴🏽"), Item("🚴🏾"), Item("🚴🏿"), Item("🚴‍♂️"), Item("🚴🏻‍♂️"), Item("🚴🏼‍♂️"), Item("🚴🏽‍♂️"),
        Item("🚴🏾‍♂️"), Item("🚴🏿‍♂️"), Item("🚴‍♀️"), Item("🚴🏻‍♀️"), Item("🚴🏼‍♀️"), Item("🚴🏽‍♀️"), Item("🚴🏾‍♀️"), Item("🚴🏿‍♀️"),
        Item("🚵"), Item("🚵🏻"), Item("🚵🏼"), Item("🚵🏽"), Item("🚵🏾"), Item("🚵🏿"), Item("🚵‍♂️"), Item("🚵🏻‍♂️"),
        Item("🚵🏼‍♂️"), Item("🚵🏽‍♂️"), Item("🚵🏾‍♂️"), Item("🚵🏿‍♂️"), Item("🚵‍♀️"), Item("🚵🏻‍♀️"), Item("🚵🏼‍♀️"), Item("🚵🏽‍♀️"),
        Item("🚵🏾‍♀️"), Item("🚵🏿‍♀️"), Item("🤸"), Item("🤸🏻"), Item("🤸🏼"), Item("🤸🏽"), Item("🤸🏾"), Item("🤸🏿"),
        Item("🤸‍♂️"), Item("🤸🏻‍♂️"), Item("🤸🏼‍♂️"), Item("🤸🏽‍♂️"), Item("🤸🏾‍♂️"), Item("🤸🏿‍♂️"), Item("🤸‍♀️"), Item("🤸🏻‍♀️"),
        Item("🤸🏼‍♀️"), Item("🤸🏽‍♀️"), Item("🤸🏾‍♀️"), Item("🤸🏿‍♀️"), Item("🤼"), Item("🤼🏻"), Item("🤼🏼"), Item("🤼🏽"),
        Item("🤼🏾"), Item("🤼🏿"), Item("🤼‍♂️"), Item("🤼🏻‍♂️"), Item("🤼🏼‍♂️"), Item("🤼🏽‍♂️"), Item("🤼🏾‍♂️"), Item("🤼🏿‍♂️"),
        Item("🤼‍♀️"), Item("🤼🏻‍♀️"), Item("🤼🏼‍♀️"), Item("🤼🏽‍♀️"), Item("🤼🏾‍♀️"), Item("🤼🏿‍♀️"), Item("🧑🏻‍🫯‍🧑🏼"), Item("🧑🏻‍🫯‍🧑🏽"),
        Item("🧑🏻‍🫯‍🧑🏾"), Item("🧑🏻‍🫯‍🧑🏿"), Item("🧑🏼‍🫯‍🧑🏻"), Item("🧑🏼‍🫯‍🧑🏽"), Item("🧑🏼‍🫯‍🧑🏾"), Item("🧑🏼‍🫯‍🧑🏿"), Item("🧑🏽‍🫯‍🧑🏻"), Item("🧑🏽‍🫯‍🧑🏼"),
        Item("🧑🏽‍🫯‍🧑🏾"), Item("🧑🏽‍🫯‍🧑🏿"), Item("🧑🏾‍🫯‍🧑🏻"), Item("🧑🏾‍🫯‍🧑🏼"), Item("🧑🏾‍🫯‍🧑🏽"), Item("🧑🏾‍🫯‍🧑🏿"), Item("🧑🏿‍🫯‍🧑🏻"), Item("🧑🏿‍🫯‍🧑🏼"),
        Item("🧑🏿‍🫯‍🧑🏽"), Item("🧑🏿‍🫯‍🧑🏾"), Item("👨🏻‍🫯‍👨🏼"), Item("👨🏻‍🫯‍👨🏽"), Item("👨🏻‍🫯‍👨🏾"), Item("👨🏻‍🫯‍👨🏿"), Item("👨🏼‍🫯‍👨🏻"), Item("👨🏼‍🫯‍👨🏽"),
        Item("👨🏼‍🫯‍👨🏾"), Item("👨🏼‍🫯‍👨🏿"), Item("👨🏽‍🫯‍👨🏻"), Item("👨🏽‍🫯‍👨🏼"), Item("👨🏽‍🫯‍👨🏾"), Item("👨🏽‍🫯‍👨🏿"), Item("👨🏾‍🫯‍👨🏻"), Item("👨🏾‍🫯‍👨🏼"),
        Item("👨🏾‍🫯‍👨🏽"), Item("👨🏾‍🫯‍👨🏿"), Item("👨🏿‍🫯‍👨🏻"), Item("👨🏿‍🫯‍👨🏼"), Item("👨🏿‍🫯‍👨🏽"), Item("👨🏿‍🫯‍👨🏾"), Item("👩🏻‍🫯‍👩🏼"), Item("👩🏻‍🫯‍👩🏽"),
        Item("👩🏻‍🫯‍👩🏾"), Item("👩🏻‍🫯‍👩🏿"), Item("👩🏼‍🫯‍👩🏻"), Item("👩🏼‍🫯‍👩🏽"), Item("👩🏼‍🫯‍👩🏾"), Item("👩🏼‍🫯‍👩🏿"), Item("👩🏽‍🫯‍👩🏻"), Item("👩🏽‍🫯‍👩🏼"),
        Item("👩🏽‍🫯‍👩🏾"), Item("👩🏽‍🫯‍👩🏿"), Item("👩🏾‍🫯‍👩🏻"), Item("👩🏾‍🫯‍👩🏼"), Item("👩🏾‍🫯‍👩🏽"), Item("👩🏾‍🫯‍👩🏿"), Item("👩🏿‍🫯‍👩🏻"), Item("👩🏿‍🫯‍👩🏼"),
        Item("👩🏿‍🫯‍👩🏽"), Item("👩🏿‍🫯‍👩🏾"), Item("🤽"), Item("🤽🏻"), Item("🤽🏼"), Item("🤽🏽"), Item("🤽🏾"), Item("🤽🏿"),
        Item("🤽‍♂️"), Item("🤽🏻‍♂️"), Item("🤽🏼‍♂️"), Item("🤽🏽‍♂️"), Item("🤽🏾‍♂️"), Item("🤽🏿‍♂️"), Item("🤽‍♀️"), Item("🤽🏻‍♀️"),
        Item("🤽🏼‍♀️"), Item("🤽🏽‍♀️"), Item("🤽🏾‍♀️"), Item("🤽🏿‍♀️"), Item("🤾"), Item("🤾🏻"), Item("🤾🏼"), Item("🤾🏽"),
        Item("🤾🏾"), Item("🤾🏿"), Item("🤾‍♂️"), Item("🤾🏻‍♂️"), Item("🤾🏼‍♂️"), Item("🤾🏽‍♂️"), Item("🤾🏾‍♂️"), Item("🤾🏿‍♂️"),
        Item("🤾‍♀️"), Item("🤾🏻‍♀️"), Item("🤾🏼‍♀️"), Item("🤾🏽‍♀️"), Item("🤾🏾‍♀️"), Item("🤾🏿‍♀️"), Item("🤹"), Item("🤹🏻"),
        Item("🤹🏼"), Item("🤹🏽"), Item("🤹🏾"), Item("🤹🏿"), Item("🤹‍♂️"), Item("🤹🏻‍♂️"), Item("🤹🏼‍♂️"), Item("🤹🏽‍♂️"),
        Item("🤹🏾‍♂️"), Item("🤹🏿‍♂️"), Item("🤹‍♀️"), Item("🤹🏻‍♀️"), Item("🤹🏼‍♀️"), Item("🤹🏽‍♀️"), Item("🤹🏾‍♀️"), Item("🤹🏿‍♀️"),
        Item("🧘"), Item("🧘🏻"), Item("🧘🏼"), Item("🧘🏽"), Item("🧘🏾"), Item("🧘🏿"), Item("🧘‍♂️"), Item("🧘🏻‍♂️"),
        Item("🧘🏼‍♂️"), Item("🧘🏽‍♂️"), Item("🧘🏾‍♂️"), Item("🧘🏿‍♂️"), Item("🧘‍♀️"), Item("🧘🏻‍♀️"), Item("🧘🏼‍♀️"), Item("🧘🏽‍♀️"),
        Item("🧘🏾‍♀️"), Item("🧘🏿‍♀️"), Item("🛀"), Item("🛀🏻"), Item("🛀🏼"), Item("🛀🏽"), Item("🛀🏾"), Item("🛀🏿"),
        Item("🛌"), Item("🛌🏻"), Item("🛌🏼"), Item("🛌🏽"), Item("🛌🏾"), Item("🛌🏿"), Item("🧑‍🤝‍🧑"), Item("🧑🏻‍🤝‍🧑🏻"),
        Item("🧑🏻‍🤝‍🧑🏼"), Item("🧑🏻‍🤝‍🧑🏽"), Item("🧑🏻‍🤝‍🧑🏾"), Item("🧑🏻‍🤝‍🧑🏿"), Item("🧑🏼‍🤝‍🧑🏻"), Item("🧑🏼‍🤝‍🧑🏼"), Item("🧑🏼‍🤝‍🧑🏽"), Item("🧑🏼‍🤝‍🧑🏾"),
        Item("🧑🏼‍🤝‍🧑🏿"), Item("🧑🏽‍🤝‍🧑🏻"), Item("🧑🏽‍🤝‍🧑🏼"), Item("🧑🏽‍🤝‍🧑🏽"), Item("🧑🏽‍🤝‍🧑🏾"), Item("🧑🏽‍🤝‍🧑🏿"), Item("🧑🏾‍🤝‍🧑🏻"), Item("🧑🏾‍🤝‍🧑🏼"),
        Item("🧑🏾‍🤝‍🧑🏽"), Item("🧑🏾‍🤝‍🧑🏾"), Item("🧑🏾‍🤝‍🧑🏿"), Item("🧑🏿‍🤝‍🧑🏻"), Item("🧑🏿‍🤝‍🧑🏼"), Item("🧑🏿‍🤝‍🧑🏽"), Item("🧑🏿‍🤝‍🧑🏾"), Item("🧑🏿‍🤝‍🧑🏿"),
        Item("👭"), Item("👭🏻"), Item("👩🏻‍🤝‍👩🏼"), Item("👩🏻‍🤝‍👩🏽"), Item("👩🏻‍🤝‍👩🏾"), Item("👩🏻‍🤝‍👩🏿"), Item("👩🏼‍🤝‍👩🏻"), Item("👭🏼"),
        Item("👩🏼‍🤝‍👩🏽"), Item("👩🏼‍🤝‍👩🏾"), Item("👩🏼‍🤝‍👩🏿"), Item("👩🏽‍🤝‍👩🏻"), Item("👩🏽‍🤝‍👩🏼"), Item("👭🏽"), Item("👩🏽‍🤝‍👩🏾"), Item("👩🏽‍🤝‍👩🏿"),
        Item("👩🏾‍🤝‍👩🏻"), Item("👩🏾‍🤝‍👩🏼"), Item("👩🏾‍🤝‍👩🏽"), Item("👭🏾"), Item("👩🏾‍🤝‍👩🏿"), Item("👩🏿‍🤝‍👩🏻"), Item("👩🏿‍🤝‍👩🏼"), Item("👩🏿‍🤝‍👩🏽"),
        Item("👩🏿‍🤝‍👩🏾"), Item("👭🏿"), Item("👫"), Item("👫🏻"), Item("👩🏻‍🤝‍👨🏼"), Item("👩🏻‍🤝‍👨🏽"), Item("👩🏻‍🤝‍👨🏾"), Item("👩🏻‍🤝‍👨🏿"),
        Item("👩🏼‍🤝‍👨🏻"), Item("👫🏼"), Item("👩🏼‍🤝‍👨🏽"), Item("👩🏼‍🤝‍👨🏾"), Item("👩🏼‍🤝‍👨🏿"), Item("👩🏽‍🤝‍👨🏻"), Item("👩🏽‍🤝‍👨🏼"), Item("👫🏽"),
        Item("👩🏽‍🤝‍👨🏾"), Item("👩🏽‍🤝‍👨🏿"), Item("👩🏾‍🤝‍👨🏻"), Item("👩🏾‍🤝‍👨🏼"), Item("👩🏾‍🤝‍👨🏽"), Item("👫🏾"), Item("👩🏾‍🤝‍👨🏿"), Item("👩🏿‍🤝‍👨🏻"),
        Item("👩🏿‍🤝‍👨🏼"), Item("👩🏿‍🤝‍👨🏽"), Item("👩🏿‍🤝‍👨🏾"), Item("👫🏿"), Item("👬"), Item("👬🏻"), Item("👨🏻‍🤝‍👨🏼"), Item("👨🏻‍🤝‍👨🏽"),
        Item("👨🏻‍🤝‍👨🏾"), Item("👨🏻‍🤝‍👨🏿"), Item("👨🏼‍🤝‍👨🏻"), Item("👬🏼"), Item("👨🏼‍🤝‍👨🏽"), Item("👨🏼‍🤝‍👨🏾"), Item("👨🏼‍🤝‍👨🏿"), Item("👨🏽‍🤝‍👨🏻"),
        Item("👨🏽‍🤝‍👨🏼"), Item("👬🏽"), Item("👨🏽‍🤝‍👨🏾"), Item("👨🏽‍🤝‍👨🏿"), Item("👨🏾‍🤝‍👨🏻"), Item("👨🏾‍🤝‍👨🏼"), Item("👨🏾‍🤝‍👨🏽"), Item("👬🏾"),
        Item("👨🏾‍🤝‍👨🏿"), Item("👨🏿‍🤝‍👨🏻"), Item("👨🏿‍🤝‍👨🏼"), Item("👨🏿‍🤝‍👨🏽"), Item("👨🏿‍🤝‍👨🏾"), Item("👬🏿"), Item("💏"), Item("💏🏻"),
        Item("💏🏼"), Item("💏🏽"), Item("💏🏾"), Item("💏🏿"), Item("🧑🏻‍❤️‍💋‍🧑🏼"), Item("🧑🏻‍❤️‍💋‍🧑🏽"), Item("🧑🏻‍❤️‍💋‍🧑🏾"), Item("🧑🏻‍❤️‍💋‍🧑🏿"),
        Item("🧑🏼‍❤️‍💋‍🧑🏻"), Item("🧑🏼‍❤️‍💋‍🧑🏽"), Item("🧑🏼‍❤️‍💋‍🧑🏾"), Item("🧑🏼‍❤️‍💋‍🧑🏿"), Item("🧑🏽‍❤️‍💋‍🧑🏻"), Item("🧑🏽‍❤️‍💋‍🧑🏼"), Item("🧑🏽‍❤️‍💋‍🧑🏾"), Item("🧑🏽‍❤️‍💋‍🧑🏿"),
        Item("🧑🏾‍❤️‍💋‍🧑🏻"), Item("🧑🏾‍❤️‍💋‍🧑🏼"), Item("🧑🏾‍❤️‍💋‍🧑🏽"), Item("🧑🏾‍❤️‍💋‍🧑🏿"), Item("🧑🏿‍❤️‍💋‍🧑🏻"), Item("🧑🏿‍❤️‍💋‍🧑🏼"), Item("🧑🏿‍❤️‍💋‍🧑🏽"), Item("🧑🏿‍❤️‍💋‍🧑🏾"),
        Item("👩‍❤️‍💋‍👨"), Item("👩🏻‍❤️‍💋‍👨🏻"), Item("👩🏻‍❤️‍💋‍👨🏼"), Item("👩🏻‍❤️‍💋‍👨🏽"), Item("👩🏻‍❤️‍💋‍👨🏾"), Item("👩🏻‍❤️‍💋‍👨🏿"), Item("👩🏼‍❤️‍💋‍👨🏻"), Item("👩🏼‍❤️‍💋‍👨🏼"),
        Item("👩🏼‍❤️‍💋‍👨🏽"), Item("👩🏼‍❤️‍💋‍👨🏾"), Item("👩🏼‍❤️‍💋‍👨🏿"), Item("👩🏽‍❤️‍💋‍👨🏻"), Item("👩🏽‍❤️‍💋‍👨🏼"), Item("👩🏽‍❤️‍💋‍👨🏽"), Item("👩🏽‍❤️‍💋‍👨🏾"), Item("👩🏽‍❤️‍💋‍👨🏿"),
        Item("👩🏾‍❤️‍💋‍👨🏻"), Item("👩🏾‍❤️‍💋‍👨🏼"), Item("👩🏾‍❤️‍💋‍👨🏽"), Item("👩🏾‍❤️‍💋‍👨🏾"), Item("👩🏾‍❤️‍💋‍👨🏿"), Item("👩🏿‍❤️‍💋‍👨🏻"), Item("👩🏿‍❤️‍💋‍👨🏼"), Item("👩🏿‍❤️‍💋‍👨🏽"),
        Item("👩🏿‍❤️‍💋‍👨🏾"), Item("👩🏿‍❤️‍💋‍👨🏿"), Item("👨‍❤️‍💋‍👨"), Item("👨🏻‍❤️‍💋‍👨🏻"), Item("👨🏻‍❤️‍💋‍👨🏼"), Item("👨🏻‍❤️‍💋‍👨🏽"), Item("👨🏻‍❤️‍💋‍👨🏾"), Item("👨🏻‍❤️‍💋‍👨🏿"),
        Item("👨🏼‍❤️‍💋‍👨🏻"), Item("👨🏼‍❤️‍💋‍👨🏼"), Item("👨🏼‍❤️‍💋‍👨🏽"), Item("👨🏼‍❤️‍💋‍👨🏾"), Item("👨🏼‍❤️‍💋‍👨🏿"), Item("👨🏽‍❤️‍💋‍👨🏻"), Item("👨🏽‍❤️‍💋‍👨🏼"), Item("👨🏽‍❤️‍💋‍👨🏽"),
        Item("👨🏽‍❤️‍💋‍👨🏾"), Item("👨🏽‍❤️‍💋‍👨🏿"), Item("👨🏾‍❤️‍💋‍👨🏻"), Item("👨🏾‍❤️‍💋‍👨🏼"), Item("👨🏾‍❤️‍💋‍👨🏽"), Item("👨🏾‍❤️‍💋‍👨🏾"), Item("👨🏾‍❤️‍💋‍👨🏿"), Item("👨🏿‍❤️‍💋‍👨🏻"),
        Item("👨🏿‍❤️‍💋‍👨🏼"), Item("👨🏿‍❤️‍💋‍👨🏽"), Item("👨🏿‍❤️‍💋‍👨🏾"), Item("👨🏿‍❤️‍💋‍👨🏿"), Item("👩‍❤️‍💋‍👩"), Item("👩🏻‍❤️‍💋‍👩🏻"), Item("👩🏻‍❤️‍💋‍👩🏼"), Item("👩🏻‍❤️‍💋‍👩🏽"),
        Item("👩🏻‍❤️‍💋‍👩🏾"), Item("👩🏻‍❤️‍💋‍👩🏿"), Item("👩🏼‍❤️‍💋‍👩🏻"), Item("👩🏼‍❤️‍💋‍👩🏼"), Item("👩🏼‍❤️‍💋‍👩🏽"), Item("👩🏼‍❤️‍💋‍👩🏾"), Item("👩🏼‍❤️‍💋‍👩🏿"), Item("👩🏽‍❤️‍💋‍👩🏻"),
        Item("👩🏽‍❤️‍💋‍👩🏼"), Item("👩🏽‍❤️‍💋‍👩🏽"), Item("👩🏽‍❤️‍💋‍👩🏾"), Item("👩🏽‍❤️‍💋‍👩🏿"), Item("👩🏾‍❤️‍💋‍👩🏻"), Item("👩🏾‍❤️‍💋‍👩🏼"), Item("👩🏾‍❤️‍💋‍👩🏽"), Item("👩🏾‍❤️‍💋‍👩🏾"),
        Item("👩🏾‍❤️‍💋‍👩🏿"), Item("👩🏿‍❤️‍💋‍👩🏻"), Item("👩🏿‍❤️‍💋‍👩🏼"), Item("👩🏿‍❤️‍💋‍👩🏽"), Item("👩🏿‍❤️‍💋‍👩🏾"), Item("👩🏿‍❤️‍💋‍👩🏿"), Item("💑"), Item("💑🏻"),
        Item("💑🏼"), Item("💑🏽"), Item("💑🏾"), Item("💑🏿"), Item("🧑🏻‍❤️‍🧑🏼"), Item("🧑🏻‍❤️‍🧑🏽"), Item("🧑🏻‍❤️‍🧑🏾"), Item("🧑🏻‍❤️‍🧑🏿"),
        Item("🧑🏼‍❤️‍🧑🏻"), Item("🧑🏼‍❤️‍🧑🏽"), Item("🧑🏼‍❤️‍🧑🏾"), Item("🧑🏼‍❤️‍🧑🏿"), Item("🧑🏽‍❤️‍🧑🏻"), Item("🧑🏽‍❤️‍🧑🏼"), Item("🧑🏽‍❤️‍🧑🏾"), Item("🧑🏽‍❤️‍🧑🏿"),
        Item("🧑🏾‍❤️‍🧑🏻"), Item("🧑🏾‍❤️‍🧑🏼"), Item("🧑🏾‍❤️‍🧑🏽"), Item("🧑🏾‍❤️‍🧑🏿"), Item("🧑🏿‍❤️‍🧑🏻"), Item("🧑🏿‍❤️‍🧑🏼"), Item("🧑🏿‍❤️‍🧑🏽"), Item("🧑🏿‍❤️‍🧑🏾"),
        Item("👩‍❤️‍👨"), Item("👩🏻‍❤️‍👨🏻"), Item("👩🏻‍❤️‍👨🏼"), Item("👩🏻‍❤️‍👨🏽"), Item("👩🏻‍❤️‍👨🏾"), Item("👩🏻‍❤️‍👨🏿"), Item("👩🏼‍❤️‍👨🏻"), Item("👩🏼‍❤️‍👨🏼"),
        Item("👩🏼‍❤️‍👨🏽"), Item("👩🏼‍❤️‍👨🏾"), Item("👩🏼‍❤️‍👨🏿"), Item("👩🏽‍❤️‍👨🏻"), Item("👩🏽‍❤️‍👨🏼"), Item("👩🏽‍❤️‍👨🏽"), Item("👩🏽‍❤️‍👨🏾"), Item("👩🏽‍❤️‍👨🏿"),
        Item("👩🏾‍❤️‍👨🏻"), Item("👩🏾‍❤️‍👨🏼"), Item("👩🏾‍❤️‍👨🏽"), Item("👩🏾‍❤️‍👨🏾"), Item("👩🏾‍❤️‍👨🏿"), Item("👩🏿‍❤️‍👨🏻"), Item("👩🏿‍❤️‍👨🏼"), Item("👩🏿‍❤️‍👨🏽"),
        Item("👩🏿‍❤️‍👨🏾"), Item("👩🏿‍❤️‍👨🏿"), Item("👨‍❤️‍👨"), Item("👨🏻‍❤️‍👨🏻"), Item("👨🏻‍❤️‍👨🏼"), Item("👨🏻‍❤️‍👨🏽"), Item("👨🏻‍❤️‍👨🏾"), Item("👨🏻‍❤️‍👨🏿"),
        Item("👨🏼‍❤️‍👨🏻"), Item("👨🏼‍❤️‍👨🏼"), Item("👨🏼‍❤️‍👨🏽"), Item("👨🏼‍❤️‍👨🏾"), Item("👨🏼‍❤️‍👨🏿"), Item("👨🏽‍❤️‍👨🏻"), Item("👨🏽‍❤️‍👨🏼"), Item("👨🏽‍❤️‍👨🏽"),
        Item("👨🏽‍❤️‍👨🏾"), Item("👨🏽‍❤️‍👨🏿"), Item("👨🏾‍❤️‍👨🏻"), Item("👨🏾‍❤️‍👨🏼"), Item("👨🏾‍❤️‍👨🏽"), Item("👨🏾‍❤️‍👨🏾"), Item("👨🏾‍❤️‍👨🏿"), Item("👨🏿‍❤️‍👨🏻"),
        Item("👨🏿‍❤️‍👨🏼"), Item("👨🏿‍❤️‍👨🏽"), Item("👨🏿‍❤️‍👨🏾"), Item("👨🏿‍❤️‍👨🏿"), Item("👩‍❤️‍👩"), Item("👩🏻‍❤️‍👩🏻"), Item("👩🏻‍❤️‍👩🏼"), Item("👩🏻‍❤️‍👩🏽"),
        Item("👩🏻‍❤️‍👩🏾"), Item("👩🏻‍❤️‍👩🏿"), Item("👩🏼‍❤️‍👩🏻"), Item("👩🏼‍❤️‍👩🏼"), Item("👩🏼‍❤️‍👩🏽"), Item("👩🏼‍❤️‍👩🏾"), Item("👩🏼‍❤️‍👩🏿"), Item("👩🏽‍❤️‍👩🏻"),
        Item("👩🏽‍❤️‍👩🏼"), Item("👩🏽‍❤️‍👩🏽"), Item("👩🏽‍❤️‍👩🏾"), Item("👩🏽‍❤️‍👩🏿"), Item("👩🏾‍❤️‍👩🏻"), Item("👩🏾‍❤️‍👩🏼"), Item("👩🏾‍❤️‍👩🏽"), Item("👩🏾‍❤️‍👩🏾"),
        Item("👩🏾‍❤️‍👩🏿"), Item("👩🏿‍❤️‍👩🏻"), Item("👩🏿‍❤️‍👩🏼"), Item("👩🏿‍❤️‍👩🏽"), Item("👩🏿‍❤️‍👩🏾"), Item("👩🏿‍❤️‍👩🏿"), Item("👨‍👩‍👦"), Item("👨‍👩‍👧"),
        Item("👨‍👩‍👧‍👦"), Item("👨‍👩‍👦‍👦"), Item("👨‍👩‍👧‍👧"), Item("👨‍👨‍👦"), Item("👨‍👨‍👧"), Item("👨‍👨‍👧‍👦"), Item("👨‍👨‍👦‍👦"), Item("👨‍👨‍👧‍👧"),
        Item("👩‍👩‍👦"), Item("👩‍👩‍👧"), Item("👩‍👩‍👧‍👦"), Item("👩‍👩‍👦‍👦"), Item("👩‍👩‍👧‍👧"), Item("👨‍👦"), Item("👨‍👦‍👦"), Item("👨‍👧"),
        Item("👨‍👧‍👦"), Item("👨‍👧‍👧"), Item("👩‍👦"), Item("👩‍👦‍👦"), Item("👩‍👧"), Item("👩‍👧‍👦"), Item("👩‍👧‍👧"), Item("🗣️"),
        Item("👤"), Item("👥"), Item("🫂"), Item("👪"), Item("🧑‍🧑‍🧒"), Item("🧑‍🧑‍🧒‍🧒"), Item("🧑‍🧒"), Item("🧑‍🧒‍🧒"),
        Item("👣"), Item("🫆"),
        ]
        case .animalsAndNature: return [
        Item("🐵"), Item("🐒"), Item("🦍"), Item("🦧"), Item("🐶"), Item("🐕"), Item("🦮"), Item("🐕‍🦺"),
        Item("🐩"), Item("🐺"), Item("🦊"), Item("🦝"), Item("🐱"), Item("🐈"), Item("🐈‍⬛"), Item("🦁"),
        Item("🐯"), Item("🐅"), Item("🐆"), Item("🐴"), Item("🫎"), Item("🫏"), Item("🐎"), Item("🦄"),
        Item("🦓"), Item("🦌"), Item("🦬"), Item("🐮"), Item("🐂"), Item("🐃"), Item("🐄"), Item("🐷"),
        Item("🐖"), Item("🐗"), Item("🐽"), Item("🐏"), Item("🐑"), Item("🐐"), Item("🐪"), Item("🐫"),
        Item("🦙"), Item("🦒"), Item("🐘"), Item("🦣"), Item("🦏"), Item("🦛"), Item("🐭"), Item("🐁"),
        Item("🐀"), Item("🐹"), Item("🐰"), Item("🐇"), Item("🐿️"), Item("🦫"), Item("🦔"), Item("🦇"),
        Item("🐻"), Item("🐻‍❄️"), Item("🐨"), Item("🐼"), Item("🦥"), Item("🦦"), Item("🦨"), Item("🦘"),
        Item("🦡"), Item("🐾"), Item("🦃"), Item("🐔"), Item("🐓"), Item("🐣"), Item("🐤"), Item("🐥"),
        Item("🐦"), Item("🐧"), Item("🕊️"), Item("🦅"), Item("🦆"), Item("🦢"), Item("🦉"), Item("🦤"),
        Item("🪶"), Item("🦩"), Item("🦚"), Item("🦜"), Item("🪽"), Item("🐦‍⬛"), Item("🪿"), Item("🐦‍🔥"),
        Item("🐸"), Item("🐊"), Item("🐢"), Item("🦎"), Item("🐍"), Item("🐲"), Item("🐉"), Item("🦕"),
        Item("🦖"), Item("🐳"), Item("🐋"), Item("🐬"), Item("🫍"), Item("🦭"), Item("🐟"), Item("🐠"),
        Item("🐡"), Item("🦈"), Item("🐙"), Item("🐚"), Item("🪸"), Item("🪼"), Item("🦀"), Item("🦞"),
        Item("🦐"), Item("🦑"), Item("🦪"), Item("🐌"), Item("🦋"), Item("🐛"), Item("🐜"),
        Item("🐝"), Item("🪲"), Item("🐞"), Item("🦗"), Item("🪳"), Item("🕷️"), Item("🕸️"), Item("🦂"),
        Item("🦟"), Item("🪰"), Item("🪱"), Item("🦠"), Item("💐"), Item("🌸"), Item("💮"), Item("🪷"),
        Item("🏵️"), Item("🌹"), Item("🥀"), Item("🌺"), Item("🌻"), Item("🌼"), Item("🌷"), Item("🪻"),
        Item("🌱"), Item("🪴"), Item("🌲"), Item("🌳"), Item("🌴"), Item("🌵"), Item("🌾"), Item("🌿"),
        Item("☘️"), Item("🍀"), Item("🍁"), Item("🍂"), Item("🍃"), Item("🪹"), Item("🪺"), Item("🍄"),
        Item("🪾"),
        ]
        case .foodAndDrink: return [
        Item("🍇"), Item("🍈"), Item("🍉"), Item("🍊"), Item("🍋"), Item("🍋‍🟩"), Item("🍌"), Item("🍍"),
        Item("🥭"), Item("🍎"), Item("🍏"), Item("🍐"), Item("🍑"), Item("🍒"), Item("🍓"), Item("🫐"),
        Item("🥝"), Item("🍅"), Item("🫒"), Item("🥥"), Item("🥑"), Item("🍆"), Item("🥔"), Item("🥕"),
        Item("🌽"), Item("🌶️"), Item("🫑"), Item("🥒"), Item("🥬"), Item("🥦"), Item("🧄"),
        Item("🧅"), Item("🥜"), Item("🫘"), Item("🌰"), Item("🫚"), Item("🫛"), Item("🍄‍🟫"), Item("🫜"),
        Item("🍞"), Item("🥐"), Item("🥖"), Item("🫓"), Item("🥨"), Item("🥯"), Item("🥞"), Item("🧇"),
        Item("🧀"), Item("🍖"), Item("🍗"), Item("🥩"), Item("🥓"), Item("🍔"), Item("🍟"), Item("🍕"),
        Item("🌭"), Item("🥪"), Item("🌮"), Item("🌯"), Item("🫔"), Item("🥙"), Item("🧆"), Item("🥚"),
        Item("🍳"), Item("🥘"), Item("🍲"), Item("🫕"), Item("🥣"), Item("🥗"), Item("🍿"), Item("🧈"),
        Item("🧂"), Item("🥫"), Item("🍱"), Item("🍘"), Item("🍙"), Item("🍚"), Item("🍛"), Item("🍜"),
        Item("🍝"), Item("🍠"), Item("🍢"), Item("🍣"), Item("🍤"), Item("🍥"), Item("🥮"), Item("🍡"),
        Item("🥟"), Item("🥠"), Item("🥡"), Item("🍦"), Item("🍧"), Item("🍨"), Item("🍩"), Item("🍪"),
        Item("🎂"), Item("🍰"), Item("🧁"), Item("🥧"), Item("🍫"), Item("🍬"), Item("🍭"), Item("🍮"),
        Item("🍯"), Item("🍼"), Item("🥛"), Item("☕"), Item("🫖"), Item("🍵"), Item("🍶"), Item("🍾"),
        Item("🍷"), Item("🍸"), Item("🍹"), Item("🍺"), Item("🍻"), Item("🥂"), Item("🥃"), Item("🫗"),
        Item("🥤"), Item("🧋"), Item("🧃"), Item("🧉"), Item("🧊"), Item("🥢"), Item("🍽️"), Item("🍴"),
        Item("🥄"), Item("🔪"), Item("🫙"), Item("🏺"),
        ]
        case .travelAndPlaces: return [
        Item("🌍"), Item("🌎"), Item("🌏"), Item("🌐"), Item("🗺️"), Item("🗾"), Item("🧭"), Item("🏔️"),
        Item("⛰️"), Item("🛘"), Item("🌋"), Item("🗻"), Item("🏕️"), Item("🏖️"), Item("🏜️"), Item("🏝️"),
        Item("🏞️"), Item("🏟️"), Item("🏛️"), Item("🏗️"), Item("🧱"), Item("🪨"), Item("🪵"), Item("🛖"),
        Item("🏘️"), Item("🏚️"), Item("🏠"), Item("🏡"), Item("🏢"), Item("🏣"), Item("🏤"), Item("🏥"),
        Item("🏦"), Item("🏨"), Item("🏩"), Item("🏪"), Item("🏫"), Item("🏬"), Item("🏭"), Item("🏯"),
        Item("🏰"), Item("💒"), Item("🗼"), Item("🗽"), Item("⛪"), Item("🕌"), Item("🛕"), Item("🕍"),
        Item("⛩️"), Item("🕋"), Item("⛲"), Item("⛺"), Item("🌁"), Item("🌃"), Item("🏙️"), Item("🌄"),
        Item("🌅"), Item("🌆"), Item("🌇"), Item("🌉"), Item("♨️"), Item("🎠"), Item("🛝"), Item("🎡"),
        Item("🎢"), Item("💈"), Item("🎪"), Item("🚂"), Item("🚃"), Item("🚄"), Item("🚅"), Item("🚆"),
        Item("🚇"), Item("🚈"), Item("🚉"), Item("🚊"), Item("🚝"), Item("🚞"), Item("🚋"), Item("🚌"),
        Item("🚍"), Item("🚎"), Item("🚐"), Item("🚑"), Item("🚒"), Item("🚓"), Item("🚔"), Item("🚕"),
        Item("🚖"), Item("🚗"), Item("🚘"), Item("🚙"), Item("🛻"), Item("🚚"), Item("🚛"), Item("🚜"),
        Item("🏎️"), Item("🏍️"), Item("🛵"), Item("🦽"), Item("🦼"), Item("🛺"), Item("🚲"), Item("🛴"),
        Item("🛹"), Item("🛼"), Item("🚏"), Item("🛣️"), Item("🛤️"), Item("🛢️"), Item("⛽"), Item("🛞"),
        Item("🚨"), Item("🚥"), Item("🚦"), Item("🛑"), Item("🚧"), Item("⚓"), Item("🛟"),
        Item("⛵"), Item("🛶"), Item("🚤"), Item("🛳️"), Item("⛴️"), Item("🛥️"), Item("🚢"), Item("✈️"),
        Item("🛩️"), Item("🛫"), Item("🛬"), Item("🪂"), Item("💺"), Item("🚁"), Item("🚟"), Item("🚠"),
        Item("🚡"), Item("🛰️"), Item("🚀"), Item("🛸"), Item("🛎️"), Item("🧳"), Item("⌛"), Item("⏳"),
        Item("⌚"), Item("⏰"), Item("⏱️"), Item("⏲️"), Item("🕰️"), Item("🕛"), Item("🕧"), Item("🕐"),
        Item("🕜"), Item("🕑"), Item("🕝"), Item("🕒"), Item("🕞"), Item("🕓"), Item("🕟"), Item("🕔"),
        Item("🕠"), Item("🕕"), Item("🕡"), Item("🕖"), Item("🕢"), Item("🕗"), Item("🕣"), Item("🕘"),
        Item("🕤"), Item("🕙"), Item("🕥"), Item("🕚"), Item("🕦"), Item("🌑"), Item("🌒"), Item("🌓"),
        Item("🌔"), Item("🌕"), Item("🌖"), Item("🌗"), Item("🌘"), Item("🌙"), Item("🌚"), Item("🌛"),
        Item("🌜"), Item("🌡️"), Item("☀️"), Item("🌝"), Item("🌞"), Item("🪐"), Item("⭐"), Item("🌟"),
        Item("🌠"), Item("🌌"), Item("☁️"), Item("⛅"), Item("⛈️"), Item("🌤️"), Item("🌥️"), Item("🌦️"),
        Item("🌧️"), Item("🌨️"), Item("🌩️"), Item("🌪️"), Item("🌫️"), Item("🌬️"), Item("🌀"), Item("🌈"),
        Item("🌂"), Item("☂️"), Item("☔"), Item("⛱️"), Item("⚡"), Item("❄️"), Item("☃️"), Item("⛄"),
        Item("☄️"), Item("🔥"), Item("💧"), Item("🌊"),
        ]
        case .activities: return [
        Item("🎃"), Item("🎄"), Item("🎆"), Item("🎇"), Item("🧨"), Item("✨"), Item("🎈"), Item("🎉"),
        Item("🎊"), Item("🎋"), Item("🎍"), Item("🎎"), Item("🎏"), Item("🎐"), Item("🎑"), Item("🧧"),
        Item("🎀"), Item("🎁"), Item("🎗️"), Item("🎟️"), Item("🎫"), Item("🎖️"), Item("🏆"), Item("🏅"),
        Item("🥇"), Item("🥈"), Item("🥉"), Item("⚽"), Item("⚾"), Item("🥎"), Item("🏀"), Item("🏐"),
        Item("🏈"), Item("🏉"), Item("🎾"), Item("🥏"), Item("🎳"), Item("🏏"), Item("🏑"), Item("🏒"),
        Item("🥍"), Item("🏓"), Item("🏸"), Item("🥊"), Item("🥋"), Item("🥅"), Item("⛳"), Item("⛸️"),
        Item("🎣"), Item("🤿"), Item("🎽"), Item("🎿"), Item("🛷"), Item("🥌"), Item("🎯"), Item("🪀"),
        Item("🪁"), Item("🔫"), Item("🎱"), Item("🔮"), Item("🪄"), Item("🎮"), Item("🕹️"), Item("🎰"),
        Item("🎲"), Item("🧩"), Item("🧸"), Item("🪅"), Item("🪩"), Item("🪆"), Item("♠️"), Item("♥️"),
        Item("♦️"), Item("♣️"), Item("♟️"), Item("🃏"), Item("🀄"), Item("🎴"), Item("🎭"), Item("🖼️"),
        Item("🎨"), Item("🧵"), Item("🪡"), Item("🧶"), Item("🪢"),
        ]
        case .objects: return [
        Item("👓"), Item("🕶️"), Item("🥽"), Item("🥼"), Item("🦺"), Item("👔"), Item("👕"), Item("👖"),
        Item("🧣"), Item("🧤"), Item("🧥"), Item("🧦"), Item("👗"), Item("👘"), Item("🥻"), Item("🩱"),
        Item("🩲"), Item("🩳"), Item("👙"), Item("👚"), Item("🪭"), Item("👛"), Item("👜"), Item("👝"),
        Item("🛍️"), Item("🎒"), Item("🩴"), Item("👞"), Item("👟"), Item("🥾"), Item("🥿"), Item("👠"),
        Item("👡"), Item("🩰"), Item("👢"), Item("🪮"), Item("👑"), Item("👒"), Item("🎩"), Item("🎓"),
        Item("🧢"), Item("🪖"), Item("⛑️"), Item("📿"), Item("💄"), Item("💍"), Item("💎"), Item("🔇"),
        Item("🔈"), Item("🔉"), Item("🔊"), Item("📢"), Item("📣"), Item("📯"), Item("🔔"), Item("🔕"),
        Item("🎼"), Item("🎵"), Item("🎶"), Item("🎙️"), Item("🎚️"), Item("🎛️"), Item("🎤"), Item("🎧"),
        Item("📻"), Item("🎷"), Item("🎺"), Item("🪊"), Item("🪗"), Item("🎸"), Item("🎹"), Item("🎻"),
        Item("🪕"), Item("🥁"), Item("🪘"), Item("🪇"), Item("🪈"), Item("🪉"), Item("📱"), Item("📲"),
        Item("☎️"), Item("📞"), Item("📟"), Item("📠"), Item("🔋"), Item("🪫"), Item("🔌"), Item("💻"),
        Item("🖥️"), Item("🖨️"), Item("⌨️"), Item("🖱️"), Item("🖲️"), Item("💽"), Item("💾"), Item("💿"),
        Item("📀"), Item("🧮"), Item("🎥"), Item("🎞️"), Item("📽️"), Item("🎬"), Item("📺"), Item("📷"),
        Item("📸"), Item("📹"), Item("📼"), Item("🔍"), Item("🔎"), Item("🕯️"), Item("💡"), Item("🔦"),
        Item("🏮"), Item("🪔"), Item("📔"), Item("📕"), Item("📖"), Item("📗"), Item("📘"), Item("📙"),
        Item("📚"), Item("📓"), Item("📒"), Item("📃"), Item("📜"), Item("📄"), Item("📰"), Item("🗞️"),
        Item("📑"), Item("🔖"), Item("🏷️"), Item("🪙"), Item("💰"), Item("🪎"), Item("💴"), Item("💵"),
        Item("💶"), Item("💷"), Item("💸"), Item("💳"), Item("🧾"), Item("💹"), Item("✉️"), Item("📧"),
        Item("📨"), Item("📩"), Item("📤"), Item("📥"), Item("📦"), Item("📫"), Item("📪"), Item("📬"),
        Item("📭"), Item("📮"), Item("🗳️"), Item("✏️"), Item("✒️"), Item("🖋️"), Item("🖊️"), Item("🖌️"),
        Item("🖍️"), Item("📝"), Item("💼"), Item("📁"), Item("📂"), Item("🗂️"), Item("📅"),
        Item("📆"), Item("🗒️"), Item("🗓️"), Item("📇"), Item("📈"), Item("📉"), Item("📊"), Item("📋"),
        Item("📌"), Item("📍"), Item("📎"), Item("🖇️"), Item("📏"), Item("📐"), Item("✂️"), Item("🗃️"),
        Item("🗄️"), Item("🗑️"), Item("🔒"), Item("🔓"), Item("🔏"), Item("🔐"), Item("🔑"), Item("🗝️"),
        Item("🔨"), Item("🪓"), Item("⛏️"), Item("⚒️"), Item("🛠️"), Item("🗡️"), Item("⚔️"),
        Item("💣"), Item("🪃"), Item("🏹"), Item("🛡️"), Item("🪚"), Item("🔧"), Item("🪛"), Item("🔩"),
        Item("⚙️"), Item("🗜️"), Item("⚖️"), Item("🦯"), Item("🔗"), Item("⛓️‍💥"), Item("⛓️"), Item("🪝"),
        Item("🧰"), Item("🧲"), Item("🪜"), Item("🪏"), Item("⚗️"), Item("🧪"), Item("🧫"), Item("🧬"),
        Item("🔬"), Item("🔭"), Item("📡"), Item("💉"), Item("🩸"), Item("💊"), Item("🩹"), Item("🩼"),
        Item("🩺"), Item("🩻"), Item("🚪"), Item("🛗"), Item("🪞"), Item("🪟"), Item("🛏️"), Item("🛋️"),
        Item("🪑"), Item("🚽"), Item("🪠"), Item("🚿"), Item("🛁"), Item("🪤"), Item("🪒"), Item("🧴"),
        Item("🧷"), Item("🧹"), Item("🧺"), Item("🧻"), Item("🪣"), Item("🧼"), Item("🫧"), Item("🪥"),
        Item("🧽"), Item("🧯"), Item("🛒"), Item("🚬"), Item("⚰️"), Item("🪦"), Item("⚱️"), Item("🧿"),
        Item("🪬"), Item("🗿"), Item("🪧"), Item("🪪"),
        ]
        case .symbols: return [
        Item("🏧"), Item("🚮"), Item("🚰"), Item("♿"), Item("🚹"), Item("🚺"), Item("🚻"), Item("🚼"),
        Item("🚾"), Item("🛂"), Item("🛃"), Item("🛄"), Item("🛅"), Item("⚠️"), Item("🚸"), Item("⛔"),
        Item("🚫"), Item("🚳"), Item("🚭"), Item("🚯"), Item("🚱"), Item("🚷"), Item("📵"), Item("🔞"),
        Item("☢️"), Item("☣️"), Item("⬆️"), Item("↗️"), Item("➡️"), Item("↘️"), Item("⬇️"), Item("↙️"),
        Item("⬅️"), Item("↖️"), Item("↕️"), Item("↔️"), Item("↩️"), Item("↪️"), Item("⤴️"), Item("⤵️"),
        Item("🔃"), Item("🔄"), Item("🔙"), Item("🔚"), Item("🔛"), Item("🔜"), Item("🔝"), Item("🛐"),
        Item("⚛️"), Item("🕉️"), Item("✡️"), Item("☸️"), Item("☯️"), Item("✝️"), Item("☦️"), Item("☪️"),
        Item("☮️"), Item("🕎"), Item("🔯"), Item("🪯"), Item("♈"), Item("♉"), Item("♊"), Item("♋"),
        Item("♌"), Item("♍"), Item("♎"), Item("♏"), Item("♐"), Item("♑"), Item("♒"), Item("♓"),
        Item("⛎"), Item("🔀"), Item("🔁"), Item("🔂"), Item("▶️"), Item("⏩"), Item("⏭️"), Item("⏯️"),
        Item("◀️"), Item("⏪"), Item("⏮️"), Item("🔼"), Item("⏫"), Item("🔽"), Item("⏬"), Item("⏸️"),
        Item("⏹️"), Item("⏺️"), Item("⏏️"), Item("🎦"), Item("🔅"), Item("🔆"), Item("📶"), Item("🛜"),
        Item("📳"), Item("📴"), Item("♀️"), Item("♂️"), Item("⚧️"), Item("✖️"), Item("➕"), Item("➖"),
        Item("➗"), Item("🟰"), Item("♾️"), Item("‼️"), Item("⁉️"), Item("❓"), Item("❔"), Item("❕"),
        Item("❗"), Item("〰️"), Item("💱"), Item("💲"), Item("⚕️"), Item("♻️"), Item("⚜️"), Item("🔱"),
        Item("📛"), Item("🔰"), Item("⭕"), Item("✅"), Item("☑️"), Item("✔️"), Item("❌"), Item("❎"),
        Item("➰"), Item("➿"), Item("〽️"), Item("✳️"), Item("✴️"), Item("❇️"), Item("©️"), Item("®️"),
        Item("™️"), Item("🫟"), Item("#️⃣"), Item("*️⃣"), Item("0️⃣"), Item("1️⃣"), Item("2️⃣"), Item("3️⃣"),
        Item("4️⃣"), Item("5️⃣"), Item("6️⃣"), Item("7️⃣"), Item("8️⃣"), Item("9️⃣"), Item("🔟"), Item("🔠"),
        Item("🔡"), Item("🔢"), Item("🔣"), Item("🔤"), Item("🅰️"), Item("🆎"), Item("🅱️"), Item("🆑"),
        Item("🆒"), Item("🆓"), Item("ℹ️"), Item("🆔"), Item("Ⓜ️"), Item("🆕"), Item("🆖"), Item("🅾️"),
        Item("🆗"), Item("🅿️"), Item("🆘"), Item("🆙"), Item("🆚"), Item("🈁"), Item("🈂️"), Item("🈷️"),
        Item("🈶"), Item("🈯"), Item("🉐"), Item("🈹"), Item("🈚"), Item("🈲"), Item("🉑"), Item("🈸"),
        Item("🈴"), Item("🈳"), Item("㊗️"), Item("㊙️"), Item("🈺"), Item("🈵"), Item("🔴"), Item("🟠"),
        Item("🟡"), Item("🟢"), Item("🔵"), Item("🟣"), Item("🟤"), Item("⚫"), Item("⚪"), Item("🟥"),
        Item("🟧"), Item("🟨"), Item("🟩"), Item("🟦"), Item("🟪"), Item("🟫"), Item("⬛"), Item("⬜"),
        Item("◼️"), Item("◻️"), Item("◾"), Item("◽"), Item("▪️"), Item("▫️"), Item("🔶"), Item("🔷"),
        Item("🔸"), Item("🔹"), Item("🔺"), Item("🔻"), Item("💠"), Item("🔘"), Item("🔳"), Item("🔲"),
        ]
        case .flags: return [
        Item("🏁"), Item("🚩"), Item("🎌"), Item("🏴"), Item("🏳️"), Item("🏳️‍🌈"), Item("🏳️‍⚧️"), Item("🏴‍☠️"),
        Item("🇦🇨"), Item("🇦🇩"), Item("🇦🇪"), Item("🇦🇫"), Item("🇦🇬"), Item("🇦🇮"), Item("🇦🇱"), Item("🇦🇲"),
        Item("🇦🇴"), Item("🇦🇶"), Item("🇦🇷"), Item("🇦🇸"), Item("🇦🇹"), Item("🇦🇺"), Item("🇦🇼"), Item("🇦🇽"),
        Item("🇦🇿"), Item("🇧🇦"), Item("🇧🇧"), Item("🇧🇩"), Item("🇧🇪"), Item("🇧🇫"), Item("🇧🇬"), Item("🇧🇭"),
        Item("🇧🇮"), Item("🇧🇯"), Item("🇧🇱"), Item("🇧🇲"), Item("🇧🇳"), Item("🇧🇴"), Item("🇧🇶"), Item("🇧🇷"),
        Item("🇧🇸"), Item("🇧🇹"), Item("🇧🇻"), Item("🇧🇼"), Item("🇧🇾"), Item("🇧🇿"), Item("🇨🇦"), Item("🇨🇨"),
        Item("🇨🇩"), Item("🇨🇫"), Item("🇨🇬"), Item("🇨🇭"), Item("🇨🇮"), Item("🇨🇰"), Item("🇨🇱"), Item("🇨🇲"),
        Item("🇨🇳"), Item("🇨🇴"), Item("🇨🇵"), Item("🇨🇶"), Item("🇨🇷"), Item("🇨🇺"), Item("🇨🇻"), Item("🇨🇼"),
        Item("🇨🇽"), Item("🇨🇾"), Item("🇨🇿"), Item("🇩🇪"), Item("🇩🇬"), Item("🇩🇯"), Item("🇩🇰"), Item("🇩🇲"),
        Item("🇩🇴"), Item("🇩🇿"), Item("🇪🇦"), Item("🇪🇨"), Item("🇪🇪"), Item("🇪🇬"), Item("🇪🇭"), Item("🇪🇷"),
        Item("🇪🇸"), Item("🇪🇹"), Item("🇪🇺"), Item("🇫🇮"), Item("🇫🇯"), Item("🇫🇰"), Item("🇫🇲"), Item("🇫🇴"),
        Item("🇫🇷"), Item("🇬🇦"), Item("🇬🇧"), Item("🇬🇩"), Item("🇬🇪"), Item("🇬🇫"), Item("🇬🇬"), Item("🇬🇭"),
        Item("🇬🇮"), Item("🇬🇱"), Item("🇬🇲"), Item("🇬🇳"), Item("🇬🇵"), Item("🇬🇶"), Item("🇬🇷"), Item("🇬🇸"),
        Item("🇬🇹"), Item("🇬🇺"), Item("🇬🇼"), Item("🇬🇾"), Item("🇭🇰"), Item("🇭🇲"), Item("🇭🇳"), Item("🇭🇷"),
        Item("🇭🇹"), Item("🇭🇺"), Item("🇮🇨"), Item("🇮🇩"), Item("🇮🇪"), Item("🇮🇱"), Item("🇮🇲"), Item("🇮🇳"),
        Item("🇮🇴"), Item("🇮🇶"), Item("🇮🇷"), Item("🇮🇸"), Item("🇮🇹"), Item("🇯🇪"), Item("🇯🇲"), Item("🇯🇴"),
        Item("🇯🇵"), Item("🇰🇪"), Item("🇰🇬"), Item("🇰🇭"), Item("🇰🇮"), Item("🇰🇲"), Item("🇰🇳"), Item("🇰🇵"),
        Item("🇰🇷"), Item("🇰🇼"), Item("🇰🇾"), Item("🇰🇿"), Item("🇱🇦"), Item("🇱🇧"), Item("🇱🇨"), Item("🇱🇮"),
        Item("🇱🇰"), Item("🇱🇷"), Item("🇱🇸"), Item("🇱🇹"), Item("🇱🇺"), Item("🇱🇻"), Item("🇱🇾"), Item("🇲🇦"),
        Item("🇲🇨"), Item("🇲🇩"), Item("🇲🇪"), Item("🇲🇫"), Item("🇲🇬"), Item("🇲🇭"), Item("🇲🇰"), Item("🇲🇱"),
        Item("🇲🇲"), Item("🇲🇳"), Item("🇲🇴"), Item("🇲🇵"), Item("🇲🇶"), Item("🇲🇷"), Item("🇲🇸"), Item("🇲🇹"),
        Item("🇲🇺"), Item("🇲🇻"), Item("🇲🇼"), Item("🇲🇽"), Item("🇲🇾"), Item("🇲🇿"), Item("🇳🇦"), Item("🇳🇨"),
        Item("🇳🇪"), Item("🇳🇫"), Item("🇳🇬"), Item("🇳🇮"), Item("🇳🇱"), Item("🇳🇴"), Item("🇳🇵"), Item("🇳🇷"),
        Item("🇳🇺"), Item("🇳🇿"), Item("🇴🇲"), Item("🇵🇦"), Item("🇵🇪"), Item("🇵🇫"), Item("🇵🇬"), Item("🇵🇭"),
        Item("🇵🇰"), Item("🇵🇱"), Item("🇵🇲"), Item("🇵🇳"), Item("🇵🇷"), Item("🇵🇸"), Item("🇵🇹"), Item("🇵🇼"),
        Item("🇵🇾"), Item("🇶🇦"), Item("🇷🇪"), Item("🇷🇴"), Item("🇷🇸"), Item("🇷🇺"), Item("🇷🇼"), Item("🇸🇦"),
        Item("🇸🇧"), Item("🇸🇨"), Item("🇸🇩"), Item("🇸🇪"), Item("🇸🇬"), Item("🇸🇭"), Item("🇸🇮"), Item("🇸🇯"),
        Item("🇸🇰"), Item("🇸🇱"), Item("🇸🇲"), Item("🇸🇳"), Item("🇸🇴"), Item("🇸🇷"), Item("🇸🇸"), Item("🇸🇹"),
        Item("🇸🇻"), Item("🇸🇽"), Item("🇸🇾"), Item("🇸🇿"), Item("🇹🇦"), Item("🇹🇨"), Item("🇹🇩"), Item("🇹🇫"),
        Item("🇹🇬"), Item("🇹🇭"), Item("🇹🇯"), Item("🇹🇰"), Item("🇹🇱"), Item("🇹🇲"), Item("🇹🇳"), Item("🇹🇴"),
        Item("🇹🇷"), Item("🇹🇹"), Item("🇹🇻"), Item("🇹🇼"), Item("🇹🇿"), Item("🇺🇦"), Item("🇺🇬"), Item("🇺🇲"),
        Item("🇺🇳"), Item("🇺🇸"), Item("🇺🇾"), Item("🇺🇿"), Item("🇻🇦"), Item("🇻🇨"), Item("🇻🇪"), Item("🇻🇬"),
        Item("🇻🇮"), Item("🇻🇳"), Item("🇻🇺"), Item("🇼🇫"), Item("🇼🇸"), Item("🇽🇰"), Item("🇾🇪"), Item("🇾🇹"),
        Item("🇿🇦"), Item("🇿🇲"), Item("🇿🇼"), Item("🏴󠁧󠁢󠁥󠁮󠁧󠁿"), Item("🏴󠁧󠁢󠁳󠁣󠁴󠁿"), Item("🏴󠁧󠁢󠁷󠁬󠁳󠁿"),
        ]
        }
    }

    private static func allItems(for layer: KeyboardInputState.Layer) -> [Item] {
        switch layer {
        case .numbersMore:
            return ["-", "/", ":", ";", "(", ")", "¥", "&", "@", "\"", "#", "%", "^", "*", "+", "=", "_", "\\", "|", "~", "<", ">", "$", "€", "£", "•"].map { Item($0) }
        case .symbols:
            return ["[", "]", "{", "}", "#", "%", "^", "*", "+", "=", "_", "\\", "|", "~", "<", ">", "$", "€", "£", "•", ".", ",", "?", "!", "'"].map { Item($0) }
        case .punctuation:
            return [",", ".", "?", "!", "'", ":", ";", "、", "…", "—", "，", "。", "？", "！"].map { Item($0) }
        case .emoji, .alphabet, .numbers:
            return []
        case .emoticons:
            return EmojiCategory.allCases.flatMap { emoticonItems(for: $0) }
        }
    }
}
