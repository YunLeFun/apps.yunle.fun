<script setup lang="ts">
import type { AppRecord } from '~/types/app'
import {
  IonBackButton,
  IonButton,
  IonButtons,
  IonContent,
  IonHeader,
  IonIcon,
  IonInput,
  IonItem,
  IonList,
  IonNote,
  IonPage,
  IonSelect,
  IonSelectOption,
  IonSpinner,
  IonTextarea,
  IonTitle,
  IonToolbar,
  onIonViewWillEnter,
} from '@ionic/vue'
import { checkmark } from 'ionicons/icons'

const route = useRoute()
const router = useRouter()
const { getMyAppBySlug } = useApps()

const slug = computed(() => (route.params as { slug?: string }).slug ?? '')
const loading = ref(true)
const loadError = ref('')
const appData = ref<AppRecord | null>(null)
const initialized = ref(false)

const {
  form,
  saving,
  iconUploadBusy,
  slugError,
  slugChecking,
  nameError,
  nameChecking,
  nameAvailable,
  isDirty,
  SLUG_REGEX,
  onSlugInput,
  handleSubmit,
} = useAppForm('edit', appData)

async function loadApp() {
  try {
    loading.value = true
    loadError.value = ''
    appData.value = await getMyAppBySlug(slug.value)
    if (!appData.value) {
      loadError.value = '应用不存在或无权访问'
    }
    initialized.value = true
  }
  catch {
    loadError.value = '加载失败，请稍后重试'
  }
  finally {
    loading.value = false
  }
}

function goBack() {
  router.replace('/workshop')
}

onIonViewWillEnter(() => {
  if (slug.value)
    loadApp()
})

watch(slug, (val) => {
  if (val && !initialized.value)
    loadApp()
})
</script>

