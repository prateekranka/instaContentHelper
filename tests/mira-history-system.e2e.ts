import { expect, test } from 'e2e';
import { createHash, randomUUID } from 'node:crypto';
import { spawn } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { createInterface } from 'node:readline';

type HistoryRequest = (action: string, fields?: Record<string, unknown>) => Promise<{ status: number; body: any }>;
type HistoryDatabase = (path: string, method?: string, body?: object) => Promise<any>;
type HistoryFixture = {
  call: HistoryRequest; rest: HistoryDatabase; observations: () => Promise<any>; creatorID: string; member: string;
};
async function withHistory(graphToken: string, run: (fixture: HistoryFixture) => Promise<void>) {
  const port = process.env.MIRA_HISTORY_E2E_REST_PORT;
  const role = process.env.MIRA_HISTORY_E2E_ROLE;
  test.skip(!port, 'Set the isolated PostgREST port and local service role for history system checks.');
  if (!/^\d{1,5}$/.test(port!) || !role) throw Error('Incomplete local history database setup');
  const headers = { authorization: 'Bearer ' + role, 'content-type': 'application/json' };
  async function rest(path: string, method = 'GET', body?: object) {
    const response = await fetch('http://127.0.0.1:' + port + '/' + path, {
      method, headers, body: body === undefined ? undefined : JSON.stringify(body),
    });
    if (!response.ok) throw Error('Local PostgREST ' + path.split('?')[0] + ' ' + response.status);
    const value = await response.text();
    return value ? JSON.parse(value) : null;
  }
  expect(await rest('mira_history_settings?select=watch_limit,frame_limit,summary_limit'))
    .toEqual([{ watch_limit: 1, frame_limit: 2, summary_limit: 1 }]);
  const workspace = randomUUID();
  const creatorID = randomUUID();
  const member = randomUUID();
  const deviceToken = randomUUID();
  await rest('workspaces', 'POST', { id: workspace, name: 'History system fixture' });
  const server = spawn('deno', [
    'run', '--node-modules-dir=none', '--allow-net=127.0.0.1', '--allow-read=tests/fixtures/mira-history-reel.mp4',
    '--allow-env', 'tests/fixtures/mira-history-system.ts',
  ], { stdio: ['ignore', 'pipe', 'pipe'], env: {
    PATH: process.env.PATH, HOME: process.env.HOME, DENO_DIR: process.env.DENO_DIR,
    MIRA_HISTORY_E2E_REST_PORT: port, MIRA_HISTORY_E2E_ROLE: role,
  } });
  try {
    const base = await new Promise<string>((resolve, reject) => {
      const timeout = setTimeout(() => reject(Error('History fixture startup timed out')), 25_000);
      createInterface({ input: server.stdout! }).on('line', line => {
        const match = /^HISTORY_PORT=(\d+)$/.exec(line);
        if (match) { clearTimeout(timeout); resolve('http://127.0.0.1:' + match[1]); }
      });
      server.stderr?.resume();
      server.once('error', error => { clearTimeout(timeout); reject(error); });
      server.once('exit', code => { clearTimeout(timeout); reject(Error('History fixture exited ' + code)); });
    });
    async function call(action: string, fields: Record<string, unknown> = {}) {
      const response = await fetch(base + '/functions/v1/mira-history', {
        method: 'POST', headers: { 'content-type': 'application/json', 'x-mco-device-token': deviceToken,
          ...(action === 'tick' ? { authorization: 'Bearer local-history-scheduled-tick-fixture' } : {}) },
        body: JSON.stringify({ action, ...(action === 'tick' ? {} : { creatorID }), ...fields }),
      });
      return { status: response.status, body: await response.json() };
    }
    const observations = async () => await (await fetch(base + '/observations')).json();
    await rest('creators', 'POST', { id: creatorID, workspace_id: workspace, display_name: 'Fixture creator' });
    await rest('members', 'POST', { id: member, workspace_id: workspace, display_name: 'Fixture member', role: 'creator' });
    await rest('device_installations', 'POST', { workspace_id: workspace, member_id: member,
      token_hash: createHash('sha256').update(deviceToken).digest('hex') });
    await rest('creator_instagram_connections', 'POST', {
      workspace_id: workspace, creator_id: creatorID, ig_user_id: '777', account_type: 'business', access_token: graphToken,
    });

    await run({ call, rest, observations, creatorID, member });
  } finally {
    server.kill('SIGTERM');
    await rest('workspaces?id=eq.' + workspace, 'DELETE');
  }
}

