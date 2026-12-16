import { http } from '@kit.NetworkKit'
import { webview } from '@kit.ArkWeb'
import { preferences } from '@kit.ArkData'
import { Application, catalog, guestUrl, GuestBridge, permittedNavigation } from '../Catalog'

@Entry
@Component
struct Index {
  @State apps: Application[] = []
  @State selected: Application | undefined = undefined
  @State home: string[] = []
  @State source: string = ''
  @State query: string = ''
  @State loading: boolean = false
  @State notice: string = ''
  @State saving: boolean = false
  @State tabIndex: number = 0
  private controller: webview.WebviewController = new webview.WebviewController()
  private bridge: GuestBridge = new GuestBridge()
  private store?: preferences.Preferences
  private request?: http.HttpRequest

  aboutToAppear(): void {
    try {
      this.store = preferences.getPreferencesSync(getContext(this), { name: 'guest' })
      this.home = this.store.getSync('home', []) as string[]
    } catch {
      this.notice = '无法读取本机云居'
    }
    this.refresh()
  }

  aboutToDisappear(): void {
    this.cancelRefresh()
  }

  cancelRefresh(): void {
    const request = this.request
    this.request = undefined
    this.loading = false
    request?.destroy()
  }

  async refresh(): Promise<void> {
    if (this.loading) return
    this.loading = true
    const req = http.createHttp()
    this.request = req
    try {
      const response = await req.request('https://api.yunle.fun/v1/apps/public', {
        method: http.RequestMethod.GET, expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000, readTimeout: 8000, maxLimit: 2097152
      })
      if (this.request !== req) return
      if (response.responseCode !== 200) throw new Error('catalog unavailable')
      this.apps = catalog(response.result as string)
      if (this.selected) {
        const id = this.selected._id
        this.selected = this.apps.find((app: Application) => app._id === id)
        if (!this.selected || guestUrl(this.selected) !== this.source) this.source = ''
      }
      this.notice = ''
    } catch {
      if (this.request !== req) return
      this.notice = '工坊暂时无法刷新，请检查网络后重试'
    } finally {
      if (this.request === req) {
        req.destroy()
        this.request = undefined
        this.loading = false
      }
    }
  }

  async toggleHome(id: string): Promise<void> {
    if (this.saving) return
    this.saving = true
    const next = this.home.includes(id) ? this.home.filter((value: string) => value !== id) : this.home.concat([id])
    try {
      if (!this.store) throw new Error('storage unavailable')
      this.store.putSync('home', next)
      await this.store.flush()
      this.home = next
    } catch {
      this.notice = '无法保存云居'
    } finally {
      this.saving = false
    }
  }

  onBackPress(): boolean {
    if (this.source) { this.source = ''; return true }
    if (this.selected) { this.selected = undefined; return true }
    return false
  }

  @Builder
  directory(title: string, items: Application[]) {
    Column({ space: 12 }) {
      Text(title).fontSize(26).fontWeight(FontWeight.Bold)
      Search({ value: this.query, placeholder: '搜索应用和开发者' }).onChange((text: string) => this.query = text)
      if (this.notice) { Text(this.notice) }
      Button(this.loading ? '取消刷新' : '刷新工坊').onClick(() => {
        if (this.loading) this.cancelRefresh()
        else this.refresh()
      })
      if (!items.length && !this.loading) { Text('暂无应用') }
      List({ space: 12 }) {
        ForEach(items.filter((app: Application) => (app.name + (app.developerName ?? '')).includes(this.query)),
          (app: Application) => {
            ListItem() {
              Button(app.name).width('100%').onClick(() => { this.selected = app })
            }
          }, (app: Application) => app._id)
      }.layoutWeight(1)
    }.padding(16).height('100%').width('100%')
  }

  @Builder
  detail(app: Application) {
    Column({ space: 18 }) {
      Button('返回').onClick(() => { this.selected = undefined })
      Text(app.name).fontSize(26).fontWeight(FontWeight.Bold)
      Text(app.description ?? '').maxLines(6).textOverflow({ overflow: TextOverflow.Ellipsis })
      Button(this.home.includes(app._id) ? '移出云居' : '加入云居').enabled(!this.saving).onClick(() => { this.toggleHome(app._id) })
      if (guestUrl(app)) {
        Button('访客打开').onClick(() => { this.source = guestUrl(app) })
      } else {
        Text('此预览版暂不支持运行该应用')
      }
      if (this.notice) { Text(this.notice) }
    }.padding(20).width('100%')
  }

  build() {
    Column() {
      if (this.source !== '') {
        Button('结束会话').onClick(() => { this.source = '' })
        Web({ src: this.source, controller: this.controller, incognitoMode: true })
          .javaScriptAccess(true).fileAccess(false).domStorageAccess(false)
          .mixedMode(MixedMode.None).multiWindowAccess(false)
          .javaScriptProxy({ object: this.bridge, name: 'YunleGuest', methodList: ['platform'], controller: this.controller })
          .onLoadIntercept((event) => {
            if (!event) return true
            return event.data.isMainFrame() && !permittedNavigation(this.source, event.data.getRequestUrl())
          }).layoutWeight(1)
      } else if (this.selected) {
        this.detail(this.selected)
      } else {
        Tabs({ barPosition: BarPosition.End, index: this.tabIndex }) {
          TabContent() { this.directory('云居', this.apps.filter((app: Application) => this.home.includes(app._id))) }.tabBar('云居')
          TabContent() { this.directory('寻乐', this.apps.filter((app: Application) => app.category === '游戏')) }.tabBar('寻乐')
          TabContent() { this.directory('工坊', this.apps) }.tabBar('工坊')
          TabContent() {
            Column({ space: 12 }) {
              Text('访客').fontSize(26)
              Text('云居仅保存在此设备。访客预览不提供登录、同步和支付。')
            }.padding(20)
          }.tabBar('我')
        }.onChange((index: number) => { this.tabIndex = index })
      }
    }.width('100%').height('100%')
  }
}
