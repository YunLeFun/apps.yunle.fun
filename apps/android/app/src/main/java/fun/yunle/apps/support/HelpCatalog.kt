package `fun`.yunle.apps.support

internal enum class HelpDemoKind(val id: String) {
    HOME_ORGANIZE("home-organize"),
    RUNTIME_LIFECYCLE("runtime-lifecycle"),
    WORKSPACE_SWITCH("workspace-switch"),
    GAMES_AND_ROOMS("games-rooms"),
}

internal sealed class HelpAction(val title: String) {
    data class Tab(val tabKey: String, val label: String) : HelpAction(label)
    data class Settings(val label: String) : HelpAction(label)
    data class Feedback(val label: String) : HelpAction(label)
}

internal data class HelpDemoStep(
    val index: Int,
    val title: String,
    val detail: String,
)

internal data class HelpVisualGuide(
    val demo: HelpDemoKind,
    val title: String,
    val subtitle: String,
    val steps: List<HelpDemoStep>,
    val action: HelpAction?,
    val keywords: List<String>,
)

internal data class HelpGuideTopic(
    val id: String,
    val title: String,
    val body: String,
    val demo: HelpDemoKind?,
    val action: HelpAction?,
    val keywords: List<String>,
)

internal data class HelpFAQItem(
    val id: String,
    val question: String,
    val answer: String,
    val action: HelpAction?,
    val keywords: List<String>,
)

internal data class HelpDocumentItem(
    val id: String,
    val title: String,
    val subtitle: String,
    val url: String,
)

internal data class HelpSearchResult(
    val visualGuides: List<HelpVisualGuide>,
    val guideTopics: List<HelpGuideTopic>,
    val faqs: List<HelpFAQItem>,
) {
    val isEmpty: Boolean
        get() = visualGuides.isEmpty() && guideTopics.isEmpty() && faqs.isEmpty()
}

internal object HelpCatalog {
    val visualGuides: List<HelpVisualGuide> = listOf(
        HelpVisualGuide(
            demo = HelpDemoKind.HOME_ORGANIZE,
            title = "整理云居与文件夹",
            subtitle = "长按编辑、常用栏与叠放建夹",
            steps = listOf(
                HelpDemoStep(0, "进入编辑模式", "长按云居空白处或图标进入编辑状态。"),
                HelpDemoStep(1, "拖拽排序与叠放", "按住图标拖动排序；拖到另一图标中心即可新建或加入文件夹。"),
                HelpDemoStep(2, "常用栏与一键撤销", "将最常用的应用放入常用栏，编辑失误可随时点击「撤销」恢复上一步。"),
            ),
            action = HelpAction.Tab("home", "前往云居"),
            keywords = listOf("云居", "编辑", "文件夹", "常用应用", "拖拽", "排序", "撤销", "多选"),
        ),
        HelpVisualGuide(
            demo = HelpDemoKind.RUNTIME_LIFECYCLE,
            title = "收起、恢复与结束应用",
            subtitle = "随时暂离并回到刚才的会话",
            steps = listOf(
                HelpDemoStep(0, "收起运行中的应用", "使用云应用时点击顶部「收起」，当前网页与登录状态会保留在后台。"),
                HelpDemoStep(1, "从正在运行恢复", "返回云居打开运行中列表，或直接点应用详情的「继续使用」回到原会话。"),
                HelpDemoStep(2, "关闭单个或全部会话", "在运行列表可上滑关闭单个会话，或一次关闭全部会话释放内存。"),
            ),
            action = HelpAction.Tab("home", "前往云居"),
            keywords = listOf("收起", "正在运行", "恢复", "结束", "全部关闭", "上滑", "缓存", "分享"),
        ),
        HelpVisualGuide(
            demo = HelpDemoKind.WORKSPACE_SWITCH,
            title = "切换个人云居与工坊",
            subtitle = "独立浏览不同个人工坊空间",
            steps = listOf(
                HelpDemoStep(0, "打开空间切换入口", "在云居点击空间切换按钮，打开「我的云居」与已加入的工坊列表。"),
                HelpDemoStep(1, "选择个人工坊", "选择已加入的个人工坊，或通过 6 位编号 / 扫码加入新的工坊。"),
                HelpDemoStep(2, "互不干扰独立展示", "浏览工坊应用不会改动你的个人云居排列，随时可切回我的云居。"),
            ),
            action = HelpAction.Tab("home", "前往云居"),
            keywords = listOf("工坊", "个人工坊", "切换", "我的云居", "空间", "编号"),
        ),
        HelpVisualGuide(
            demo = HelpDemoKind.GAMES_AND_ROOMS,
            title = "寻乐开局与好友联机",
            subtitle = "选模式、扫码入房与继续对局",
            steps = listOf(
                HelpDemoStep(0, "选择游戏与玩法模式", "在「寻乐」挑一款游戏，查看当前可用的单人、同屏或联机模式。"),
                HelpDemoStep(1, "创建或加入房间", "联机可创建房间并分享邀请码，也可通过房间号或扫码快速加入。"),
                HelpDemoStep(2, "随时恢复进行中的对局", "最近玩过与可恢复对局会呈现在寻乐页，方便一键继续。"),
            ),
            action = HelpAction.Tab("games", "前往寻乐"),
            keywords = listOf("寻乐", "游戏", "联机", "同屏", "单人", "房间", "扫一扫", "对局", "邀请"),
        ),
    )