const scenarios = [
  { title: 'history ranks mature Reels, finishes without comment permission and charges once on replay', comments: false },
  { title: 'history reads only comment text, preserves a saved correction and rejects stale edits', comments: true },
];
for (const scenario of scenarios) test(scenario.title, { tags: ['@history'] }, async () => {
  await withHistory(scenario.comments ? 'fixture-graph-comments' : 'fixture-graph', async ({ call, rest, observations, creatorID, member }) => {
    const first = await call('status');
    expect(first).toMatchObject({ status: 200, body: { available: true, decision: 'pending' } });
    const scope = { connectionVersion: first.body.connectionVersion };
    expect(typeof scope.connectionVersion).toBe('string');
    expect((await call('decline', scope)).body.decision).toBe('declined');
    expect((await call('tick')).status).toBe(202);
    expect(await observations()).toEqual({ graphReads: [], ranges: [], providerInputs: [], providerFrameCounts: [] });
    expect((await call('allow', { connectionVersion: '2000-01-01T00:00:00Z', consentVersion: 2 })).status).toBe(409);
    expect((await observations()).graphReads).toEqual([]);
    expect((await call('allow', { ...scope, consentVersion: 2 })).status).toBe(200);
    await expect.poll(async () => (await call('status')).body).toMatchObject({
      stage: 'watch', commentsMissing: !scenario.comments, processed: 4, watchProcessed: 0, watchTotal: 1,
    });
    let next = (await call('nextReel')).body.item;
    if (!scenario.comments) {
      const previousTicket = next.runID;
      expect((await call('pause')).status).toBe(200);
      expect((await call('allow', { ...scope, consentVersion: 2 })).status).toBe(200);
      next = (await call('nextReel')).body.item;
      expect(next.runID).not.toBe(previousTicket);
      expect((await call('submitReel', { runID: previousTicket, index: 0, frames: [] })).status).toBe(409);
      await rest('members?id=eq.' + member, 'PATCH', { role: 'scout' });
      expect((await call('nextReel')).status).toBe(403);
      expect((await observations()).providerInputs).toEqual([]);
      await rest('members?id=eq.' + member, 'PATCH', { role: 'creator' });
    }
    expect(next).toMatchObject({ index: 0, mediaURL: 'https://fixture.cdninstagram.com/101', frameLimit: 2 });
    const frame = (await readFile(new URL('./fixtures/mira-history-frame.jpg', import.meta.url))).toString('base64');
    const selection = { runID: next.runID, index: next.index, frames: [frame], transcript: 'A spoken exercise cue.' };
    expect((await call('submitReel', { ...selection, frames: [frame, frame, frame] })).status).toBe(409);
    expect((await call('submitReel', { ...selection, audio: 'unaccepted' })).status).toBe(400);
    expect((await observations()).providerInputs).toHaveLength(0);
    const [pending] = await rest('mira_history_jobs?creator_id=eq.' + creatorID + '&select=id');
    const comments = await rest('mira_history_posts?job_id=eq.' + pending.id + '&post_id=eq.101&select=comments');
    expect(comments).toEqual([{ comments: scenario.comments ? ['Clear instructions.'] : [] }]);
    expect((await call('submitReel', selection)).status).toBe(200);
    expect((await call('submitReel', selection)).status).toBe(200);
    expect((await call('tick')).status).toBe(202);
    await expect.poll(async () => (await call('status')).body.stage).toBe('complete');
    const finished = (await call('status')).body;
    expect(finished).toMatchObject({ watchProcessed: 1, watchTotal: 1, commentsMissing: !scenario.comments, revision: 1 });
    expect(finished.points).toHaveLength(3);
    expect(finished.points[0]).toEqual({ text: 'Show the movement first.', example: 'Short exercise demo',
      exampleURL: 'https://www.instagram.com/reel/101/' });
    if (scenario.comments) {
      const revised = { ...scope, revision: finished.revision, index: 0, text: 'Start with a close-up.' };
      expect((await call('change', revised)).body.revision).toBe(2);
      expect((await call('change', { ...revised, text: 'An older correction' })).status).toBe(409);
      expect((await call('status')).body.points[0]).toEqual({ ...finished.points[0], text: revised.text });
    }
    const [job] = await rest('mira_history_jobs?creator_id=eq.' + creatorID + '&select=id,watch_count,summary_count');
    expect(job).toMatchObject({ watch_count: 1, summary_count: 1 });
    expect(await rest('mira_history_notes?job_id=eq.' + job.id + '&select=reel_key,note,source')).toEqual([{
      reel_key: 'own:101', source: 'own', note: { hook: 'One movement', pace: 'Steady', topic: 'Exercise',
        onScreenText: '', takeaway: 'Start with a demonstration.' },
    }]);
    const seen = await observations();
    expect(seen.providerInputs).toHaveLength(2);
    expect(seen.providerFrameCounts).toEqual([1, 0]);
    expect(seen.providerInputs[0]).toMatchObject({ caption: 'Short exercise demo', durationSeconds: 10,
      comments: scenario.comments ? ['Clear instructions.'] : [], source: 'own', transcript: 'A spoken exercise cue.' });
    expect(seen.providerInputs[1].own.map((post: { caption: string }) => post.caption).sort())
      .toEqual(['Long exercise demo', 'No duration available', 'Short exercise demo']);
    expect([...new Set(seen.ranges.map((range: { id: string }) => range.id))].sort()).toEqual(['101', '102', '104']);
    expect(seen.graphReads.filter((edge: string) => edge === 'comments')).toHaveLength(scenario.comments ? 4 : 1);
  });
});

