import { http, HttpResponse } from 'msw'
import { setupServer } from 'msw/node'
import { API, ownWorkspaceFixture } from './fixtures'

// Every page renders inside the workspace provider, which lists the user's workspaces first. A
// test that needs more of them registers its own handler (`server.use`), which wins over this one.
export const server = setupServer(
  http.get(`${API}/api/v1/me/workspaces`, () => HttpResponse.json([ownWorkspaceFixture()])),
  // The home page lists what is queued next; a test that cares registers its own.
  http.get(`${API}/api/v1/publish-jobs`, () => HttpResponse.json({ data: [], page: 1, page_size: 3, total: 0 })),
  // Shell and the profile ask whether the server has AI; a test about AI answers with its own preset list.
  http.get(`${API}/api/v1/ai/presets`, () => HttpResponse.json({ code: 'not_found' }, { status: 404 })),
  // The bell in the shell polls these; a test that cares registers its own.
  http.get(`${API}/api/v1/notifications/unread-count`, () => HttpResponse.json({ count: 0 })),
  http.get(`${API}/api/v1/notifications`, () => HttpResponse.json({ data: [], page: 1, page_size: 10, total: 0 })),
)
