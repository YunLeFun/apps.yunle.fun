/**
 * Auth 统一入口 composable
 */
export function useCloudbaseAuth() {
  const core = useCloudbaseAuthCore()

  return {
    // 核心状态
    user: readonly(core.user),
    loading: readonly(core.loading),
    error: readonly(core.error),
    isAuthenticated: core.isAuthenticated,

    // OIDC & 通用
    startLogin: core.startLogin,
    completeCallback: core.completeCallback,
    logout: core.logout,
    fetchUser: core.fetchUser,
    checkAuthStatus: core.checkAuthStatus,
    ensureValidToken: core.ensureValidToken,
    refreshSession: core.refreshSession,
    clearAuth: core.clearAuth,
    updateUserInfo: core.updateUserInfo,
  }
}
