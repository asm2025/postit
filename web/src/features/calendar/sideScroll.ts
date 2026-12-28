import type { CalendarView } from './range'

const DAY_WIDTH_REM = 7
const AXIS_WIDTH_REM = 4
const EDGE_PX = 48
const MAX_STEP_PX = 10

/** The narrowest the grid's inner box may be, so each day column keeps 7rem; Agenda has no minimum. */
export function gridMinWidth(view: CalendarView, workDays: number): string | undefined {
  if (view === 'agenda') return undefined
  if (view === 'month') return `${String(7 * DAY_WIDTH_REM)}rem`
  const days = view === 'workweek' ? workDays : 7
  return `calc(${String(AXIS_WIDTH_REM)}rem + ${String(days * DAY_WIDTH_REM)}rem)`
}

/** The amount to add to a frame's scrollLeft to center a day in it. */
export function centerOffset(frame: DOMRect, day: DOMRect): number {
  return day.left - frame.left + day.width / 2 - frame.width / 2
}

/** The horizontal scroll step for a pointer at `x`: 0 away from the edges, at most 10 px a frame. */
export function edgeStep(x: number, frame: DOMRect): number {
  if (x < frame.left + EDGE_PX) {
    const distance = (frame.left + EDGE_PX - x) / EDGE_PX
    return -Math.min(MAX_STEP_PX, Math.ceil(distance * MAX_STEP_PX))
  }
  if (x > frame.right - EDGE_PX) {
    const distance = (x - (frame.right - EDGE_PX)) / EDGE_PX
    return Math.min(MAX_STEP_PX, Math.ceil(distance * MAX_STEP_PX))
  }
  return 0
}

/**
 * Scrolls the frame sideways while a dragged post is held near either edge, following both mouse and touch moves.
 * Returns the function that stops it.
 */
export function startEdgeScroll(frame: HTMLElement): () => void {
  let pointerX: number | null = null
  let stopped = false
  let frameRequest = 0

  const onMouseMove = (event: MouseEvent) => {
    pointerX = event.clientX
  }
  const onTouchMove = (event: TouchEvent) => {
    const touch = event.touches.item(0)
    if (touch !== null) pointerX = touch.clientX
  }
  const tick = () => {
    if (stopped) return
    if (pointerX !== null) {
      const step = edgeStep(pointerX, frame.getBoundingClientRect())
      if (step !== 0) frame.scrollLeft += step
    }
    frameRequest = requestAnimationFrame(tick)
  }

  document.addEventListener('mousemove', onMouseMove)
  document.addEventListener('touchmove', onTouchMove, { passive: true })
  frameRequest = requestAnimationFrame(tick)

  return () => {
    if (stopped) return
    stopped = true
    document.removeEventListener('mousemove', onMouseMove)
    document.removeEventListener('touchmove', onTouchMove)
    cancelAnimationFrame(frameRequest)
  }
}