    val guideTopics: List<HelpGuideTopic> = listOf(
        HelpGuideTopic(
            id = "discover",
            title = "发现与查找云应用",
            body = "在工坊浏览精选推荐、按分类筛选、搜索应用，或使用「AI 找应用」按需求查找，进入详情了解说明后即可加入云居或打开使用。",
            demo = null,
            action = HelpAction.Tab("workshop", "前往工坊"),
            keywords = listOf("工坊", "发现", "搜索", "AI 找应用", "筛选", "推荐", "AI 助手"),
        ),
        HelpGuideTopic(
            id = "games",
            title = "玩游戏与朋友联机",
            body = "在「寻乐」选择游戏与当前可用的单人、同屏或联机模式，也可通过房间号或扫码加入房间。最近玩过与公开房间均在寻乐页集中展示。",
            demo = HelpDemoKind.GAMES_AND_ROOMS,
            action = HelpAction.Tab("games", "前往寻乐"),
            keywords = listOf("寻乐", "游戏", "联机", "同屏", "扫一扫", "加入房间", "对局"),
        ),
        HelpGuideTopic(
            id = "install",
            title = "把应用带回云居",
            body = "在应用详情点击「添加到云居」：公开免登录应用可直接保存入口，需要账号或权益的应用会先提示登录或权限说明。",
            demo = null,
            action = HelpAction.Tab("home", "前往云居"),
            keywords = listOf("获取", "添加", "云居", "详情", "安装", "免登录", "权益"),
        ),
        HelpGuideTopic(
            id = "organize",
            title = "整理云居与文件夹",
            body = "长按云居即可拖拽排序、放入常用栏、叠放创建文件夹；编辑失误可点击「撤销」恢复上一步。",
            demo = HelpDemoKind.HOME_ORGANIZE,
            action = HelpAction.Tab("home", "前往云居"),
            keywords = listOf("编辑云居", "文件夹", "常用应用", "拖拽", "排序", "撤销"),
        ),
        HelpGuideTopic(
            id = "workspace",
            title = "切换我的云居与个人工坊",
            body = "在云居空间切换面板可在个人云居与已加入的个人工坊之间快速切换，浏览工坊应用不会改动个人云居布局。",
            demo = HelpDemoKind.WORKSPACE_SWITCH,
            action = HelpAction.Tab("home", "前往云居"),
            keywords = listOf("我的云居", "个人工坊", "切换", "空间"),
        ),
        HelpGuideTopic(
            id = "runtime",
            title = "恢复、缓存与结束运行中的应用",
            body = "使用云应用时收起返回云乐坊，可在云居「正在运行」恢复会话；上滑或点击结束可关闭会话。在应用缓存设置中可管理离线资源。",
            demo = HelpDemoKind.RUNTIME_LIFECYCLE,
            action = null,
            keywords = listOf("收起", "正在运行", "恢复", "结束", "全部关闭", "缓存", "二维码"),
        ),
        HelpGuideTopic(
            id = "settings",
            title = "外观、同步与快捷入口",
            body = "在「我」中可打开设置，切换浅色、深色或跟随系统、夜空图标，管理云居同步、本机备份、旧版数据导入、浏览历史和截屏反馈。",
            demo = null,
            action = HelpAction.Settings("前往设置"),
            keywords = listOf("设置", "外观", "显示模式", "深色", "夜空图标", "同步", "备份", "旧版数据导入", "截屏", "搜索"),
        ),
    )

