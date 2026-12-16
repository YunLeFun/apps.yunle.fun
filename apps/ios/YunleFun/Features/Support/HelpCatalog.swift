import SwiftUI

enum HelpDemoKind: String, CaseIterable, Identifiable, Equatable {
    case homeOrganize = "home-organize"
    case runtimeLifecycle = "runtime-lifecycle"
    case workspaceSwitch = "workspace-switch"
    case gamesAndRooms = "games-rooms"

    var id: String { rawValue }
}

enum HelpIconTint: String, Equatable {
    case blue, indigo, teal, orange, purple, green, cyan, gray

    var color: Color {
        switch self {
        case .blue: return .blue
        case .indigo: return .indigo
        case .teal: return .teal
        case .orange: return .orange
        case .purple: return .purple
        case .green: return .green
        case .cyan: return .cyan
        case .gray: return .gray
        }
    }
}

enum HelpAction: Equatable {
    case tab(AppTab, title: String, accessibilityID: String)
    case settings(title: String, accessibilityID: String)
    case feedback(title: String, accessibilityID: String)

    var title: String {
        switch self {
        case .tab(_, let title, _), .settings(let title, _), .feedback(let title, _):
            return title
        }
    }

    var accessibilityID: String {
        switch self {
        case .tab(_, _, let id), .settings(_, let id), .feedback(_, let id):
            return id
        }
    }

    var systemImage: String {
        switch self {
        case .tab(let tab, _, _):
            switch tab {
            case .home: return "house.fill"
            case .discovery: return "gamecontroller.fill"
            case .workshop: return "sparkles"
            case .me: return "person.crop.circle.fill"
            }
        case .settings:
            return "gearshape.fill"
        case .feedback:
            return "bubble.left.and.bubble.right.fill"
        }
    }
}

struct HelpDemoStep: Identifiable, Equatable {
    let index: Int
    let title: String
    let detail: String

    var id: Int { index }
}

struct HelpVisualGuide: Identifiable, Equatable {
    let demo: HelpDemoKind
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: HelpIconTint
    let steps: [HelpDemoStep]
    let action: HelpAction?
    let keywords: [String]

    var id: String { demo.rawValue }
}

struct HelpGuideTopic: Identifiable, Equatable {
    let id: String
    let accessibilityID: String
    let title: String
    let systemImage: String
    let tint: HelpIconTint
    let body: String
    let demo: HelpDemoKind?
    let action: HelpAction?
    let keywords: [String]
}

struct HelpFAQItem: Identifiable, Equatable {
    let id: String
    let question: String
    let answer: String
    let systemImage: String
    let tint: HelpIconTint
    let action: HelpAction?
    let keywords: [String]
}

struct HelpDocumentItem: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: HelpIconTint
    let url: URL
}

struct HelpSearchResult: Equatable {
    let visualGuides: [HelpVisualGuide]
    let guideTopics: [HelpGuideTopic]
    let faqs: [HelpFAQItem]

    var isEmpty: Bool {
        visualGuides.isEmpty && guideTopics.isEmpty && faqs.isEmpty
    }
}

