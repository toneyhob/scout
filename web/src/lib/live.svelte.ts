import { api } from './api'
import type { LiveState } from './types'

export function liveBanner(state: LiveState | null): 'opening' | 'controlling' | null {
  if (state?.status === 'starting') return 'opening'
  return state?.status === 'ready' ? 'controlling' : null
}

/** The AI or script session on the Host; null when an older Host says nothing about it. */
class Live {
  state = $state<LiveState | null>(null)
  stopping = $state(false)
  /** Why the last Stop failed. */
  error = $state('')

  set(state: LiveState | null) {
    if (state?.status !== this.state?.status) this.error = ''
    this.state = state
  }

  async stop() {
    if (this.stopping) return
    this.stopping = true
    this.error = ''
    try {
      await api.live.stop()
    } catch (e) {
      this.error = (e as Error).message
    }
    this.stopping = false
  }
}

export const live = new Live()
