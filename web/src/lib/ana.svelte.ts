import type { AnaEvent, AnaState } from './types'

export const ANA_CAPACITY = 2000

/** Firebase timeline, fed by the same /ws/ui connection as the network list (see net.svelte.ts).
    Events live in a plain array and `version` announces changes, as for network rows. */
class AnaStore {
  events: AnaEvent[] = []
  version = $state(0)
  states = $state<AnaState[]>([])
  /** Events at or below this id were already there when the page loaded; newer ones are highlighted. */
  seenUpTo = 0

  snapshot(events: AnaEvent[], states: AnaState[]) {
    this.events = events
    this.seenUpTo = events.at(-1)?.id ?? 0
    this.states = states
    this.version++
  }

  add(events: AnaEvent[]) {
    this.events.push(...events)
    if (this.events.length > ANA_CAPACITY) this.events.splice(0, this.events.length - ANA_CAPACITY)
    this.version++
  }

  setStates(states: AnaState[]) {
    const key = (s: AnaState) => `${s.udid}|${s.bundleId}`
    const updated = new Map(states.map((s) => [key(s), s]))
    this.states = [...this.states.filter((s) => !updated.has(key(s))), ...states]
  }

  cleared(udid?: string) {
    this.events = udid ? this.events.filter((e) => e.udid !== udid) : []
    this.version++
  }
}

export const ana = new AnaStore()
