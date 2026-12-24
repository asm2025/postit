import { Button } from '@/components/ui/button'
import { Popover, PopoverContent, PopoverTrigger } from '@/components/ui/popover'
import { CalendarItem, type DayItem } from './CalendarItem'
import type { CalendarItem as CalendarItemDto } from './queries'

interface Props {
  label: string
  items: DayItem[]
  zone: string
  canMove: boolean
  onMove: (item: CalendarItemDto) => void
}

/** The rest of a crowded day, in a popover: move actions, no drag, since the popover covers the grid. */
export function DayMore({ label, items, zone, canMove, onMove }: Props) {
  return (
    <Popover>
      <PopoverTrigger asChild>
        <Button type="button" variant="ghost" size="xs" className="w-fit" data-day-more="">
          {label}
        </Button>
      </PopoverTrigger>
      <PopoverContent align="start" className="w-80">
        <ul className="flex flex-col gap-1">
          {items.map(({ item, pending }) => (
            <li key={item.job_id}>
              <CalendarItem
                item={item}
                zone={zone}
                pending={pending}
                onMove={
                  canMove && item.status === 'scheduled'
                    ? () => {
                        onMove(item)
                      }
                    : undefined
                }
              />
            </li>
          ))}
        </ul>
      </PopoverContent>
    </Popover>
  )
}