enum HelpCatalog {
    static let visualGuides: [HelpVisualGuide] = [
        HelpVisualGuide(
            demo: .homeOrganize,
            title: "整理云居与文件夹",
            subtitle: "长按编辑、常用栏与叠放建夹",
            systemImage: "square.grid.2x2",
            tint: .blue,
            steps: [
                HelpDemoStep(index: 0, title: "进入编辑模式", detail: "长按云居空白处，或从右上角「云居选项」点击「编辑云居」。"),
                HelpDemoStep(index: 1, title: "拖拽排序与叠放", detail: "按住图标即可拖动排序；拖到另一图标中心停留即可新建或加入文件夹，也支持先勾选多选再整摞拖动。"),
                HelpDemoStep(index: 2, title: "常用栏与一键撤销", detail: "将最常用的应用拖入底部「常用应用」栏，编辑失误可随时点左上角撤销。")
            ],
            action: .tab(.home, title: "前往云居", accessibilityID: "help.detail.action.home"),
            keywords: ["云居", "编辑", "抖动", "文件夹", "常用应用", "拖拽", "排序", "撤销", "多选"]
        ),
        HelpVisualGuide(
            demo: .runtimeLifecycle,
            title: "收起、恢复与结束应用",
            subtitle: "随时暂离并回到刚才的会话",
            systemImage: "square.stack",
            tint: .indigo,
            steps: [
                HelpDemoStep(index: 0, title: "收起运行中的应用", detail: "使用云应用时轻点顶部「收起应用」，当前网页与登录状态会保留在后台。"),
                HelpDemoStep(index: 1, title: "从正在运行恢复", detail: "返回云居打开右上角「云居选项」→「正在运行」，或直接点云居顶部运行入口继续使用。"),
                HelpDemoStep(index: 2, title: "滑掉或一次全部关闭", detail: "在运行列表左滑可结束单个会话，右上角「全部关闭」可一次释放全部会话；应用「更多操作」中也支持结束、缓存与分享。")
            ],
            action: .tab(.home, title: "前往云居", accessibilityID: "help.detail.action.runtime"),
            keywords: ["收起应用", "正在运行", "恢复", "结束", "全部关闭", "左滑", "缓存", "分享", "更多操作"]
        ),
        HelpVisualGuide(
            demo: .workspaceSwitch,
            title: "切换个人云居与工坊",
            subtitle: "独立浏览不同个人工坊空间",
            systemImage: "person.2.crop.square.stack",
            tint: .teal,
            steps: [
                HelpDemoStep(index: 0, title: "轻点云居顶部标题", detail: "在云居页面点按顶部「我的云居 ⌄」打开空间切换面板。"),
                HelpDemoStep(index: 1, title: "选择个人工坊", detail: "在列表中选择「我的云居」或已加入的个人工坊，也可由此进入管理或加入入口。"),
                HelpDemoStep(index: 2, title: "互不干扰独立展示", detail: "切换查看工坊应用不会改动你的个人云居排列，随时可点顶部切回。")
            ],
            action: .tab(.home, title: "前往云居", accessibilityID: "help.detail.action.workspace"),
            keywords: ["工坊", "个人工坊", "切换", "我的云居", "空间", "云居选项"]
        ),
        HelpVisualGuide(
            demo: .gamesAndRooms,
            title: "寻乐开局与好友联机",
            subtitle: "选模式、扫码入房与继续对局",
            systemImage: "gamecontroller",
            tint: .orange,
            steps: [
                HelpDemoStep(index: 0, title: "选择游戏与玩法模式", detail: "在「寻乐」挑一款游戏，查看当前可用的单人、同屏或联机模式。"),
                HelpDemoStep(index: 1, title: "创建或扫码加入房间", detail: "联机可建房并分享邀请，也可从云居右上角「扫一扫」或「加入房间」快速入局。"),
                HelpDemoStep(index: 2, title: "随时恢复进行中的对局", detail: "最近玩过与仍可恢复的对局会分别呈现在寻乐页，方便一键续玩。")
            ],
            action: .tab(.discovery, title: "前往寻乐", accessibilityID: "help.detail.action.discovery"),
            keywords: ["寻乐", "游戏", "联机", "同屏", "单人", "房间", "扫一扫", "对局", "邀请"]
        )
    ]

