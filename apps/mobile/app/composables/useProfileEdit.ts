import { alertController } from '@ionic/vue'

// 手机号掩码正则：保留前 3 位和后 4 位
const PHONE_MASK_REGEX = /(\d{3})\d{4}(\d{4})/

export function useProfileEdit() {
  const toast = useToast()

  const {
    user,
    loading: authLoading,
    fetchUser,
    updateUserInfo,
  } = useCloudbaseAuth()

  // === 计算属性 ===
  const displayName = computed(() =>
    user.value?.nickname || userInfo.value.nickname || '未设置',
  )
  const displayDescription = computed(() => user.value?.description || '')
  const displayPhone = computed(() => {
    const phone = user.value?.phone
    if (!phone)
      return '未绑定'
    return phone.replace(PHONE_MASK_REGEX, '$1****$2')
  })
  const displayEmail = computed(() => user.value?.email || '未绑定')
  const avatarInitial = computed(() => (displayName.value || '云').charAt(0))
  const isPhoneBound = computed(() => !!user.value?.phone)
  const isEmailBound = computed(() => !!user.value?.email)

  // === 编辑昵称 ===
  async function editNickname() {
    const alert = await alertController.create({
      header: '修改昵称',
      inputs: [
        {
          name: 'nickname',
          type: 'text',
          placeholder: '请输入昵称',
          value: user.value?.nickname || '',
          attributes: { maxlength: 20 },
        },
      ],
      buttons: [
        { text: '取消', role: 'cancel' },
        {
          text: '完成',
          handler: async (data) => {
            const val = data.nickname?.trim()
            if (!val || val === (user.value?.nickname || ''))
              return
            await updateUserInfo({ nickname: val })
          },
        },
      ],
    })
    await alert.present()
  }

  // === 工具 ===
  async function copyToClipboard(text: string) {
    try {
      await navigator.clipboard.writeText(text)
      toast.showSuccess('已复制')
    }
    catch { /* silent */ }
  }

  async function handleRefresh() {
    await fetchUser()
    toast.showSuccess('已刷新')
  }

  return {
    // 状态
    user,
    authLoading,
    // 计算属性
    displayName,
    displayDescription,
    displayPhone,
    displayEmail,
    avatarInitial,
    isPhoneBound,
    isEmailBound,
    // 操作方法
    fetchUser,
    editNickname,
    copyToClipboard,
    handleRefresh,
    // Modal 子组件需要的 auth 方法
    updateUserInfo,
  }
}
