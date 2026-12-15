<script setup lang="ts">
// 微信基础页面

defineProps<{
  type: 'success' | 'warn' | 'info' | 'custom'
}>()
</script>

<template>
  <div class="weui-msg">
    <div class="weui-msg__icon-area">
      <YlfLogoSvg v-if="type === 'custom'" />
      <i
        v-if="type === 'success'"
        class="weui-icon-success weui-icon_msg"
      />
      <i
        v-if="type === 'warn'"
        class="weui-icon_msg weui-icon-warn"
      />
      <i
        v-if="type === 'info'"
        class="weui-icon_msg weui-icon-info"
      />
    </div>
    <div class="weui-msg__text-area">
      <div
        v-if="type !== 'custom'"
        class="brand"
      >
        <YlfLogoSvg width="24" height="24" />
        <span>
          云乐坊
        </span>
      </div>

      <h2 class="weui-msg__title">
        <slot name="title" />
      </h2>

      <p class="weui-msg__desc">
        <slot name="desc" />
      </p>
    </div>

    <div class="weui-msg__opr-area">
      <p class="weui-btn-area">
        <slot name="actions" />
      </p>
    </div>
  </div>
</template>

<style scoped>
.brand {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 4px;
  margin-bottom: 16px;
}
</style>