    static let guideTopics: [HelpGuideTopic] = [
        HelpGuideTopic(
            id: "discover",
            accessibilityID: "help.guide.discover",
            title: "发现与查找云应用",
            systemImage: "sparkles",
            tint: .blue,
            body: "在工坊浏览精选推荐、按分类筛选、搜索应用，或使用「AI 找应用」按需求查找，进入详情了解说明后即可获取。",
            demo: nil,
            action: .tab(.workshop, title: "前往工坊", accessibilityID: "help.guide.workshop"),
            keywords: ["工坊", "发现", "搜索", "AI 找应用", "筛选", "推荐", "AI 助手"]
        ),
        HelpGuideTopic(
            id: "games",
            accessibilityID: "help.guide.games",
            title: "玩游戏与朋友联机",
            systemImage: "gamecontroller",
            tint: .orange,
            body: "在「寻乐」选择游戏与当前可用的单人、同屏或联机模式，也可通过云居右上角「扫一扫」或「加入房间」快速入局。最近玩过与仍可恢复的对局会分别显示在寻乐中。",
            demo: .gamesAndRooms,
            action: .tab(.discovery, title: "前往寻乐", accessibilityID: "help.guide.discovery"),
            keywords: ["寻乐", "游戏", "联机", "同屏", "扫一扫", "加入房间", "对局"]
        ),
        HelpGuideTopic(
            id: "install",
            accessibilityID: "help.guide.install",
            title: "把应用带回云居",
            systemImage: "square.and.arrow.down",
            tint: .green,
            body: "在应用详情点按「获取」：公开的免登录应用可直接加入云居，需要账号或权益的应用会先展示确认说明。加入后可随时从云居打开。",
            demo: nil,
            action: .tab(.home, title: "前往云居", accessibilityID: "help.guide.home"),
            keywords: ["获取", "添加", "云居", "详情", "安装", "免登录", "权益"]
        ),
        HelpGuideTopic(
            id: "organize",
            accessibilityID: "help.guide.organize",
            title: "整理云居与文件夹",
            systemImage: "square.grid.2x2",
            tint: .indigo,
            body: "长按空白处或从右上角「云居选项」进入「编辑云居」：拖拽调整顺序、拖入顶部「常用应用」、把图标叠放在一起创建文件夹，也支持勾选多个后整摞拖动；编辑后可在左上角撤销上一步。",
            demo: .homeOrganize,
            action: .tab(.home, title: "前往云居", accessibilityID: "help.guide.home.organize"),
            keywords: ["编辑云居", "文件夹", "常用应用", "拖拽", "排序", "撤销", "抖动", "多选"]
        ),
        HelpGuideTopic(
            id: "workspace",
            accessibilityID: "help.guide.workspace",
            title: "切换我的云居与个人工坊",
            systemImage: "person.2.crop.square.stack",
            tint: .teal,
            body: "轻点云居顶部标题「我的云居 ⌄」，可在个人云居与已加入的个人工坊间快速切换。浏览工坊应用不会改动个人云居布局。",
            demo: .workspaceSwitch,
            action: .tab(.home, title: "前往云居", accessibilityID: "help.guide.home.workspace"),
            keywords: ["我的云居", "个人工坊", "切换", "空间"]
        ),
        HelpGuideTopic(
            id: "runtime",
            accessibilityID: "help.guide.runtime",
            title: "恢复、缓存与结束运行中的应用",
            systemImage: "square.stack",
            tint: .purple,
            body: "使用云应用时，点“收起应用”返回云乐坊。在云居的“正在运行”中恢复会话；在应用的“更多操作”中选择“结束”，或在运行列表中左滑结束、点「全部关闭」一次清空。「更多操作」中还可查看应用下载缓存与生成二维码分享卡片。",
            demo: .runtimeLifecycle,
            action: nil,
            keywords: ["收起应用", "正在运行", "恢复", "结束", "全部关闭", "缓存", "二维码", "更多操作"]
        ),
        HelpGuideTopic(
            id: "settings",
            accessibilityID: "help.guide.settings",
            title: "外观、同步与快捷入口",
            systemImage: "gearshape",
            tint: .cyan,
            body: "轻点「我」右上角齿轮打开「设置」，可在「外观」切换显示模式（浅色、深色或跟随系统）与夜空图标，管理云居同步、本机备份、旧版数据导入和截屏后快捷反馈；在云居下拉还可随时搜索应用、游戏、用户和功能。",
            demo: nil,
            action: .settings(title: "前往设置", accessibilityID: "help.settings"),
            keywords: ["设置", "外观", "显示模式", "深色", "夜空图标", "同步", "备份", "旧版数据导入", "截屏", "搜索"]
        )
    ]