<template>
  <IonPage>
    <IonHeader :translucent="true">
      <IonToolbar>
        <IonButtons slot="start">
          <IonBackButton default-href="/workshop" text="返回" />
        </IonButtons>
        <IonTitle>编辑应用</IonTitle>
        <IonButtons slot="end">
          <IonButton :disabled="saving || iconUploadBusy || !isDirty || !form.name.trim() || !!nameError || nameChecking || !!slugError" @click="handleSubmit">
            <IonIcon v-if="!saving" slot="icon-only" :icon="checkmark" />
            <IonSpinner v-else name="crescent" />
          </IonButton>
        </IonButtons>
      </IonToolbar>
    </IonHeader>

    <IonContent :fullscreen="true" class="ion-padding">
      <!-- 加载中 -->
      <AppPageLoading v-if="loading" label="正在加载应用信息" />

      <!-- 加载失败 -->
      <div v-else-if="loadError" class="error-state">
        <div class="error-icon">
          😵
        </div>
        <p class="error-title">
          {{ loadError }}
        </p>
        <div class="error-actions">
          <IonButton fill="outline" shape="round" @click="loadApp">
            重试
          </IonButton>
          <IonButton fill="clear" shape="round" @click="goBack">
            返回列表
          </IonButton>
        </div>
      </div>

      <form v-else @submit.prevent="handleSubmit">
        <!-- 图标预览 -->
        <AppIconPreview :emoji="form.emoji" :theme-color="form.themeColor" :logo="form.logo" :icon-assets="form.iconAssets" />

        <!-- 基本信息 -->
        <IonList inset>
          <IonItem :class="{ 'ion-invalid': nameError, 'ion-valid': nameAvailable }">
            <IonInput
              v-model="form.name"
              label="名称"
              label-placement="stacked"
              placeholder="输入应用名称"
              :maxlength="50"
              required
            />
            <IonSpinner v-if="nameChecking" slot="end" name="crescent" class="slug-spinner" />
          </IonItem>
          <IonNote
            class="name-availability-note"
            :color="nameError ? 'danger' : nameAvailable ? 'success' : 'medium'"
            aria-live="polite"
          >
            {{ nameChecking ? '正在检查名称…' : nameError || (nameAvailable ? '名称可用' : '显示名称可重复，上架市场时另选唯一短名') }}
          </IonNote>

          <IonItem :class="{ 'ion-invalid': slugError, 'ion-valid': !slugError && !slugChecking && form.slug && SLUG_REGEX.test(form.slug) }">
            <IonInput
              v-model="form.slug"
              label="标识符 (slug)"
              label-placement="stacked"
              placeholder="my-app"
              :maxlength="50"
              class="font-mono"
              @ion-input="onSlugInput"
            />
            <IonSpinner v-if="slugChecking" slot="end" name="crescent" class="slug-spinner" />
            <IonNote v-if="slugError" slot="error">
              {{ slugError }}
            </IonNote>
            <IonNote v-else slot="helper">
              在你的命名空间内唯一，用于个人应用地址
            </IonNote>
          </IonItem>

          <IonItem>
            <IonInput
              v-model="form.tagline"
              label="一句话简介（选填）"
              label-placement="stacked"
              placeholder="概括核心用途，留空时列表显示详细介绍"
              :maxlength="30"
              :counter="true"
            />
          </IonItem>

          <IonItem>
            <IonTextarea
              v-model="form.description"
              label="详细介绍"
              label-placement="stacked"
              placeholder="介绍应用的功能和使用场景"
              :rows="3"
              :maxlength="300"
              :auto-grow="true"
            />
          </IonItem>
        </IonList>

        <!-- Emoji 选择 -->
        <AppEmojiPicker v-model="form.emoji" />

        <!-- 主题色选择 -->
        <AppThemeColorPicker v-model="form.themeColor" />

        <AppIconAssetsEditor v-model:icon-assets="form.iconAssets" v-model:legacy-logo="form.logo" v-model:busy="iconUploadBusy" />

        <!-- 链接信息 -->
        <div class="section-header">
          链接
        </div>
        <IonList inset>
          <IonItem>
            <IonInput
              v-model="form.websiteUrl"
              label="网址（必填）"
              label-placement="stacked"
              placeholder="https://example.com"
              type="url"
            />
          </IonItem>

          <IonItem>
            <IonInput
              v-model="form.privacyPolicyUrl"
              label="隐私政策（必填）"
              label-placement="stacked"
              placeholder="https://example.yunle.fun/privacy"
              type="url"
            />
          </IonItem>

          <IonItem>
            <IonInput
              v-model="form.supportUrl"
              label="支持链接（必填）"
              label-placement="stacked"
              placeholder="https://support.yunle.fun"
              type="url"
            />
          </IonItem>

          <IonItem>
            <IonInput
              v-model="form.githubRepo"
              label="GitHub 仓库"
              label-placement="stacked"
              placeholder="owner/repo"
            />
            <IonNote slot="helper">
              格式：owner/repo
            </IonNote>
          </IonItem>

          <IonItem>
            <IonInput
              v-model="form.backupUrl"
              label="备用链接"
              label-placement="stacked"
              placeholder="https://mirror.example.com"
              type="url"
            />
          </IonItem>
        </IonList>

        <!-- 分类 -->
        <AppCategoryPicker v-model="form.category" />

        <!-- 标签 -->
        <AppTagInput v-model="form.tags" />

        <!-- 分发属性 -->
        <IonList inset class="mt-4">
          <IonItem>
            <IonSelect v-model="form.audience" label="可见范围" label-placement="stacked">
              <IonSelectOption value="public">
                公开
              </IonSelectOption>
              <IonSelectOption value="workshop">
                坊客专属
              </IonSelectOption>
              <IonSelectOption value="owner">
                仅自己
              </IonSelectOption>
            </IonSelect>
            <IonNote slot="helper">
              {{ form.audience === 'workshop' ? '仅在个人工坊展示，站点访问权限由开发者决定' : form.audience === 'owner' ? '仅你本人可以在创作管理中看到' : '发布后展示在个人主页，可另行投稿云乐坊' }}
            </IonNote>
          </IonItem>
          <IonItem>
            <IonSelect v-model="form.accessMode" label="访问方式" label-placement="stacked">
              <IonSelectOption value="public">
                直接访问
              </IonSelectOption>
              <IonSelectOption value="login_required">
                登录后使用
              </IonSelectOption>
              <IonSelectOption value="invite_only">
                仅限受邀用户
              </IonSelectOption>
            </IonSelect>
          </IonItem>
          <IonItem>
            <IonSelect v-model="form.releaseStage" label="发布阶段" label-placement="stacked">
              <IonSelectOption value="stable">
                Stable
              </IonSelectOption>
              <IonSelectOption value="beta">
                Beta
              </IonSelectOption>
            </IonSelect>
            <IonNote slot="helper">
              保存后立即形成新版本；云乐坊继续展示已审核版本
            </IonNote>
          </IonItem>
        </IonList>

        <!-- 保存按钮 -->
        <div class="px-4 pb-8 pt-4">
          <IonButton
            expand="block"
            :disabled="saving || iconUploadBusy || !isDirty || !form.name.trim() || !!nameError || nameChecking || !!slugError || slugChecking"
            class="submit-btn"
            @click="handleSubmit"
          >
            <IonSpinner v-if="saving" name="crescent" class="mr-2" />
            {{ saving ? '保存中...' : '保存修改' }}
          </IonButton>
        </div>
      </form>
    </IonContent>
  </IonPage>
</template>

<style scoped>
.error-state {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 8px;
  padding: 80px 24px 0;
}

.error-icon {
  font-size: 48px;
  opacity: 0.4;
  margin-bottom: 4px;
}

.error-title {
  font-size: 17px;
  font-weight: 500;
  color: var(--ion-color-medium);
  text-align: center;
}

.error-actions {
  display: flex;
  gap: 8px;
  margin-top: 8px;
}

.section-header {
  padding: 24px 20px 6px;
  font-size: 13px;
  font-weight: 400;
  color: var(--ion-color-medium);
  text-transform: uppercase;
  letter-spacing: 0.02em;
}

.slug-spinner {
  width: 16px;
  height: 16px;
  color: var(--ion-color-medium);
}

.name-availability-note {
  display: block;
  min-height: 18px;
  margin: 4px 16px 8px;
  font-size: 12px;
}

.submit-btn {
  --border-radius: 14px;
  font-weight: 600;
  font-size: 17px;
  height: 50px;
}
</style>
