import type { AgentStreamEvent } from '../../app/types/agent'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { ref } from 'vue'
import { extractAgentAppCards, useAgentChat } from '../../app/composables/useAgentChat'

const mockPush = vi.fn()
const mockSearchApps = vi.fn()
const mockEnsureValidToken = vi.fn()
const mockGetSession = vi.fn()
const mockRefresh = vi.fn()
const mockFetch = vi.fn()
const stateMap = new Map<string, ReturnType<typeof ref>>()

let mockUserStore: { isLoggedIn: boolean, accessToken: string }
let mockCoin: {
  account: { value: unknown }
  isMember: { value: boolean }
  refresh: typeof mockRefresh
}
let mockRuntimePublic: Record<string, unknown>
let streamItems: AgentStreamEvent[] = []

function makeSseResponse(items: AgentStreamEvent[], status = 200) {
  const encoder = new TextEncoder()
  const body = new ReadableStream<Uint8Array>({
    start(controller) {
      for (const item of items)
        controller.enqueue(encoder.encode(`data: ${JSON.stringify(item)}\n\n`))
      controller.close()
    },
  })
  return new Response(body, {
    status,
    headers: { 'content-type': 'text/event-stream; charset=utf-8' },
  })
}

vi.stubGlobal('useRouter', () => ({ push: mockPush }))
vi.stubGlobal('useRuntimeConfig', () => ({
  public: mockRuntimePublic,
}))
vi.stubGlobal('useUserStore', () => mockUserStore)
vi.stubGlobal('useCloudbaseAuth', () => ({ ensureValidToken: mockEnsureValidToken }))
vi.stubGlobal('useYunleAuthClient', () => ({ getSession: mockGetSession }))
vi.stubGlobal('useCoin', () => mockCoin)
vi.stubGlobal('useAgentSearchApps', () => ({ searchApps: mockSearchApps }))
vi.stubGlobal('useState', (key: string, init: () => unknown) => {
  if (!stateMap.has(key))
    stateMap.set(key, ref(init()))
  return stateMap.get(key)
})
vi.mock('../../app/composables/auth/useYunleAuthClient', () => ({
  useYunleAuthClient: () => ({ getSession: mockGetSession }),
}))

describe('agent stream helpers', () => {
  it('extractAgentAppCards parses tool result payloads', () => {
    const cards = extractAgentAppCards(JSON.stringify({
      apps: [
        {
          slug: 'dev-tool',
          name: 'Dev Tool',
          description: 'A developer app',
          themeColor: '#007AFF',
          rating: 4.8,
          reason: '适合开发场景',
        },
        { slug: '', name: 'Invalid' },
      ],
    }))

    expect(cards).toEqual([
      expect.objectContaining({
        slug: 'dev-tool',
        name: 'Dev Tool',
        reason: '适合开发场景',
        rating: 4.8,
      }),
    ])
  })
})

