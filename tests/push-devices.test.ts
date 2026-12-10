import { afterEach, expect, it, vi } from 'vitest'
import { PaperDatabase } from '../src/server/db.js'
import { boundedApiRequest } from '../src/server/feed-http.js'
import { PushDevices } from '../src/server/push-devices.js'

vi.mock('../src/server/feed-http.js', async importOriginal => ({
  ...await importOriginal<typeof import('../src/server/feed-http.js')>(),
  boundedApiRequest: vi.fn(async () => ({ status: 204 })),
}))

afterEach(() => {
  vi.useRealTimers()
  vi.clearAllMocks()
})

it('holds wakes during sync and sends one matching event per device after completion', async () => {
  vi.useFakeTimers()
  const db = new PaperDatabase(':memory:')
  const origin = 'http://127.0.0.1:8080'
  let syncing = true
  const devices = new PushDevices(db.pushDevices, [origin], () => syncing)
  try {
    for (const [path, events] of [
      ['/all', undefined], ['/state', ['state']], ['/arrivals', ['new_entries']], ['/briefing', ['briefing_ready']],
    ] as const) {
      await devices.register({ name: path, kind: 'unifiedpush', endpoint: origin + path, events }, new AbortController().signal)
    }

    devices.wake('state')
    await vi.advanceTimersByTimeAsync(5000)
    expect(boundedApiRequest).not.toHaveBeenCalled()
    devices.wake('new_entries')
    devices.wake('new_entries')
    syncing = false
    await vi.advanceTimersByTimeAsync(5000)
    const sent = () => vi.mocked(boundedApiRequest).mock.calls.map(([url, _origins, { body }]) =>
      [url.pathname, JSON.parse(String(body))])
    expect(sent()).toEqual(expect.arrayContaining([
      ['/all', { event: 'new_entries', cursor: expect.any(Number) }],
      ['/arrivals', { event: 'new_entries', cursor: expect.any(Number) }],
      ['/state', { event: 'state', cursor: expect.any(Number) }],
    ]))
    expect(sent()).toHaveLength(3)

    vi.clearAllMocks()
    devices.wake('briefing_ready')
    await vi.advanceTimersByTimeAsync(1000)
    expect(sent()).toEqual(expect.arrayContaining(['/all', '/briefing'].map(path =>
      [path, { event: 'briefing_ready', cursor: expect.any(Number) }])))
    expect(sent()).toHaveLength(2)
  } finally { await devices.stop(); db.close() }
})

it('caps registrations at twenty and updates existing endpoints at the limit', () => {
  const db = new PaperDatabase(':memory:')
  try {
    const input = { name: 'Device', kind: 'webhook', events: ['state'] } as const
    const register = (number: number, name: string = input.name) =>
      db.pushDevices.register({ ...input, events: [...input.events], name, endpoint: `https://example.test/${number}` })
    const first = register(0)
    for (let number = 1; number < 20; number++) register(number)
    expect(() => register(20)).toThrow('Paper supports up to 20 push devices.')
    expect(register(0, 'Updated')).toEqual({ ...first, name: 'Updated' })
    expect(db.pushDevices.list()).toHaveLength(20)
  } finally { db.close() }
})