    static let faqs: [HelpFAQItem] = [
        HelpFAQItem(
            id: "what",
            question: "云乐坊是什么？",
            answer: "云乐坊汇集各类云应用和实用工具。你可以在工坊发现应用，在云居保存入口，打开后直接使用。",
            systemImage: "sparkles",
            tint: .blue,
            action: nil,
            keywords: ["云乐坊", "介绍", "工坊", "云居"]
        ),
        HelpFAQItem(
            id: "account",
            question: "访客和登录使用有什么区别？",
            answer: "部分公开应用无需登录即可使用，访客云居保存在本机。登录后可使用云居账号同步、个人工坊、好友联机、AI 助手和会员权益。支持在「账号管理」保存并切换多个账号，每个账号的云居分别保存；切换账号会结束正在运行的云应用。",
            systemImage: "person.2.fill",
            tint: .teal,
            action: nil,
            keywords: ["访客", "登录", "同步", "个人工坊", "AI 助手", "会员", "多账号", "账号管理"]
        ),
        HelpFAQItem(
            id: "login",
            question: "支持哪些登录方式？",
            answer: "点击登录会跳转至云乐坊统一认证中心，支持通行密钥、手机号、邮箱、密码或微信登录。请以认证中心当前可用方式为准。",
            systemImage: "person.badge.key.fill",
            tint: .orange,
            action: nil,
            keywords: ["登录", "通行密钥", "Passkey", "手机号", "邮箱", "密码", "微信", "认证中心"]
        ),
        HelpFAQItem(
            id: "remove",
            question: "从云居移除会结束应用吗？",
            answer: "从云居移除只移除保存的入口，不会删除应用本身或缓存。已收起的会话仍可从“正在运行”恢复；需要关闭会话时，请在应用「更多操作」或运行列表中选择“结束”。",
            systemImage: "square.stack.fill",
            tint: .purple,
            action: nil,
            keywords: ["移除", "删除", "缓存", "正在运行", "结束"]
        ),
        HelpFAQItem(
            id: "appearance",
            question: "如何切换深色模式或夜空图标？",
            answer: "进入「我」页面，轻点右上角齿轮打开「设置」，在「外观」中选择「显示模式」（浅色、深色或跟随系统），也可按需开启「夜空图标」。",
            systemImage: "moon.stars.fill",
            tint: .indigo,
            action: .settings(title: "前往设置调整外观", accessibilityID: "help.faq.action.settings"),
            keywords: ["深色模式", "浅色", "跟随系统", "外观", "显示模式", "夜空图标", "图标"]
        ),
        HelpFAQItem(
            id: "feedback",
            question: "遇到问题如何反馈与查看回复？",
            answer: "进入「反馈与建议」填写描述，可选附带最多 3 张截图；反馈问题时还可附带近期诊断信息。无需登录即可提交，访客请保存提交后生成的私密工单链接以便查看回复。开启「截屏后显示反馈入口」后，截屏时也可快捷进入反馈。邮件与微信联系见「诊断与支持」。",
            systemImage: "bubble.left.and.bubble.right.fill",
            tint: .green,
            action: .feedback(title: "前往反馈与建议", accessibilityID: "help.faq.action.feedback"),
            keywords: ["反馈", "截图", "诊断", "访客", "工单", "回复", "截屏", "邮件", "微信", "诊断与支持"]
        ),
        HelpFAQItem(
            id: "reports",
            question: "如何举报应用或评价，在哪里查看进度？",
            answer: "在应用详情页进入「评分与评价」即可举报应用或单条评价。提交后，可直接在评价页底部或前往「我 › 支持与反馈 › 我的举报」查看处理状态。",
            systemImage: "flag.fill",
            tint: .orange,
            action: nil,
            keywords: ["举报", "我的举报", "违规", "审核", "评价", "进度"]
        )
    ]

    static let documents: [HelpDocumentItem] = [
        HelpDocumentItem(
            id: "documents",
            title: "更多帮助文档",
            subtitle: "在线查看完整使用说明",
            systemImage: "book.closed.fill",
            tint: .blue,
            url: SupportContactLinks.documents
        ),
        HelpDocumentItem(
            id: "privacy",
            title: "隐私政策",
            subtitle: "了解数据收集、使用与保护方式",
            systemImage: "hand.raised.fill",
            tint: .teal,
            url: SupportContactLinks.privacy
        ),
        HelpDocumentItem(
            id: "terms",
            title: "服务条款",
            subtitle: "云乐坊服务使用协议与约定",
            systemImage: "doc.text.fill",
            tint: .gray,
            url: SupportContactLinks.terms
        )
    ]

    static func visualGuide(for demo: HelpDemoKind) -> HelpVisualGuide {
        visualGuides.first { $0.demo == demo } ?? visualGuides[0]
    }

    static func filter(query: String) -> HelpSearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return HelpSearchResult(visualGuides: visualGuides, guideTopics: guideTopics, faqs: faqs)
        }
        let tokens = trimmed
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }

        func matches(_ fields: [String]) -> Bool {
            let corpus = fields.joined(separator: "\n")
            return tokens.allSatisfy { corpus.localizedCaseInsensitiveContains($0) }
        }

        let matchedVisual = visualGuides.filter { guide in
            matches([guide.title, guide.subtitle] + guide.steps.flatMap { [$0.title, $0.detail] } + guide.keywords)
        }
        let matchedTopics = guideTopics.filter { topic in
            matches([topic.title, topic.body] + topic.keywords)
        }
        let matchedFAQs = faqs.filter { faq in
            matches([faq.question, faq.answer] + faq.keywords)
        }
        return HelpSearchResult(visualGuides: matchedVisual, guideTopics: matchedTopics, faqs: matchedFAQs)
    }
}
