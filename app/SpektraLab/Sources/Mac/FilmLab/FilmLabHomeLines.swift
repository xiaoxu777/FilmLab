// A row owns all four translations and its conditions. No app or UI dependencies: the clock and RNG are inputs.
import Foundation

struct FilmLabHomeLine: Sendable {
    enum Slot: String, CaseIterable, Sendable { case lateNight, earlyMorning, morning, noon, afternoon, evening, night }
    enum Weekday: Int, CaseIterable, Sendable {
        case sunday = 1, monday, tuesday, wednesday, thursday, friday, saturday
        var name: String {
            switch self {
            case .sunday: "sunday"
            case .monday: "monday"
            case .tuesday: "tuesday"
            case .wednesday: "wednesday"
            case .thursday: "thursday"
            case .friday: "friday"
            case .saturday: "saturday"
            }
        }
    }
    enum Season: String, CaseIterable, Sendable { case spring, summer, autumn, winter }
    enum Bucket: CaseIterable, Sendable {
        case slot, day, season, unrestricted
        var weight: Int {
            switch self { case .slot: 55; case .day, .season: 20; case .unrestricted: 5 }
        }
    }

    let slots: Set<Slot>
    let days: Set<Weekday>
    let seasons: Set<Season>
    let zhHans: String
    let zhHant: String
    let ja: String
    let en: String

    init(_ slots: Set<Slot> = [], days: Set<Weekday> = [], seasons: Set<Season> = [],
         _ zhHans: String, _ zhHant: String, _ ja: String, _ en: String) {
        self.slots = slots; self.days = days; self.seasons = seasons
        self.zhHans = zhHans; self.zhHant = zhHant; self.ja = ja; self.en = en
    }

    var bucket: Bucket { !days.isEmpty ? .day : !seasons.isEmpty ? .season : !slots.isEmpty ? .slot : .unrestricted }

    func matches(_ context: FilmLabHomeLines.Context) -> Bool {
        (slots.isEmpty || slots.contains(context.slot)) && (days.isEmpty || days.contains(context.weekday))
            && (seasons.isEmpty || seasons.contains(context.season))
    }
}

enum FilmLabHomeLines {
    struct Context: Equatable, Sendable {
        let slot: FilmLabHomeLine.Slot
        let weekday: FilmLabHomeLine.Weekday
        let season: FilmLabHomeLine.Season
        // Keep the date too: returning a week later in the same slot is a new logical day.
        let logicalDay: Date
    }

    static func context(for date: Date, calendar: Calendar) -> Context {
        let hour = calendar.component(.hour, from: date)
        let slot: FilmLabHomeLine.Slot
        switch hour {
        case 5...7: slot = .earlyMorning
        case 8...10: slot = .morning
        case 11...13: slot = .noon
        case 14...16: slot = .afternoon
        case 17...19: slot = .evening
        case 20...22: slot = .night
        default: slot = .lateNight
        }
        // Calendar arithmetic preserves the local date across DST; subtracting 86,400 seconds would not.
        let day = hour < 5 ? calendar.date(byAdding: .day, value: -1, to: date)! : date
        let season: FilmLabHomeLine.Season
        switch calendar.component(.month, from: date) {
        case 3...5: season = .spring
        case 6...8: season = .summer
        case 9...11: season = .autumn
        default: season = .winter
        }
        return Context(slot: slot, weekday: .init(rawValue: calendar.component(.weekday, from: day))!,
                       season: season, logicalDay: calendar.startOfDay(for: day))
    }

    static func select<R: RandomNumberGenerator>(date: Date, calendar: Calendar,
                                                recentlyShown: [Int], using rng: inout R) -> Int {
        let context = context(for: date, calendar: calendar)
        let buckets = FilmLabHomeLine.Bucket.allCases.compactMap { bucket -> (FilmLabHomeLine.Bucket, [Int])? in
            let indices = all.indices.filter { all[$0].bucket == bucket && all[$0].matches(context) }
            return indices.isEmpty ? nil : (bucket, indices)
        }
        var ticket = Int.random(in: 0..<buckets.reduce(0) { $0 + $1.0.weight }, using: &rng)
        for (bucket, indices) in buckets {
            if ticket < bucket.weight {
                let fresh = indices.filter { !recentlyShown.contains($0) }
                // A small bucket can be all recent: then at least never the line shown last time.
                let others = indices.filter { $0 != recentlyShown.last }
                let pool = !fresh.isEmpty ? fresh : others.isEmpty ? indices : others
                return pool[Int.random(in: 0..<pool.count, using: &rng)]
            }
            ticket -= bucket.weight
        }
        preconditionFailure("Every date has unrestricted home lines")
    }