describe('useAgentChat', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    stateMap.clear()
    streamItems = []
    mockUserStore = { isLoggedIn: true, accessToken: 'oidc-access-token' }
    mockRuntimePublic = {
      financeOrigin: 'https://api.yunle.fun',
      agentRequestTimeoutMs: 1234,
    }
    mockCoin = {
      account: { value: { coin: 100, membership: { isActive: true, level: 'basic', expireAt: Date.now() + 1000 } } },
      isMember: { value: true },
      refresh: mockRefresh,
    }
    mockEnsureValidToken.mockResolvedValue(true)
    mockGetSession.mockResolvedValue({
      data: { session: { access_token: 'oidc-access-token' } },
      error: null,
    })
    mockSearchApps.mockResolvedValue([])
    mockFetch.mockImplementation(async () => makeSseResponse(streamItems))
    vi.stubGlobal('fetch', mockFetch)
  })

  it('merges content chunks, AG-UI text events, and tool result cards', async () => {
    streamItems = [
      { content: '我找到了' },
      { type: 'TEXT_MESSAGE_CONTENT', delta: '这些应用' },
      {
        type: 'TOOL_CALL_RESULT',
        content: JSON.stringify({
          apps: [
            { slug: 'code-helper', name: 'Code Helper', reason: '适合写代码' },
          ],
        }),
      },
      { type: 'RUN_FINISHED' },
    ]

    const chat = useAgentChat()
    await chat.sendMessage('找一个开发工具')

    expect(mockFetch).toHaveBeenCalledWith(
      'https://api.yunle.fun/v1/apps/assistant/stream',
      expect.objectContaining({
        method: 'POST',
        redirect: 'error',
        cache: 'no-store',
        headers: expect.objectContaining({
          Authorization: 'Bearer oidc-access-token',
          Accept: 'text/event-stream',
        }),
        body: expect.any(String),
      }),
    )
    const sentBody = JSON.parse(String(mockFetch.mock.calls[0]?.[1]?.body))
    expect(sentBody.messages).toEqual([expect.objectContaining({ role: 'user', content: '找一个开发工具' })])

    expect(chat.messages.value).toHaveLength(2)
    expect(chat.messages.value[1]).toEqual(expect.objectContaining({
      role: 'assistant',
      content: '我找到了这些应用',
      status: 'done',
      appCards: [
        expect.objectContaining({ slug: 'code-helper', name: 'Code Helper' }),
      ],
    }))
  })

  it('uses local app search as a card fallback when the agent returns text only', async () => {
    streamItems = [
      { content: '可以试试这些开发工具。' },
      { type: 'RUN_FINISHED' },
    ]
    mockSearchApps.mockResolvedValue([
      { slug: 'code-helper', name: 'Code Helper', reason: '本地检索匹配' },
    ])

    const chat = useAgentChat()
    await chat.sendMessage('找一个开发工具')

    expect(mockSearchApps).toHaveBeenCalledWith({ query: '找一个开发工具', limit: 6 })
    expect(chat.messages.value[1]).toEqual(expect.objectContaining({
      content: '可以试试这些开发工具。',
      appCards: [
        expect.objectContaining({ slug: 'code-helper', name: 'Code Helper' }),
      ],
    }))
  })

  it('keeps the agent response when local card fallback fails', async () => {
    streamItems = [
      { content: '先给你几个方向。' },
      { type: 'RUN_FINISHED' },
    ]
    mockSearchApps.mockRejectedValue(new Error('search failed'))

    const chat = useAgentChat()
    await chat.sendMessage('找工具')

    expect(chat.error.value).toBe(null)
    expect(chat.messages.value[1]).toEqual(expect.objectContaining({
      content: '先给你几个方向。',
      status: 'done',
    }))
  })

  it('ignores local card fallback results after stopping the active run', async () => {
    let resolveSearch!: (cards: Array<{ slug: string, name: string }>) => void
    streamItems = [
      { content: '正在整理推荐。' },
      { type: 'RUN_FINISHED' },
    ]
    mockSearchApps.mockReturnValue(new Promise((resolve) => {
      resolveSearch = resolve
    }))

    const chat = useAgentChat()
    const sent = chat.sendMessage('找一个开发工具')
    await vi.waitFor(() => expect(mockSearchApps).toHaveBeenCalled())

    chat.stop()
    resolveSearch([{ slug: 'code-helper', name: 'Code Helper' }])
    await sent

    expect(chat.messages.value[1]?.appCards).toEqual([])
    expect(chat.messages.value[1]?.status).toBe('done')
  })

  it('routes non-members to membership without calling agent', async () => {
    mockCoin.isMember.value = false

    const chat = useAgentChat()
    const sent = await chat.sendMessage('找应用')

    expect(sent).toBe(false)
    expect(mockPush).toHaveBeenCalledWith('/membership')
    expect(mockFetch).not.toHaveBeenCalled()
  })

  it('refreshes account snapshot before membership check when missing', async () => {
    mockCoin.account.value = null
    mockCoin.isMember.value = true
    streamItems = [{ content: 'ok' }]

    const chat = useAgentChat()
    await chat.sendMessage('找应用')

    expect(mockRefresh).toHaveBeenCalled()
    expect(mockFetch).toHaveBeenCalled()
  })

  it('refreshes OIDC token once on 401 and retries stream without duplicating user prompt', async () => {
    mockFetch
      .mockResolvedValueOnce(Response.json({ code: 'UNAUTHENTICATED', message: '请先登录' }, { status: 401 }))
      .mockResolvedValueOnce(makeSseResponse([{ type: 'TEXT_MESSAGE_CONTENT', delta: '重试成功' }, { type: 'RUN_FINISHED' }]))
    mockGetSession
      .mockResolvedValueOnce({ data: { session: { access_token: 'expired-token' } }, error: null })
      .mockResolvedValueOnce({ data: { session: { access_token: 'fresh-token' } }, error: null })

    const chat = useAgentChat()
    await expect(chat.sendMessage('推荐应用')).resolves.toBe(true)

    expect(mockEnsureValidToken).toHaveBeenCalledWith({ force: true })
    expect(mockFetch).toHaveBeenCalledTimes(2)
    expect(chat.messages.value).toHaveLength(2)
    expect(chat.messages.value[1]?.content).toBe('重试成功')
  })

  it('captures run errors in assistant message', async () => {
    streamItems = [
      { type: 'RUN_ERROR', message: '超出每日限额' },
    ]

    const chat = useAgentChat()
    await chat.sendMessage('找应用')

    expect(chat.error.value).toBe('超出每日限额')
    expect(chat.messages.value[1]).toEqual(expect.objectContaining({
      status: 'error',
      content: '超出每日限额',
    }))
  })

  it('does not call agent when runtime config is incomplete', async () => {
    mockRuntimePublic.financeOrigin = ''

    const chat = useAgentChat()
    const sent = await chat.sendMessage('找应用')

    expect(sent).toBe(false)
    expect(chat.error.value).toBe('AI 助手配置未完成')
    expect(mockFetch).not.toHaveBeenCalled()
  })
})
