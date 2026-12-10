import { Component, type ErrorInfo, type ReactNode } from 'react'

type Props = { children: ReactNode; fallback?: ReactNode; resetKey?: string }
type State = { failed: boolean; resetKey?: string }

export class ErrorBoundary extends Component<Props, State> {
  state: State = { failed: false, resetKey: this.props.resetKey }

  static getDerivedStateFromProps({ resetKey }: Props, state: State) {
    return resetKey !== state.resetKey ? { failed: false, resetKey } : null
  }

  static getDerivedStateFromError() {
    return { failed: true }
  }

  componentDidCatch(error: Error, info: ErrorInfo) {
    console.error('Paper interface error', error, info)
  }

  render() {
    if (!this.state.failed) return this.props.children
    return this.props.fallback ?? <main className="fatal-error">
      <img src="/brand/paper-logo.svg" alt="" />
      <h1>Paper hit an error</h1>
      <p>Your reading state is safe. Reload Paper to continue.</p>
      <button onClick={() => window.location.reload()}>Reload Paper</button>
    </main>
  }
}
