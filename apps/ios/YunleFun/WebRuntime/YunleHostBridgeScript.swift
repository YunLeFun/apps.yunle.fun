/// The same page-facing transport is installed by each native WebKit host.
/// Native dispatchers remain responsible for source checks and capability access.
enum YunleHostBridgeScript {
    static let source = """
    (function () {
      if (window.ylf) { return }
      function invoke(method, params) {
        return window.webkit.messageHandlers.ylf.postMessage({ method: method, params: params || {} })
      }
      window.ylf = {
        version: 9,
        inYunleApp: true,
        invoke: invoke,
        canIUse: function (method) { return invoke('canIUse', { method: method }) },
        authorizeWebsite: async function () {
          if (!await invoke('canIUse', { method: 'authorizeWebsite' })) { return 'unsupported' }
          const result = await invoke('authorizeWebsite')
          return result === 'retry' ? invoke('authorizeWebsite') : result
        },
        openAuthSession: function (params) { return invoke('openAuthSession', params) },
        getEnv: function () { return invoke('getEnv') },
        setAppNavigation: function (configuration) { return invoke('setAppNavigation', { configuration: configuration }) },
        setAppPanel: function (configuration) { return invoke('setAppPanel', { configuration: configuration }) },
        showActionSheet: function (configuration) { return invoke('showActionSheet', { configuration: configuration }) },
        showConfirm: function (configuration) { return invoke('showConfirm', { configuration: configuration }) },
        hideCapsule: function () { return invoke('setCapsuleVisible', { visible: false }) },
        showCapsule: function () { return invoke('setCapsuleVisible', { visible: true }) },
        hideTitleBar: function () { return invoke('setTitleBarVisible', { visible: false }) },
        showTitleBar: function () { return invoke('setTitleBarVisible', { visible: true }) },
        closeBrowser: function () { return invoke('close') },
        haptic: function (style) { return invoke('haptic', { style: style }) },
        setClipboard: function (text) { return invoke('setClipboard', { text: text }) },
      }
    })()
    """
}