test('history watches patterns from the exact approved niche list and uses an own post as the example', {
  tags: ['@history'],
}, async () => {
  await withHistory('fixture-graph-niche', async ({ call, rest, observations, creatorID }) => {
    const scope = { connectionVersion: (await call('status')).body.connectionVersion };
    expect((await call('allow', { ...scope, consentVersion: 2, niche: '@fixture_run @fixture_stride' })).status).toBe(200);
    const offered = (await call('status')).body;
    expect(offered).toMatchObject({ stage: 'niche', candidates: ['fixture_run', 'fixture_stride'], poolPending: true });
    expect((await call('approvePool', { ...scope, handles: ['fixture_run'] })).status).toBe(409);
    expect((await observations()).graphReads.some((edge: string) => edge.includes('business_discovery'))).toBe(false);
    expect((await call('approvePool', { ...scope, handles: offered.candidates })).status).toBe(200);
    const next = (await call('nextReel')).body.item;
    expect(next).toMatchObject({ index: 0, mediaURL: 'https://fixture.cdninstagram.com/fixture_stride', frameLimit: 2 });
    const [job] = await rest('mira_history_jobs?creator_id=eq.' + creatorID + '&select=id,work');
    expect(JSON.stringify(job.work)).not.toContain('cdninstagram');
    expect((await call('submitReel', { runID: next.runID, index: 0, frames: [], transcript: 'Synthetic phone transcript.' })).status).toBe(200);
    expect((await call('tick')).status).toBe(202);
    const finished = (await call('status')).body;
    expect(finished.stage).toBe('complete');
    expect(finished.points[0]).toMatchObject({ example: 'My training photo', exampleURL: 'https://www.instagram.com/p/105/' });
    const seen = await observations();
    expect(seen.providerInputs).toHaveLength(2);
    expect(seen.providerInputs[0]).toEqual({ source: 'niche', numbers: { views: 4000, likes: 30, comments: 4 },
      transcript: 'Synthetic phone transcript.' });
    expect(seen.providerInputs[1].niche).toHaveLength(1);
    const stored = await rest('mira_history_notes?job_id=eq.' + job.id + '&select=note,source');
    expect(stored).toHaveLength(1);
    expect(stored[0]).toMatchObject({ source: 'niche', note: { topic: 'Exercise' } });
    expect(JSON.stringify(stored)).not.toMatch(/fixture_stride|cdninstagram|Synthetic phone transcript/);
  });
});
