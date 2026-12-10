import { FeedChecks } from './FeedChecks'
import { lazy, Suspense, useState, type ReactNode } from 'react'
import { SubscribeBookmarklet } from './SubscribeBookmarklet'

const SubscriptionTools = lazy(() => import('./SubscriptionTools').then(module => ({ default: module.SubscriptionTools })))

export function FeedSettings({ children, onChanged, initialView = 'manage' }: { initialView?: 'manage' | 'discover'; children: ReactNode; onChanged: () => Promise<unknown> }) {
  const [transfer, setTransfer] = useState(initialView === 'discover')
  return <div className="feed-settings">
    <div className="feed-settings-switch" role="group" aria-label="Feed settings view">
      <button type="button" aria-pressed={!transfer} onClick={() => setTransfer(false)}>Manage feeds</button>
      <button type="button" aria-pressed={transfer} onClick={() => setTransfer(true)}>Discover and transfer</button>
    </div>
    <div className={transfer ? 'feed-settings-transfer' : 'feed-settings-manage'}>
      {transfer ? <Suspense fallback={<p role="status">Loading subscription tools...</p>}>
        <SubscriptionTools onChanged={onChanged} intro={<SubscribeBookmarklet />} />
      </Suspense> : <FeedChecks>{children}</FeedChecks>}
    </div>
  </div>
}
