import { screen } from '@testing-library/react'
import { deliveryFixture } from '@/test/jobsServer'
import { renderApp } from '@/test/render'
import { DeliveryRow } from './DeliveryRow'

function renderRow(over: Parameters<typeof deliveryFixture>[0], zone = 'UTC') {
  const delivery = deliveryFixture(over)
  return renderApp(
    <ul>
      <DeliveryRow delivery={delivery} deliveries={[delivery]} account={undefined} platform={undefined} zone={zone} />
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

it("shows the agent's message in place of the class text", async () => {
  renderRow({
    state: 'failed',
    last_error: {
      class: 'permanent',
      code: 'validation',
      message: { key: 'p1.refused', en: 'The platform refused this post.' },
    },
  })
  expect(await screen.findByText('Last error: The platform refused this post.')).toBeInTheDocument()
  expect(screen.queryByText('Last error: Will not work as is')).toBeNull()
})

it('shows the class text without a message', async () => {
  renderRow({ state: 'failed', last_error: { class: 'permanent', code: 'remote' } })
  expect(await screen.findByText('Last error: Will not work as is')).toBeInTheDocument()
})

it('says when a quota-parked delivery resumes, in the reader zone, and that it can be canceled until then', async () => {
  renderRow(
    {
      state: 'parked',
      parked_reason: 'quota_exceeded',
      resumes_at: '2036-06-02T00:00:00Z',
    },
    'Asia/Riyadh',
  )
  expect(
    await screen.findByText(
      'The platform limit for today was reached. It resumes at Jun 2, 2036, 3:00 AM GMT+3. You can cancel this post until then.',
    ),
  ).toBeInTheDocument()
})

it('says a quota-parked delivery waits for the owner when it will not resume by itself', async () => {
  renderRow({ state: 'parked', parked_reason: 'quota_exceeded', resumes_at: null })
  expect(
    await screen.findByText(
      'The platform limit for today was reached. It waits for you: it will not continue on its own.',
    ),
  ).toBeInTheDocument()
  expect(screen.queryByText(/It resumes at/)).toBeNull()
})
