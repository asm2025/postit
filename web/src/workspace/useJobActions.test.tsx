import { screen } from '@testing-library/react'
import { delegatedWorkspaceFixture, ownWorkspaceFixture, type Workspace } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { useCanActOnJob } from './useJobActions'

const OWNER = '0000000a-0000-7000-8000-00000000000a'
const IN_LIMIT = '11111111-1111-7111-8111-111111111111'

function Probe() {
  const can = useCanActOnJob()
  return <p data-testid="can">{String(can)}</p>
}

async function read(workspace: Workspace | null) {
  renderApp(<Probe />, workspace ? { actAs: OWNER, workspaces: [ownWorkspaceFixture(), workspace] } : {})
  return (await screen.findByTestId('can')).textContent
}

it('own workspace: can act on a job', async () => {
  expect(await read(null)).toBe('true')
})

it('a publish delegate over all accounts: can act on a job', async () => {
  expect(await read(delegatedWorkspaceFixture(OWNER, { level: 'publish', all_accounts: true }))).toBe('true')
})

it('a publish delegate limited to some accounts: cannot act on a whole job', async () => {
  expect(
    await read(delegatedWorkspaceFixture(OWNER, { level: 'publish', all_accounts: false, account_ids: [IN_LIMIT] })),
  ).toBe('false')
})

it('an edit delegate: cannot act on a job', async () => {
  expect(await read(delegatedWorkspaceFixture(OWNER, { level: 'edit' }))).toBe('false')
})
