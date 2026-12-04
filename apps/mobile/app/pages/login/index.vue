<script lang="ts" setup>
import {
  IonBackButton,
  IonButtons,
  IonContent,
  IonHeader,
  IonIcon,
  IonPage,
  IonSpinner,
  IonTitle,
  IonToolbar,
} from '@ionic/vue'
import { shieldCheckmarkOutline } from 'ionicons/icons'
import { config } from '~/config'
import { getSafeLoginRedirect } from '~/utils/yunle-oidc'

const { startLogin, loading, isAuthenticated } = useCloudbaseAuth()
const route = useRoute()
const router = useRouter()
const toast = useToast()

const redirectTarget = computed(() => getSafeLoginRedirect(route.query.redirect, '/tabs/me'))
const redirecting = ref(false)

let loginNavigation: Promise<void> | undefined

async function completeLoginNavigation(): Promise<void> {
  if (loginNavigation)
    return loginNavigation

  loginNavigation = router.replace(redirectTarget.value).then(() => {})

  try {
    await loginNavigation
  }
  finally {
    loginNavigation = undefined
  }
}

watch(isAuthenticated, (value) => {
  if (value)
    void completeLoginNavigation()
}, { immediate: true })

async function handleStartLogin() {
  if (redirecting.value || loading.value)
    return
  redirecting.value = true
  try {
    await startLogin({ redirect: redirectTarget.value })
  }
  catch (err: unknown) {
    redirecting.value = false
    toast.showError(err instanceof Error ? err.message : '无法跳转登录页，请稍后重试')
  }
}
</script>

<template>
  <IonPage>
    <IonHeader :translucent="true">
      <IonToolbar>
        <IonButtons slot="start">
          <IonBackButton default-href="/tabs/me" text="返回" />
        </IonButtons>
        <IonTitle>登录</IonTitle>
      </IonToolbar>
    </IonHeader>

    <IonContent :fullscreen="true" class="ion-padding">
      <div class="auth-container" data-testid="oidc-login-entry">
        <div class="auth-header">
          <YlfLogoSvg class="auth-logo-icon" />
          <p class="auth-brand">
            云乐坊
          </p>
          <h1 class="auth-title">
            登录 YunLeFun ID
          </h1>
          <p class="auth-subtitle">
            统一使用 YunLeFun ID 登录，支持手机号验证码、邮箱验证码、密码与第三方账号
          </p>
        </div>

        <div class="auth-form">
          <button
            type="button"
            data-testid="oidc-login-button"
            class="auth-btn-primary"
            :disabled="redirecting || loading"
            @click="handleStartLogin"
          >
            <IonSpinner v-if="redirecting || loading" name="crescent" class="auth-btn-spinner" />
            <template v-else>
              <IonIcon :icon="shieldCheckmarkOutline" class="mr-2 text-lg" />
              <span>前往 YunLeFun ID 登录</span>
            </template>
          </button>

          <p class="auth-hint">
            将安全跳转至 <span class="font-mono">auth.yunle.fun</span> 完成身份验证后自动返回当前页面。
          </p>
        </div>

        <div class="auth-terms">
          <p class="auth-terms-text">
            登录即表示您同意
            <a href="#" class="auth-link" @click.prevent="openInAppBrowser(config.legal.terms)">服务条款</a>
            和
            <a href="#" class="auth-link" @click.prevent="openInAppBrowser(config.legal.privacy)">隐私政策</a>
          </p>
        </div>
      </div>
    </IonContent>
  </IonPage>
</template>

<style lang="scss" scoped>
.auth-container {
  max-width: 400px;
  margin: 0 auto;
  padding: 0 4px;
}

.auth-header {
  text-align: center;
  padding: 40px 16px 32px;
}

.auth-logo-icon {
  width: 64px;
  height: 64px;
  margin: 0 auto 12px;
  color: var(--ion-text-color, #000);
}

.auth-brand {
  font-size: 15px;
  font-weight: 500;
  color: var(--ion-color-medium, #8e8e93);
  margin: 0 0 4px;
}

.auth-title {
  font-size: 28px;
  font-weight: 700;
  color: var(--ion-text-color, #000);
  margin: 0 0 10px;
  letter-spacing: -0.5px;
}

.auth-subtitle {
  font-size: 14px;
  line-height: 1.5;
  color: var(--ion-color-medium, #8e8e93);
  margin: 0;
}

.auth-form {
  margin-bottom: 12px;
  padding: 0 16px;
}

.auth-btn-primary {
  display: flex;
  align-items: center;
  justify-content: center;
  width: 100%;
  height: 50px;
  border-radius: 12px;
  border: none;
  background: var(--ion-color-primary, #007aff);
  color: #fff;
  font-size: 17px;
  font-weight: 600;
  cursor: pointer;
  -webkit-tap-highlight-color: transparent;
  transition: opacity 0.15s ease;
  margin-bottom: 14px;

  &:active:not(:disabled) {
    opacity: 0.75;
  }

  &:disabled {
    opacity: 0.35;
    cursor: default;
  }
}

.auth-btn-spinner {
  width: 20px;
  height: 20px;
  color: #fff;
}

.auth-hint {
  font-size: 13px;
  color: var(--ion-color-medium, #8e8e93);
  text-align: center;
  margin-top: 4px;
  line-height: 1.5;
}

.auth-link {
  color: var(--ion-color-primary, #007aff);
  text-decoration: none;
  font-weight: 500;
}

.auth-terms {
  padding: 24px 16px 16px;
  text-align: center;
}

.auth-terms-text {
  font-size: 12px;
  color: var(--ion-color-medium, #8e8e93);
  line-height: 1.6;
  margin: 0;
}
</style>
