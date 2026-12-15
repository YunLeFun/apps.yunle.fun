import { flushPromises, mount } from '@vue/test-utils'
import { describe, expect, it } from 'vitest'
import UserAvatar from '../../app/components/user/Avatar.vue'

describe('user avatar', () => {
  it('shows the fallback when a configured avatar fails to load', async () => {
    const wrapper = mount(UserAvatar, {
      props: {
        src: '/missing-avatar.jpg',
        alt: '测试用户',
      },
      slots: {
        fallback: '<span data-testid="avatar-fallback">测</span>',
      },
    })
    await flushPromises()

    await wrapper.get('img').trigger('error')
    await flushPromises()

    expect(wrapper.find('img').exists()).toBe(false)
    expect(wrapper.get('[data-testid="avatar-fallback"]').text()).toBe('测')
    expect(wrapper.emitted('error')).toHaveLength(1)
  })

  it('renders a formal assets CDN avatar URL cleanly', async () => {
    const url = 'https://assets.yunle.fun/avatars/user.webp'
    const wrapper = mount(UserAvatar, {
      props: {
        src: url,
        alt: '测试用户',
      },
      slots: {
        fallback: '<span data-testid="avatar-fallback">测</span>',
      },
    })
    await flushPromises()

    expect(wrapper.get('img').attributes('src')).toBe(url)
  })

  it('shows the fallback immediately for decommissioned CloudBase avatar URLs', async () => {
    for (const src of [
      'cloud://test-env.bucket/avatars/user.jpg',
      'https://7975-test-env.tcb.qcloud.la/avatars/user.jpg',
    ]) {
      const wrapper = mount(UserAvatar, {
        props: {
          src,
          alt: '测试用户',
        },
        slots: {
          fallback: '<span data-testid="avatar-fallback">测</span>',
        },
      })
      await flushPromises()

      expect(wrapper.find('img').exists()).toBe(false)
      expect(wrapper.get('[data-testid="avatar-fallback"]').text()).toBe('测')
    }
  })
})