    static let all: [FilmLabHomeLine] = [
        // lateNight
        .init([.lateNight], "夜深了，夜猫子你好", "夜深了，夜貓子你好", "夜ふかしさん、こんばんは", "Hello, night owl"),
        .init([.lateNight], "还没睡呀", "還沒睡呀", "まだ起きてたの？", "Still up?"),
        .init([.lateNight], "这么晚了，别熬太久", "這麼晚了，別熬太久", "遅いし、あまり無理しないでね", "It's late, don't stay up too long"),
        .init([.lateNight], "夜里安静，慢慢看", "夜裡安靜，慢慢看", "静かな夜、ゆっくり眺めてね", "Quiet hours, take your time"),
        .init([.lateNight], "困了就去睡吧", "想睡就去睡吧", "眠くなったら寝ようね", "Sleepy? Off to bed with you"),
        .init([.lateNight], "照片跑不掉，先睡也行", "照片不會跑掉，先睡也行", "写真は逃げないし、先に寝ても大丈夫", "Photos can wait until you've slept"),
        .init([.lateNight], "夜猫子，喝口温水", "夜貓子，喝口溫開水", "夜ふかしさん、白湯をひと口", "Night owl, have some warm water"),
        .init([.lateNight], "月亮值夜班，你呢", "月亮值夜班，你呢", "月は夜勤中、あなたは？", "The moon's on night duty, and you?"),
        .init([.lateNight], "熬夜的话，记得歇眼", "熬夜的話，記得讓眼睛休息", "夜ふかしするなら、目も休めてね", "Up late? Give your eyes a break"),
        .init([.lateNight], "这会儿最清净", "這時候最清靜", "今がいちばん静かだね", "The quietest hours"),
        .init([.lateNight], "世界睡了，你还在", "世界睡了，你還在", "世界は夢の中、あなたはまだここに", "The world's asleep, you're still here"),
        .init([.lateNight], "再看一张就睡？", "再看一張就睡？", "あと一枚見たら寝る？", "One more photo, then bed?"),
        .init([.lateNight], "早点休息，晚安", "早點休息，晚安", "早めに休んでね、おやすみ", "Get some rest, good night"),
        .init([.lateNight], "深夜好，别太拼", "深夜好，別太拚", "夜ふけだね、頑張りすぎないで", "Late night? Go easy on yourself"),
        .init([.lateNight], "屏幕调暗点，护护眼", "螢幕調暗一點，讓眼睛舒服些", "画面を暗めに、目にやさしく", "Dim the screen, rest your eyes"),
        .init([.lateNight], "夜里的灵感，先记下", "夜裡的靈感，先記下", "夜のひらめきは、メモしておこう", "Save that late-night idea"),
        .init([.lateNight], "晚睡的你，也要好好的", "晚睡的你，也要好好的", "夜ふかしさんも、自分を大事にね", "Take care of yourself, night owl"),
        .init([.lateNight], "肚子饿了吗", "肚子餓了嗎", "おなか、すいてない？", "Feeling hungry?"),
        // earlyMorning
        .init([.earlyMorning], "早呀，起得真早", "早安，起得真早", "早いね、おはよう", "Morning, you're up early"),
        .init([.earlyMorning], "清晨好，天刚醒", "清晨好，天剛醒", "朝だね、空も目を覚ました", "Morning, the day's just waking up"),
        .init([.earlyMorning], "这么早就来啦", "這麼早就來啦", "こんなに早く来てくれたんだ", "Here so early?"),
        .init([.earlyMorning], "先伸个懒腰吧", "先伸個懶腰吧", "まずは、ぐーっと伸びよう", "How about a good stretch first?"),
        .init([.earlyMorning], "清晨很安静", "清晨很安靜", "朝は静かだね", "Mornings are quiet"),
        .init([.earlyMorning], "早安，慢慢醒", "早安，慢慢醒", "おはよう、ゆっくり目覚めてね", "Morning, wake up in your own time"),
        .init([.earlyMorning], "先喝口温水吧", "先喝口溫開水吧", "先に白湯をひと口どうぞ", "Have some warm water first"),
        .init([.earlyMorning], "早起能赶上好光", "早起能趕上好光", "早起きすると、いい光に会えるね", "Early birds can catch lovely light"),
        .init([.earlyMorning], "还早，不用急", "還早，不用急", "まだ早いし、焦らなくていいよ", "It's early, no hurry"),
        .init([.earlyMorning], "早起的鸟儿，你好", "早起的鳥兒，你好", "早起きさん、おはよう", "Hello, early bird"),
        .init([.earlyMorning], "打个哈欠也没关系", "打個呵欠也沒關係", "あくびが出ても、大丈夫", "A yawn is fine too"),
        .init([.earlyMorning], "清晨好，深呼吸", "清晨好，深呼吸", "朝だね、大きく深呼吸", "Morning, breathe deep"),
        // morning
        .init([.morning], "早上好", "早安", "おはよう", "Good morning"),
        .init([.morning], "记得吃早饭", "記得吃早餐", "朝ごはん、忘れずにね", "Don't skip breakfast"),
        .init([.morning], "上午好，慢慢来", "早安，慢慢來", "朝は、ゆっくりいこう", "Morning, take it easy"),
        .init([.morning], "今天也请多关照", "今天也請多關照", "今日もよろしくね", "Good to be here with you today"),
        .init([.morning], "早安，见到你真好", "早安，見到你真好", "おはよう、会えてうれしい", "Morning, so good to see you"),
        .init([.morning], "好好开始这一天", "好好開始這一天", "いい一日の始まりにしよう", "Let's make a good start today"),
        .init([.morning], "咖啡香的时间", "咖啡香的時間", "コーヒーの香りが似合う時間", "It's that coffee kind of hour"),
        .init([.morning], "上午的光很清亮", "上午的光很清亮", "午前の光は、澄んでいるね", "The morning light is so clear"),
        .init([.morning], "早安，愿今天顺顺的", "早安，希望今天順順的", "おはよう、穏やかな一日になるといいね", "Morning, hope today goes smoothly"),
        .init([.morning], "睡得还好吗", "睡得還好嗎", "よく眠れた？", "Did you sleep well?"),
        .init([.morning], "新鲜的早上，你好", "新鮮的早上，你好", "できたての朝だね", "Hello, fresh new morning"),
        .init([.morning], "上午好，肩膀放松", "早安，放鬆肩膀", "朝だね、肩の力を抜こう", "Morning, let your shoulders relax"),
        .init([.morning], "早安，先笑一个", "早安，先笑一個", "おはよう、まずはにっこり", "Morning, how about a smile?"),
        // noon
        .init([.noon], "中午好，该吃饭啦", "午安，該吃飯啦", "お昼だね、ごはんの時間だよ", "Hello, it's lunchtime"),
        .init([.noon], "午饭吃点好的", "午餐吃點好的", "お昼は、おいしいものを食べてね", "Have something good for lunch"),
        .init([.noon], "午安，歇一会儿", "午安，休息一下", "こんにちは、ちょっとひと休み", "Hello at noon, take a break"),
        .init([.noon], "别忙过了饭点", "別忙到忘了吃飯", "忙しくても、ごはんの時間は忘れずに", "Don't let lunchtime slip by"),
        .init([.noon], "饭后眯一小会儿", "飯後小睡一下", "食後は、ちょっとお昼寝", "A short nap after lunch sounds nice"),
        .init([.noon], "忙归忙，饭要吃", "忙歸忙，飯要吃", "忙しくても、ごはんは食べようね", "Busy or not, make time to eat"),
        .init([.noon], "正午光硬，先歇歇", "正午光線硬，先休息一下", "真昼の光は強いし、ひと休みしよう", "Harsh noon light, time for a break"),
        .init([.noon], "吃饱了再看照片", "吃飽了再看照片", "おなかを満たしてから、写真を見よう", "Eat first, photos after"),
        .init([.noon], "午安，喘口气", "午安，喘口氣", "お昼だね、ひと息つこう", "Midday, time to catch your breath"),
        .init([.noon], "中午好，喝点水", "午安，喝點水", "お昼だね、お水も飲もう", "Midday hello, have some water"),
        .init([.noon], "今天午饭吃什么", "今天午餐吃什麼", "今日のお昼は、何を食べる？", "What's for lunch today?"),
        .init([.noon], "太阳正高，午安", "太陽正高，午安", "太陽が高いね、こんにちは", "High noon, hello there"),
        // afternoon
        .init([.afternoon], "下午好", "午安", "こんにちは", "Good afternoon"),
        .init([.afternoon], "午后容易犯困呢", "午後容易想睡呢", "午後って、眠くなるよね", "Afternoons can make you sleepy"),
        .init([.afternoon], "起来走两步吧", "起來走動一下吧", "立ち上がって、少し歩こうか", "Get up and stretch your legs"),
        .init([.afternoon], "来杯茶，缓一缓", "喝杯茶，緩一緩", "お茶を飲んで、ひと息つこう", "Have some tea, take a breather"),
        .init([.afternoon], "看看远处，歇歇眼", "看看遠方，讓眼睛休息", "遠くを見て、目を休めよう", "Look into the distance, rest your eyes"),
        .init([.afternoon], "下午茶时间到", "下午茶時間到", "お茶の時間になったよ", "Time for afternoon tea"),
        .init([.afternoon], "今天过半，辛苦了", "今天過半，辛苦了", "一日も半分過ぎたね、おつかれさま", "Halfway through the day, take it easy"),
        .init([.afternoon], "忙了半天，松一松", "忙了半天，放鬆一下", "半日頑張ったし、ひと息入れよう", "Been busy? Time to loosen up"),
        .init([.afternoon], "午后的光很温柔", "午後的光很溫柔", "午後の光は、やさしいね", "Such gentle afternoon light"),
        .init([.afternoon], "下午好，别太赶", "午安，別太趕", "午後だね、そんなに急がなくていいよ", "Afternoon, no need to rush"),
        .init([.afternoon], "坐久了，动一动", "坐久了，動一動", "座りっぱなしなら、少し動こう", "Been sitting? Move around a bit"),
        .init([.afternoon], "困了就喝口水", "想睡就喝口水", "眠くなったら、お水をひと口", "Sleepy? Have a sip of water"),
        .init([.afternoon], "下午也慢慢来", "下午也慢慢來", "午後も、ゆっくりいこうね", "Afternoon, easy does it"),
        // evening
        .init([.evening], "傍晚好", "傍晚好", "夕方だね", "Evening, good to see you"),
        .init([.evening], "晚饭吃了吗", "晚餐吃了嗎", "晩ごはん、もう食べた？", "Have you had dinner?"),
        .init([.evening], "今天辛苦了", "今天辛苦了", "今日もおつかれさま", "Thanks for all you've done today"),
        .init([.evening], "忙完了就歇歇", "忙完了就休息一下", "ひと段落したら、休もうね", "Done for now? Have a rest"),
        .init([.evening], "好好吃顿晚饭", "好好吃頓晚餐", "晩ごはん、ちゃんと食べてね", "Treat yourself to a proper dinner"),
        .init([.evening], "傍晚的光最耐看", "傍晚的光最耐看", "夕方の光は、ずっと見ていたくなるね", "Evening light is worth lingering over"),
        .init([.evening], "把白天先放一放", "把白天先放一放", "昼間のことは、いったん置いておこう", "Leave the day behind for now"),
        .init([.evening], "接下来的时间归你", "接下來的時間留給自己", "ここからは、自分の時間に", "Now for some time that's yours"),
        .init([.evening], "晚上好，放松一下", "晚上好，放鬆一下", "こんばんは、ひと息つこう", "Evening, take a breath"),
        .init([.evening], "黄昏很适合回看", "黃昏很適合回看", "夕暮れは、写真を見返したくなるね", "Dusk is made for looking back"),
        .init([.evening], "慢慢收尾就好", "慢慢收尾就好", "ゆっくり締めくくればいいよ", "No rush to wrap things up"),
        .init([.evening], "饿了就先去吃饭", "餓了就先去吃飯", "おなかがすいたら、先にごはんを", "Hungry? Go have something to eat"),
        // night
        .init([.night], "晚上好", "晚上好", "こんばんは", "Good evening"),
        .init([.night], "今天过得还好吗", "今天過得還好嗎", "今日はどんな一日だった？", "How was your day?"),
        .init([.night], "今晚睡个好觉", "今晚睡個好覺", "今夜はぐっすり眠ってね", "Sleep well tonight"),
        .init([.night], "该慢下来了", "該慢下來了", "そろそろ、ゆっくりしよう", "Time to slow down"),
        .init([.night], "晚上好，别忙太晚", "晚上好，別忙太晚", "こんばんは、遅くまで無理しないでね", "Evening, don't keep busy too late"),
        .init([.night], "夜里适合翻翻旧照", "夜裡適合翻翻舊照", "夜は、昔の写真をめくりたくなるね", "A good night for old photos"),
        .init([.night], "安静看几张照片", "靜靜看幾張照片", "静かに写真を何枚か眺めよう", "Enjoy a few photos in peace"),
        .init([.night], "泡个脚，早点睡", "泡個腳，早點睡", "足を温めて、早めに寝よう", "Soak your feet, then an early night"),
        .init([.night], "洗个热水澡吧", "洗個熱水澡吧", "あったかいお風呂に入ろうか", "How about a warm shower?"),
        .init([.night], "一天快收工啦", "一天快收工啦", "そろそろ一日もおしまい", "Nearly time to call it a day"),
        .init([.night], "灯光柔一点，舒服些", "燈光柔和一點，舒服些", "灯りはやわらかいほうが、心地いいね", "Softer lamplight feels nicer"),
        .init([.night], "早点躺下也不错", "早點躺下也不錯", "早めに横になるのもいいね", "An early bedtime sounds nice too"),
        .init([.night], "今天的你也不错", "今天的你也不錯", "今日のあなたも、いい感じ", "You did well today too"),
        // monday
        .init([], days: [.monday], "周一好，慢慢来", "週一好，慢慢來", "月曜日、ゆっくりいこう", "Monday, take your time"),
        .init([], days: [.monday], "周一也会有好事", "週一也會有好事", "月曜にも、いいことはあるよ", "Good things happen on Mondays too"),
        .init([], days: [.monday], "新的一周，你好", "新的一週，你好", "新しい一週間、よろしくね", "Hello to a new week"),
        .init([], days: [.monday], "周一不必太用力", "週一不用太用力", "月曜から、飛ばしすぎなくていいよ", "No need to push so hard on Monday"),
        // monday + earlyMorning, morning
        .init([.earlyMorning, .morning], days: [.monday], "周一早安，起步慢点也行", "週一早安，起步慢點也行", "月曜の朝、ゆっくり始めても大丈夫", "Monday morning, a slow start is fine"),
        // monday + evening, night
        .init([.night], days: [.monday], "周一过完啦", "週一過完啦", "月曜日、おしまいだね", "That's Monday done"),
        // tuesday
        .init([], days: [.tuesday], "周二好", "週二好", "火曜日だね", "Hello Tuesday"),
        .init([], days: [.tuesday], "周二，稳稳的就好", "週二，穩穩的就好", "火曜日、いつものペースで着実に", "Tuesday, steady as you go"),
        .init([], days: [.tuesday], "平常的周二也不错", "平常的週二也不錯", "何でもない火曜も、いいものだね", "An ordinary Tuesday is nice too"),
        .init([], days: [.tuesday], "周二，照自己的节奏", "週二，照自己的步調", "火曜日、自分のペースでね", "Tuesday, at your own pace"),
        // tuesday + afternoon
        .init([.afternoon], days: [.tuesday], "周二下午，撑住呀", "週二下午，撐住呀", "火曜の午後、もうひと踏ん張り", "Tuesday afternoon, hang in there"),
        // tuesday + night, lateNight
        .init([.night, .lateNight], days: [.tuesday], "周二夜里，早点歇", "週二夜裡，早點休息", "火曜の夜、早めに休もう", "Tuesday night, get some rest early"),
        // wednesday
        .init([], days: [.wednesday], "周三啦，过半了", "週三啦，過半了", "水曜日、折り返しだね", "Wednesday, over the hump"),
        .init([], days: [.wednesday], "周三好，再加把劲", "週三好，再加把勁", "水曜日だね、もうひと頑張り", "Hello Wednesday, keep going"),
        .init([], days: [.wednesday], "一周过半，歇口气", "一週過半，喘口氣", "週の半ばで、ひと息つこう", "Halfway through the week, take a breath"),
        // wednesday + afternoon
        .init([.afternoon], days: [.wednesday], "周三下午，喝杯茶吧", "週三下午，喝杯茶吧", "水曜の午後、お茶にしようか", "Wednesday afternoon, tea time"),
        // wednesday + evening, night
        .init([.evening, .night], days: [.wednesday], "周三晚上，犒劳一下", "週三晚上，犒賞自己一下", "水曜の夜、自分にごほうびを", "Wednesday evening, treat yourself"),
        // thursday
        .init([], days: [.thursday], "周四好，快到周末了", "週四好，快到週末了", "木曜日、週末が近づいてきたね", "Thursday, nearly the weekend"),
        .init([], days: [.thursday], "离周末只差一点", "離週末只差一點", "週末まで、あと少し", "The weekend is just around the corner"),
        .init([], days: [.thursday], "周四，再撑一下", "週四，再撐一下", "木曜日、もうちょっとだけ", "Hang in there, Thursday"),
        // thursday + earlyMorning, morning
        .init([.earlyMorning, .morning], days: [.thursday], "周四早安，快了快了", "週四早安，快了快了", "木曜の朝、もうすぐだね", "Thursday morning, almost there"),
        // thursday + evening, night
        .init([.evening, .night], days: [.thursday], "明天就周五啦", "明天就週五啦", "明日は金曜日だね", "Friday tomorrow"),
        // friday
        .init([], days: [.friday], "周五快乐", "週五快樂", "金曜日、うれしいね", "Happy Friday"),
        .init([], days: [.friday], "周末就在门口", "週末就在門口", "週末は、もうすぐそこ", "The weekend's almost here"),
        .init([], days: [.friday], "周五啦，开心点", "週五啦，開心點", "金曜日だし、楽しくいこう", "It's Friday, cheer up"),
        // friday + afternoon
        .init([.afternoon], days: [.friday], "周五下午，快收工啦", "週五下午，快收工啦", "金曜の午後、そろそろひと区切り", "Friday afternoon, nearly done"),
        // friday + evening, night
        .init([.evening, .night], days: [.friday], "周五晚上，好好放松", "週五晚上，好好放鬆", "金曜の夜、ゆっくりくつろいでね", "Friday evening, time to unwind"),
        // friday + night, lateNight
        .init([.night, .lateNight], days: [.friday], "周五夜里，晚点也行", "週五夜裡，晚點也行", "金曜の夜、少し夜ふかしもいいね", "Friday night, a little later is fine"),
        // saturday
        .init([], days: [.saturday], "周六好", "週六好", "土曜日だね", "Hello Saturday"),
        .init([], days: [.saturday], "周末愉快", "週末愉快", "よい週末を", "Have a lovely weekend"),
        .init([], days: [.saturday], "周末，拍点喜欢的", "週末，拍點喜歡的", "週末は、好きなものを撮ろう", "This weekend, shoot what you love"),
        // saturday + morning
        .init([.morning], days: [.saturday], "周六早上，睡饱了吗", "週六早上，睡飽了嗎", "土曜の朝、よく眠れた？", "Saturday morning, sleep well?"),
        // saturday + morning, noon, afternoon
        .init([.morning, .noon, .afternoon], days: [.saturday], "周六适合出门走走", "週六適合出門走走", "土曜日は、散歩に出るのもいいね", "Saturday is good for a wander"),
        // saturday + evening, night
        .init([.evening, .night], days: [.saturday], "周六晚上，玩得开心", "週六晚上，玩得開心", "土曜の夜、楽しんでね", "Saturday evening, have fun"),
        // sunday
        .init([], days: [.sunday], "周日好，慢慢过", "週日好，慢慢過", "日曜日、のんびり過ごそう", "Take Sunday at your own pace"),
        .init([], days: [.sunday], "周日，什么都不急", "週日，什麼都不急", "日曜日、何も急がなくていいよ", "Sunday, nothing needs to be rushed"),
        .init([], days: [.sunday], "周末的尾巴，好好享受", "週末的尾巴，好好享受", "週末の終わり、ゆっくり楽しもう", "Enjoy the last bit of the weekend"),
        // sunday + morning, noon, afternoon
        .init([.morning, .noon, .afternoon], days: [.sunday], "周日适合晒晒照片", "週日適合分享照片", "日曜日は、写真を見せ合うのもいいね", "Sunday is good for sharing photos"),
        // sunday + evening, night
        .init([.evening, .night], days: [.sunday], "周日晚上，养足精神", "週日晚上，養足精神", "日曜の夜、元気を蓄えてね", "Sunday evening, recharge"),
        // sunday + night, lateNight
        .init([.night, .lateNight], days: [.sunday], "周日夜里，早点睡呀", "週日夜裡，早點睡呀", "日曜の夜、早めに寝ようね", "Sunday night, off to bed early"),
        // spring
        .init([], seasons: [.spring], "春天好", "春天好", "春だね", "Hello spring"),
        .init([], seasons: [.spring], "花开的季节，你好", "花開的季節，你好", "花咲く季節だね", "Hello, flower season"),
        .init([], seasons: [.spring], "春天适合多拍几张", "春天適合多拍幾張", "春は、もう何枚か撮りたくなるね", "Spring calls for a few more photos"),
        .init([], seasons: [.spring], "春困很正常", "春天容易想睡，很正常", "春は眠くなるよね", "Spring sleepiness is normal"),
        .init([], seasons: [.spring], "春天了，别忘了看花", "春天了，別忘了看花", "春だし、花も見ておこうね", "Take in the flowers this spring"),
        .init([], seasons: [.spring], "春天的绿很新鲜", "春天的綠很新鮮", "春の緑は、みずみずしいね", "Spring greens look so fresh"),
        .init([], seasons: [.spring], "春天来了，心也轻了", "春天來了，心也輕了", "春が来ると、心も軽くなるね", "Spring is here, feeling lighter"),
        // spring + earlyMorning, morning
        .init([.earlyMorning, .morning], seasons: [.spring], "春天的早晨很清爽", "春天的早晨很清爽", "春の朝は、すがすがしいね", "Spring mornings feel so fresh"),
        // spring + morning, noon, afternoon
        .init([.morning, .noon, .afternoon], seasons: [.spring], "春日的光，值得多看", "春日的光，值得多看", "春の光、もう少し眺めていたいね", "Spring light is worth a longer look"),
        // spring + evening, night
        .init([.night], seasons: [.spring], "春夜很温柔", "春夜很溫柔", "春の夜は、やさしいね", "Spring nights are gentle"),
        // summer
        .init([], seasons: [.summer], "夏天好", "夏天好", "夏だね", "Hello summer"),
        .init([], seasons: [.summer], "夏天记得多喝水", "夏天記得多喝水", "夏は水分をこまめにね", "Keep drinking water this summer"),
        .init([], seasons: [.summer], "西瓜的季节到了", "西瓜的季節到了", "すいかの季節が来たね", "Watermelon season is here"),
        .init([], seasons: [.summer], "夏天的蓝很好看", "夏天的藍很好看", "夏の青は、きれいだね", "The blue of summer looks so good"),
        .init([], seasons: [.summer], "夏天适合来根冰棍", "夏天適合來支冰棒", "夏はアイスキャンディーがいいね", "Summer calls for an ice pop"),
        .init([], seasons: [.summer], "蝉鸣的季节，你好", "蟬鳴的季節，你好", "蝉の季節だね", "Hello, season of cicadas"),
        .init([], seasons: [.summer], "夏天别贪凉", "夏天別貪涼", "夏でも、冷やしすぎないでね", "Easy on the cold treats this summer"),
        // summer + earlyMorning, morning
        .init([.earlyMorning, .morning], seasons: [.summer], "夏天的早晨最舒服", "夏天的早晨最舒服", "夏は朝がいちばん心地いいね", "Summer mornings are the nicest"),
        // summer + noon, afternoon
        .init([.noon, .afternoon], seasons: [.summer], "夏天太阳大，记得防晒", "夏天太陽大，記得防曬", "夏の日差し、日焼け止めも忘れずに", "Strong summer sun, remember sunscreen"),
        // summer + evening, night
        .init([.night], seasons: [.summer], "夏夜好，吹吹风", "夏夜好，吹吹風", "夏の夜、風にあたろう", "Summer evening, enjoy the breeze"),
        // autumn
        .init([], seasons: [.autumn], "秋天好", "秋天好", "秋だね", "Hello autumn"),
        .init([], seasons: [.autumn], "秋天了，记得添衣", "秋天了，記得加件衣服", "秋になったね、一枚羽織って", "Autumn is here, bring an extra layer"),
        .init([], seasons: [.autumn], "秋天干燥，多喝点水", "秋天空氣乾，多喝點水", "乾く季節、水分を多めにね", "Dry autumn days, drink more water"),
        .init([], seasons: [.autumn], "落叶的季节，你好", "落葉的季節，你好", "落ち葉の季節だね", "Hello, falling-leaf season"),
        .init([], seasons: [.autumn], "秋天适合拍点暖色", "秋天適合拍點暖色", "秋は、暖かな色を撮りたくなるね", "Autumn calls for warm-toned photos"),
        .init([], seasons: [.autumn], "热茶和板栗的季节", "熱茶和栗子的季節", "熱いお茶と栗の季節だね", "The season of hot tea and chestnuts"),
        .init([], seasons: [.autumn], "秋天，胃口也好起来了", "秋天，胃口也好起來了", "秋になると、食欲もわいてくるね", "Autumn brings back an appetite"),
        // autumn + morning, noon, afternoon
        .init([.morning, .noon, .afternoon], seasons: [.autumn], "秋天的光很柔", "秋天的光很柔", "秋の光は、やわらかいね", "Autumn light is soft"),
        // autumn + earlyMorning, morning
        .init([.earlyMorning, .morning], seasons: [.autumn], "秋天的早晨凉凉的", "秋天的早晨涼涼的", "秋の朝は、ひんやりするね", "Autumn mornings are chilly"),
        // autumn + evening, night
        .init([.night], seasons: [.autumn], "秋夜好，别着凉", "秋夜好，別著涼", "秋の夜、冷えないようにね", "Autumn evening, don't catch a chill"),
        // winter
        .init([], seasons: [.winter], "冬天好，注意保暖", "冬天好，注意保暖", "冬だね、あたたかくしてね", "Hello winter, keep warm"),
        .init([], seasons: [.winter], "手冷就捧杯热的", "手冷就捧杯熱的", "手が冷えたら、温かいカップを", "Cold hands? Hold a warm cup"),
        .init([], seasons: [.winter], "记得多穿一点", "記得多穿一點", "もう一枚、着ておこうね", "Put on an extra layer"),
        .init([], seasons: [.winter], "热汤的季节到了", "熱湯的季節到了", "あつあつのスープの季節だね", "Hot soup season is here"),
        .init([], seasons: [.winter], "冬天适合窝一会儿", "冬天適合窩一下", "冬は、少し丸まっていたくなるね", "Winter is good for curling up"),
        .init([], seasons: [.winter], "冬天的灰调也好看", "冬天的灰調也好看", "冬のグレーも、いい色だね", "Winter grays look lovely too"),
        .init([], seasons: [.winter], "出门别忘了围巾", "出門別忘了圍巾", "出かけるなら、マフラーも忘れずに", "Don't forget your scarf outside"),
        // winter + earlyMorning, morning
        .init([.earlyMorning, .morning], seasons: [.winter], "冬天赖会儿床也行", "冬天賴一下床也行", "冬は、もう少し布団にいてもいいね", "Another minute in bed is fine in winter"),
        // winter + noon, afternoon
        .init([.noon, .afternoon], seasons: [.winter], "有太阳就去晒晒", "有太陽就去曬曬", "日が出ていたら、ひなたぼっこを", "If the sun's out, go enjoy it"),
        // winter + night, lateNight
        .init([.night, .lateNight], seasons: [.winter], "冬夜好，被窝很香", "冬夜好，被窩好舒服", "冬の夜は、布団が恋しいね", "Winter night, the bed looks inviting"),
        // any
        .init([], "见到你真好", "見到你真好", "会えてうれしい", "Lovely to see you"),
        .init([], "你好呀", "你好呀", "やあ", "Hi there"),
        .init([], "你来啦", "你來啦", "来てくれたんだね", "You're here"),
        .init([], "又见面了", "又見面了", "また会えたね", "Here we are again"),
        .init([], "慢慢来，不着急", "慢慢來，不著急", "ゆっくりでいいよ、焦らずに", "Take your time, no rush"),
        .init([], "对自己好一点", "對自己好一點", "自分にも、やさしくね", "Be kind to yourself"),
        .init([], "活动活动肩膀吧", "轉轉肩膀吧", "肩をぐるっと回してみよう", "Give your shoulders a stretch"),
        .init([], "好照片慢慢挑", "好照片慢慢挑", "いい写真は、ゆっくり選ぼう", "Take your time choosing photos"),
        .init([], "喜欢的就是好照片", "喜歡的就是好照片", "好きな写真なら、それがいい写真", "A photo you love is a good photo"),
        .init([], "今天也要开心呀", "今天也要開心喔", "今日も楽しく過ごせますように", "Hope you find some joy today"),
        .init([], "先深呼吸一下", "先深呼吸一下", "まずは、深呼吸ひとつ", "Take a deep breath first"),
        .init([], "暗房开门啦", "暗房開門啦", "暗室、開きました", "The darkroom is open"),
        .init([], "辛苦啦", "辛苦啦", "おつかれさま", "You've earned a breather"),
        .init([], "很高兴你在", "很高興你在", "ここにいてくれて、うれしい", "So glad you're here"),
    ]
}
