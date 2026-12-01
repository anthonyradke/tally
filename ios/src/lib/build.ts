// Which build of the app this is, sent with each request so the server can tell what's installed on the phone
// (app/app_seen.py, for phone build reminders): the version from app.json and the id app.config.js stamps into every
// build. Nothing else goes in these headers.
import Constants from 'expo-constants'

const VERSION = /^\d{1,4}\.\d{1,4}\.\d{1,4}$/
const BUILD = /^[0-9A-Za-z][0-9A-Za-z._-]{0,39}$/

interface Config { version?: string; extra?: Record<string, unknown> | null }

/** `X-Tally-App-Version` and `X-Tally-Build`, or nothing when either is missing or doesn't look right. */
export function buildHeaders(config: Config | null | undefined = Constants.expoConfig): Record<string, string> {
  const version = config?.version ?? ''
  const build = typeof config?.extra?.buildId === 'string' ? config.extra.buildId : ''
  return VERSION.test(version) && BUILD.test(build) ? { 'X-Tally-App-Version': version, 'X-Tally-Build': build } : {}
}
