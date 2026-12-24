import { screen } from '@testing-library/react'
import { deliveryFixture } from '@/test/jobsServer'
import { renderApp } from '@/test/render'
import { DeliveryRow } from './DeliveryRow'

function renderRow(over: Parameters<typeof deliveryFixture>[0]) {
  const delivery = deliveryFixture(over)
  return renderApp(
    <ul>
      <DeliveryRow delivery={delivery} deliveries={[delivery]} account={undefined} platform={undefined} zone="UTC" />
    </ul>,
  )
}

it('shows how often a delivery was tried and when last, in the row zone', async () => {
  renderRow({ state: 'failed', tries: 3, last_tried_at: '2036-06-01T12:34:00Z' })
  expect(await screen.findByText('Tried 3 times, last Jun 1, 2036, 12:34 PM UTC')).toBeInTheDocument()
})

it.each([0, 1])('shows nothing for %i tries', async (tries) => {
  renderRow({ state: 'failed', tries, last_tried_at: tries > 0 ? '2036-06-01T12:34:00Z' : null })
  await screen.findByText('a1')
  expect(screen.queryByText(/^Tried /)).toBeNull()
})
