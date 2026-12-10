import { createContext, useCallback, useContext, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import type { Enclosure } from '../../shared/enclosures'
import { articleImageSource } from '../articleImages'
import { playback } from '../api'
import { bindMediaSession, seekPlayback, skipBack, skipForward, trackPlaybackPosition } from '../playback'
import type { Entry } from '../types'
import { Icon } from './Icon'

const speeds = [1, 1.25, 1.5, 1.75, 2]
const speedKey = 'paper-audio-speed'

interface AudioTrack {
  entry: Entry
  file: Enclosure
}

const AudioPlaybackContext = createContext<{
  active: AudioTrack | null
  playing: boolean
  online: boolean
  start: (entry: Entry, file: Enclosure) => void
  focus: () => void
} | null>(null)

function resumePosition(id: string, file: Enclosure) {
  const pending = playback.pending(id, file.url)
  return pending && pending.updatedAt > (file.updatedAt ?? 0) ? pending.position : file.position || 0
}

function savePosition(player: HTMLMediaElement, id: string, file: Enclosure, position: number) {
  return trackPlaybackPosition(player, position, value => playback.save({ id, url: file.url, ...value }))
}

function timeLabel(seconds: number) {
  const whole = Math.floor(seconds)
  const hours = Math.floor(whole / 3600)
  const minutes = Math.floor(whole / 60) % 60
  const rest = String(whole % 60).padStart(2, '0')
  return hours ? `${hours}:${String(minutes).padStart(2, '0')}:${rest}` : `${minutes}:${rest}`
}

export function AudioPlayback({ online, onOpenArticle, children }: {
  online: boolean; onOpenArticle: (entry: Entry) => void; children: ReactNode
}) {
  const audio = useRef<HTMLAudioElement>(null)
  const playButton = useRef<HTMLButtonElement>(null)
  const track = useRef<(AudioTrack & { dispose: () => void }) | null>(null)
  const [active, setActive] = useState<AudioTrack | null>(null)
  const [playing, setPlaying] = useState(false)
  const [failed, setFailed] = useState(false)
  const [position, setPosition] = useState(0)
  const [duration, setDuration] = useState(0)
  const [speed, setSpeed] = useState(() => {
    try {
      const rate = Number(localStorage.getItem(speedKey))
      if (speeds.includes(rate)) return rate
    } catch { /* Storage can be disabled. */ }
    return 1
  })

  const play = useCallback(() => {
    const current = track.current
    if (!current || !navigator.onLine) return
    const player = audio.current!
    setFailed(false)
    if (player.error) {
      const seconds = player.currentTime
      player.load()
      player.currentTime = seconds
    }
    void player.play().catch(error => {
      if (track.current === current && error.name !== 'AbortError') setFailed(true)
    })
  }, [])

  const start = useCallback((entry: Entry, file: Enclosure) => {
    const current = track.current
    if (current?.entry.id === entry.id && current.file.url === file.url) { play(); return }
    if (!navigator.onLine) return

    current?.dispose()
    const player = audio.current!
    const resume = resumePosition(entry.id, file)
    const stopSaving = savePosition(player, entry.id, file, resume)
    setActive({ entry, file })
    setPlaying(false)
    setPosition(resume)
    setDuration(0)
    // Set the source and request playback in the same user gesture.
    player.defaultPlaybackRate = speed
    player.src = file.url
    player.playbackRate = speed
    if (resume > 0) player.currentTime = resume
    const artwork = articleImageSource(entry) || entry.thumbnailUrl
    const stopSession = bindMediaSession(player, {
      title: entry.title, artist: entry.feedTitle, artwork: artwork ? [{ src: artwork }] : [],
    }, play)
    track.current = { entry, file, dispose: () => { stopSaving(); stopSession?.() } }
    play()
  }, [play, speed])

  const unload = useCallback((player: HTMLAudioElement) => {
    if (!track.current) return
    track.current.dispose()
    track.current = null
    player.pause()
    player.removeAttribute('src')
    player.load()
  }, [])

  useLayoutEffect(() => {
    const player = audio.current!
    return () => unload(player)
  }, [unload])

  const controls = useMemo(() => ({
    active, playing, online, start, focus: () => playButton.current?.focus(),
  }), [active, playing, online, start])

  function update(player: HTMLAudioElement) {
    if (!track.current) return
    setPosition(player.currentTime)
    setDuration(Number.isFinite(player.duration) ? player.duration : 0)
    setPlaying(!player.paused && !player.ended && !player.error)
  }

  function changeSpeed() {
    const rate = speeds[(speeds.indexOf(speed) + 1) % speeds.length]
    audio.current!.defaultPlaybackRate = rate
    audio.current!.playbackRate = rate
    setSpeed(rate)
    try { localStorage.setItem(speedKey, String(rate)) } catch { /* Storage can be disabled. */ }
  }

  const seek = (seconds: number) => {
    const player = audio.current!
    seekPlayback(player, seconds)
    update(player)
  }
  const onMediaUpdate = (event: React.SyntheticEvent<HTMLAudioElement>) => update(event.currentTarget)
  return <AudioPlaybackContext.Provider value={controls}>
    {children}
    <audio ref={audio} hidden preload="none" onLoadedMetadata={onMediaUpdate} onDurationChange={onMediaUpdate}
      onTimeUpdate={onMediaUpdate} onSeeked={onMediaUpdate} onPlay={onMediaUpdate} onPause={onMediaUpdate}
      onEnded={onMediaUpdate} onError={event => {
        if (!track.current) return
        setFailed(true)
        update(event.currentTarget)
      }} />
    {active && <section className="audio-mini-player" aria-label="Audio mini-player">
      <button className="audio-article" type="button" onClick={() => onOpenArticle(active.entry)}
        aria-label={`Open article ${active.entry.title}`} title={active.entry.title}>
        <strong>{active.entry.title}</strong><small>{active.entry.feedTitle}</small>
      </button>
      <div className="audio-controls">
        <button type="button" onClick={() => seek(audio.current!.currentTime - skipBack)} disabled={!duration} aria-label="Skip back 15 seconds">−15s</button>
        <button ref={playButton} type="button" onClick={() => playing ? audio.current!.pause() : play()}
          disabled={!playing && !online} aria-label={playing ? 'Pause audio' : 'Play audio'}>
          <Icon name={playing ? 'pause' : 'play'} />
        </button>
        <button type="button" onClick={() => seek(audio.current!.currentTime + skipForward)} disabled={!duration} aria-label="Skip forward 30 seconds">+30s</button>
        <button type="button" onClick={changeSpeed} aria-label={`Playback speed ${speed}x. Change speed`}>{speed}x</button>
        <button type="button" aria-label="Close mini-player" onClick={() => {
          unload(audio.current!)
          setActive(null)
          setPlaying(false)
        }}><Icon name="close" /></button>
      </div>
      <div className="audio-progress">
        <input type="range" min={0} max={duration || 1} step="any" value={Math.min(position, duration)}
          disabled={!duration} aria-label="Audio position" aria-valuetext={`${timeLabel(position)} of ${timeLabel(duration)}`}
          onChange={event => seek(event.currentTarget.valueAsNumber)} />
        <span>{timeLabel(position)} / {timeLabel(duration)}</span>
      </div>
      {(failed || !online && !playing) && <p role="status">{online
        ? <>This audio could not play. <a href={active.file.url} target="_blank" rel="noopener noreferrer">Open media file</a></>
        : 'Reconnect to play this audio.'}</p>}
    </section>}
  </AudioPlaybackContext.Provider>
}

export function EnclosurePlayers({ entry, files, posters }: {
  entry: Entry; files: Enclosure[]; posters: ReadonlyMap<string, string>
}) {
  const { active, playing, online, start, focus } = useContext(AudioPlaybackContext)!
  const currentUrl = active?.entry.id === entry.id ? active.file.url : undefined
  return <>
    {files.map((file, i) => {
      const isAudio = file.type.startsWith('audio')
      const label = `${isAudio ? 'audio' : 'video'}${files.length > 1 ? ` ${i + 1}` : ''}`
      const key = JSON.stringify([entry.id, file.url])
      if (isAudio) {
        const selected = file.url === currentUrl
        const isPlaying = selected && playing
        return <div className="enclosure-player" key={key}>
          <button type="button" disabled={!online && !isPlaying} aria-label={selected ? undefined : `Play ${label} for ${entry.title}`}
            onClick={() => isPlaying ? focus() : start(entry, file)}>
            {isPlaying ? 'Playing in mini-player' : selected ? 'Resume in mini-player' : `Play ${label}`}
          </button>
        </div>
      }
      const poster = posters.get(file.url)
      return <VideoPlayer key={key} file={file} poster={poster && articleImageSource(entry, poster)} label={label} title={entry.title} id={entry.id} />
    })}
    {!online && files.some(file => file.type.startsWith('audio') && (!playing || file.url !== currentUrl))
      && <p role="status">Connect to the internet to start audio.</p>}
  </>
}

function VideoPlayer({ file, poster, label, title, id }: {
  file: Enclosure; poster?: string; label: string; title: string; id: string
}) {
  const media = useRef<HTMLVideoElement>(null)
  const stopSaving = useRef<() => void>(undefined)
  const [started, setStarted] = useState(false)
  const [failed, setFailed] = useState(false)
  const [brokenPoster, setBrokenPoster] = useState<string>()
  const preview = poster !== brokenPoster ? poster : undefined

  useLayoutEffect(() => () => stopSaving.current?.(), [])

  function play() {
    const player = media.current!
    setFailed(false)
    setStarted(true)
    stopSaving.current?.()
    const resume = started ? player.currentTime : resumePosition(id, file)
    stopSaving.current = savePosition(player, id, file, resume)
    player.hidden = false
    player.src = file.url
    if (resume > 0) player.currentTime = resume
    player.focus()
    void player.play().catch(error => { if (error.name !== 'AbortError') setFailed(true) })
  }

  return <div className="enclosure-player">
    <div className={preview ? 'enclosure-preview' : undefined}>
      {preview && <img src={preview} alt="" onError={() => setBrokenPoster(preview)} />}
      {(!started || failed) && <button type="button" onClick={play} aria-label={`Play ${label} for ${title}`}><span>Play {label}</span></button>}
      <video ref={media} controls preload="none" hidden={!started} tabIndex={0} aria-label={`${label} for ${title}`}
        poster={preview} playsInline onError={() => setFailed(true)} />
    </div>
    {failed && <p role="status">This video could not play. <a href={file.url} target="_blank" rel="noopener noreferrer">Open media file</a></p>}
  </div>
}