    val faqs: List<HelpFAQItem> = listOf(
        HelpFAQItem(
            id = "what",
            question = "云乐坊是什么？",
            answer = "云乐坊汇集各类云应用和实用工具。你可以在工坊发现应用，在云居保存入口，打开后直接使用。",
            action = null,
            keywords = listOf("云乐坊", "介绍", "工坊", "云居"),
        ),
        HelpFAQItem(
            id = "account",
            question = "访客和登录使用有什么区别？",
            answer = "部分公开应用无需登录即可使用，访客云居保存在本机。登录后可使用云居账号同步、个人工坊、好友联机、AI 助手和会员权益。切换账号会结束正在运行的云应用。",
            action = null,
            keywords = listOf("访客", "登录", "同步", "个人工坊", "AI 助手", "会员", "多账号", "账号管理"),
        ),
        HelpFAQItem(
            id = "login",
            question = "支持哪些登录方式？",
            answer = "点击登录会跳转至云乐坊统一认证中心（系统浏览器），支持通行密钥、手机号、邮箱、密码或微信登录，请以认证中心当前开放方式为准。",
            action = null,
            keywords = listOf("登录", "通行密钥", "Passkey", "手机号", "邮箱", "密码", "微信", "认证中心"),
        ),
        HelpFAQItem(
            id = "remove",
            question = "从云居移除会结束应用吗？",
            answer = "从云居移除只移除保存的入口，不会删除应用本身或缓存。已收起的会话仍可从「正在运行」恢复；需要关闭会话时请在运行列表中结束。",
            action = null,
            keywords = listOf("移除", "删除", "缓存", "正在运行", "结束"),
        ),
        HelpFAQItem(
            id = "appearance",
            question = "如何切换深色模式或夜空图标？",
            answer = "进入「我 → 设置」，在「外观」中选择浅色、深色或跟随系统，也可以按需切换「夜空图标」。",
            action = HelpAction.Settings("前往设置调整外观"),
            keywords = listOf("深色模式", "浅色", "跟随系统", "外观", "显示模式", "夜空图标", "图标"),
        ),
        HelpFAQItem(
            id = "feedback",
            question = "遇到问题如何反馈与查看回复？",
            answer = "进入「支持与反馈」填写描述，可选附带最多 3 张截图；遇到问题时还可勾选附带最近 15 分钟诊断事件。登录后可在「我的工单」跟踪处理进度，访客请保存私密工单链接。",
            action = HelpAction.Feedback("前往支持与反馈"),
            keywords = listOf("反馈", "截图", "诊断", "访客", "工单", "回复", "截屏", "邮件"),
        ),
        HelpFAQItem(
            id = "reports",
            question = "如何举报应用或评价，在哪里查看进度？",
            answer = "在应用详情页进入「评分与评价」即可举报应用或单条评价。提交后可前往「我 → 支持与反馈 → 我的举报」查看处理状态。",
            action = null,
            keywords = listOf("举报", "我的举报", "违规", "审核", "评价", "进度"),
        ),
    )

    val documents: List<HelpDocumentItem> = listOf(
        HelpDocumentItem(
            id = "documents",
            title = "更多帮助文档",
            subtitle = "在线查看完整使用说明",
            url = "https://www.yunle.fun/docs",
        ),
        HelpDocumentItem(
            id = "privacy",
            title = "隐私政策",
            subtitle = "了解数据收集、使用与保护方式",
            url = "https://www.yunle.fun/docs/privacy-policy",
        ),
        HelpDocumentItem(
            id = "terms",
            title = "服务条款",
            subtitle = "云乐坊服务使用协议与约定",
            url = "https://www.yunle.fun/docs/terms-of-service",
        ),
    )

    fun visualGuide(demo: HelpDemoKind): HelpVisualGuide =
        visualGuides.firstOrNull { it.demo == demo } ?: visualGuides.first()

    fun filter(query: String): HelpSearchResult {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) {
            return HelpSearchResult(visualGuides = visualGuides, guideTopics = guideTopics, faqs = faqs)
        }
        val tokens = trimmed.split(Regex("\\s+")).filter { it.isNotEmpty() }
        fun matches(fields: List<String>): Boolean {
            val corpus = fields.joinToString("\n")
            return tokens.all { token -> corpus.contains(token, ignoreCase = true) }
        }
        return HelpSearchResult(
            visualGuides = visualGuides.filter { guide ->
                matches(
                    listOf(guide.title, guide.subtitle) +
                        guide.steps.flatMap { listOf(it.title, it.detail) } +
                        guide.keywords,
                )
            },
            guideTopics = guideTopics.filter { topic ->
                matches(listOf(topic.title, topic.body) + topic.keywords)
            },
            faqs = faqs.filter { faq ->
                matches(listOf(faq.question, faq.answer) + faq.keywords)
            },
        )
    }
}
