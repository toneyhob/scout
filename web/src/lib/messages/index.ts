import { common } from './common.ts'
import { inspect } from './inspect.ts'
import { storage } from './storage.ts'
import { uitests } from './uitests.ts'

/** Every UI text in English and Thai. Each area file prefixes its keys with its own area, so the spread never
 *  lets one file override another. */
export const messages = { ...common, ...inspect, ...storage, ...uitests }
export type MessageKey = keyof typeof messages
