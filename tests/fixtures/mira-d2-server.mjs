import { createServer } from 'node:http';
import { createServer as createSecureServer } from 'node:https';
import { readFileSync } from 'node:fs';
import { createHash, randomUUID } from 'node:crypto';
import { PNG } from 'pngjs';
import recordedToday from './mira-recorded-today.json' with { type: 'json' };

const port = Number(process.env.MIRA_D2_FIXTURE_PORT ?? 18796);
const tls = process.env.MIRA_D2_FIXTURE_TLS_DIR;
let origin = process.env.MIRA_E2E_D2_ENDPOINT;
const jobs = new Map();
const pairedStarts = new Map();
let e5;
let history;
const heldHistoryDownloads = new Map();
const historyClip = readFileSync(new URL('./mira-history-reel.mp4', import.meta.url));
const preview = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAADYAAABgCAIAAADZ8BZgAAAAw0lEQVR4nO3OsQ0CQQxE0SuFniiBAIkS6I0WaIeUhBS4tX1aa/WkH8+87XS7Nm+bLkBERETsFSJilxARu4SI2CXEJsTX8/6t+cQfuEJokLgTVwKNEAO+jHKYGPaFlWPEpC+mXItY4gsoFyIW+kaViIiIiIgxYq1y/+lyxCrl0OOKxLxy9C5CzCgDX0FiTBk7ihOHoJmLLPEvND9eQzw6RMQuISJ+elzOR4eIiIiIiIiIiIiIiIiIiIiIiIiIiIiIOJn4BkTalCNcrb77AAAAAElFTkSuQmCC', 'base64');

const preparedPictures = [0, 1, 2].map(rotation => {
  const image = PNG.sync.read(preview);
  for (let pixel = 0; pixel < image.data.length; pixel += 4) {
    const [red, green, blue] = image.data.subarray(pixel, pixel + 3);
    const channels = [red, green, blue];
    for (let index = 0; index < 3; index++) image.data[pixel + index] = channels[(index + rotation) % 3];
  }
  return PNG.sync.write(image);
});

function output(input, card) {
  const language = input.profile.language;
  const { location, filmingMinutes } = input.constraints;
  const title = ['A quiet breakfast', 'A table by the window', 'A short walk'][card - 1];
  const pick = input.operation === 'pickIdea';
  const checklist = pick ? input.dealChecklist : undefined;
  const recorded = input.request === 'Demo D2 pictures' && card === 1;
  const script = recorded ? { ...recordedToday.script, id: randomUUID(), language } : {
    id: randomUUID(), hook: 'Here’s how I start the day.',
    spoken: 'Here’s how I start the day.\nHere is one thing I do every morning.',
    caption: 'My morning routine.', durationSeconds: 15, language,
  };
  const words = ["Here's how I start the day.", 'Here is one thing I do every morning.', ''];
  const shots = recorded ? recordedToday.storyboard.shots.map(shot => ({ ...shot, id: randomUUID() }))
    : ['Set the bowl down', 'Add the fruit', 'Show the bowl'].map((action, index) => ({
    id: randomUUID(), purpose: action, editedSeconds: 5, recordingSeconds: 7, location,
    props: 'Bowl and fruit', placement: 'Put the phone on the table.', distance: 'One arm away',
    framing: 'Hands and bowl', frameType: 'closeUp', action, words: words[index], voiceover: false,
    onScreenText: '', simplerAlternative: 'Keep the phone still.',
  }));
  const mappings = checklist?.items.map(item => ({
    requirementID: item.id, shotIDs: [shots[2].id], scriptExcerpt: '',
  })) ?? [];
  if (checklist) {
    shots[2].onScreenText = checklist.items.filter(item => item.kind === 'onScreenText')
      .map(item => item.requiredText ?? '').filter(Boolean).join(' ');
  }
  return {
    ideas: [{ id: randomUUID(), title, hook: script.hook, visual: shots[0].action,
      fit: 'You can film alone.', filmingMinutes: Math.min(10, filmingMinutes), setup: 'Use the table.' }],
    script, storyboard: {
      id: randomUUID(), sourceScriptID: script.id, requirementsRevision: checklist?.revision ?? 0, shots, mappings,
    },
    conflicts: [],
    ...(pick ? { reason: 'You can film this in one place with things you already have.' } : {}),
  };
}

const json = (response, value, code = 200) => {
  response.writeHead(code, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
  response.end(JSON.stringify(value));
};

const e5Snapshots = [
  { followers: 1200, reach7d: 700 },
  { followers: 1212, reach7d: 690, saves7d: 15, topPosts: [
    { caption: 'A mango bowl in one minute', saves: 11, likes: 38 },
    { caption: 'My walk before breakfast', saves: 4, comments: 0 },
  ] },
];

const tf1PostTypes = [
  { caption: 'A mango bowl in one minute', postType: 'reel', saves: 11, likes: 38 },
  { caption: 'Four stretches for the morning', postType: 'carousel', saves: 9, likes: 21 },
  { caption: 'Coffee after the walk', postType: 'photo', saves: 7, likes: 12 },
  { caption: 'My walk before breakfast', saves: 4, comments: 0 },
];

function dailyNote(body, response) {
  if (body.action === 'start') {
    e5.starts.push(body.id);
    if (!e5.job) {
      const type = e5.action;
      const target = type === 'continueReel' ? body.input.openReels[0] : body.input.openDeals[0];
      if (['continueReel', 'openDeal'].includes(type) && !target) return json(response, {}, 400);
      const buttonText = { makeIdea: 'Make an idea', continueReel: 'Continue this Reel', openDeal: 'Open this deal', none: '' }[type];
      const noticed = body.input.snapshots.length ? 'You have 1,212 followers.' : 'Here is what matters today.';
      e5.job = { id: e5.seedRevision === undefined ? body.id : randomUUID().toUpperCase(),
        inputRevision: e5.seedRevision ?? body.inputRevision, input: body.input,
        output: { dailyNote: { noticed, action: { type, ...(buttonText && target && type !== 'makeIdea' ? { id: target.id } : {}) }, buttonText } } };
      e5.calls += 1;
    }
    return json(response, { job: { ...e5.job, state: 'working', output: undefined } });
  }
  e5.statuses.push(body.id);
  const state = e5.fail ? 'failed' : 'succeeded';
  return json(response, { job: { ...e5.job, state, output: e5.fail ? undefined : e5.job.output } });
}

function finishHistory() {
  history.state.stage = 'complete';
  history.state.processed = history.state.total;
  history.state.commentsMissing = history.missingComments;
  history.state.points = [
    { text: 'Show the full exercise in the first shot.', example: 'My first sled push', exampleURL: 'https://www.instagram.com/reel/E6SledPush/' },
    { text: 'Share one small step people can try today.', example: 'A stronger warm-up', exampleURL: 'https://www.instagram.com/reel/E6WarmUp/' },
    { text: 'Keep the opening sentence short.', example: 'Three rounds at the gym', exampleURL: 'https://www.instagram.com/reel/E6ThreeRounds/' },
  ];
  history.state.revision = 1;
  history.providerBatches += 1;
  if (!history.missingComments) history.commentReads += 1;
}

function historyControl(body, response) {
  if (body.begin) {
    for (const pending of heldHistoryDownloads.keys()) pending.destroy();
    history = {
      state: {
        available: true, connectionVersion: '2026-11-30T00:00:00Z', decision: 'pending', stage: null, processed: 0, total: 0,
        commentsMissing: false, points: [], revision: 0, candidates: [], poolPending: false, issue: null,
      },
      missingComments: body.missingComments === true,
      suggestPool: body.suggestPool === true,
      declineUnavailable: body.declineUnavailable === true,
      requests: [],
      runStarts: 0,
      providerBatches: 0,
      commentReads: 0,
      watch: body.watch ? {
        runID: randomUUID(),
        total: body.watch.total,
        failIndex: body.watch.failIndex,
        retryIndex: body.watch.retryIndex,
        holdIndex: body.watch.holdIndex,
        released: false,
        next: [],
        downloads: [],
        interrupted: [],
        inFlight: 0,
        maxInFlight: 0,
        submissions: [],
      } : null,
    };
  }
  if (!history) return json(response, {}, 404);
  if (body.restoreDecline) history.declineUnavailable = false;
  if (body.concurrentEdit) {
    history.state.points[0].text = 'Show how to set up the sled.';
    history.state.revision += 1;
  }
  if (body.suggest) {
    if (!history.suggestPool || history.state.stage !== 'insights') return json(response, {}, 409);
    Object.assign(history.state, {
      stage: 'niche', processed: history.state.total, candidates: ['fixture_stride_training', 'fixture_sled_club'],
      poolPending: true,
    });
  }
  if (body.finish) {
    if (!['insights', 'niche'].includes(history.state.stage) || history.state.poolPending) return json(response, {}, 409);
    finishHistory();
  }
  if (body.release) {
    if (!history.watch) return json(response, {}, 409);
    history.watch.released = true;
    for (const finish of heldHistoryDownloads.values()) finish();
  }
  return json(response, history);
}

function jpegSize(bytes) {
  if (bytes.length < 4 || bytes.readUInt16BE(0) !== 0xffd8
    || bytes.readUInt16BE(bytes.length - 2) !== 0xffd9) return null;
  for (let cursor = 2; cursor + 4 <= bytes.length;) {
    const marker = bytes.readUInt16BE(cursor);
    const length = bytes.readUInt16BE(cursor + 2);
    if (length < 2 || cursor + 2 + length > bytes.length) return null;
    if (marker >= 0xffc0 && marker <= 0xffc3 && length >= 8) {
      return { width: bytes.readUInt16BE(cursor + 7), height: bytes.readUInt16BE(cursor + 5) };
    }
    cursor += 2 + length;
  }
  return null;
}

function historySubmission(body, response) {
  const { state, watch } = history;
  if (!watch || state.stage !== 'watch' || body.runID?.toLowerCase() !== watch.runID
    || body.index !== state.watchProcessed) return json(response, {}, 409);
  const fields = Object.keys(body).sort();
  const shapeValid = fields.every(key => ['action', 'creatorID', 'runID', 'index', 'frames', 'transcript'].includes(key))
    && (!('transcript' in body) || typeof body.transcript === 'string');
  const frames = Array.isArray(body.frames) ? body.frames : [];
  const distinct = new Set();
  const validFrames = frames.filter(encoded => {
    if (typeof encoded !== 'string' || encoded.length > 200_000) return false;
    const bytes = Buffer.from(encoded, 'base64');
    const size = jpegSize(bytes);
    if (bytes.toString('base64') !== encoded || !size
      || size.width < 1 || size.height < 1 || Math.max(size.width, size.height) > 480) return false;
    distinct.add(createHash('sha256').update(bytes).digest('hex'));
    return true;
  }).length;
  watch.submissions.push({
    index: body.index, frameCount: frames.length, validFrames, distinctFrames: distinct.size,
    hasTranscript: 'transcript' in body, shapeValid,
  });
  if (!shapeValid || !Array.isArray(body.frames) || frames.length > 6 || validFrames !== frames.length) {
    return json(response, { error: 'invalid_watch_submission' }, 400);
  }
  state.watchProcessed += 1;
  if (state.watchProcessed === state.watchTotal) finishHistory();
  return json(response, {});
}

function historyDownload(response, runID, position) {
  const watch = history?.watch;
  const index = Number(position);
  if (!watch || watch.runID !== runID || !Number.isInteger(index)
    || index !== history.state.watchProcessed || history.state.stage !== 'watch') return json(response, {}, 404);
  watch.downloads.push(index);
  if (watch.failIndex === index) return json(response, {}, 404);
  if (watch.retryIndex === index && watch.downloads.filter(item => item === index).length === 1) {
    return json(response, {}, 503);
  }
  watch.inFlight += 1;
  watch.maxInFlight = Math.max(watch.maxInFlight, watch.inFlight);
  response.once('close', () => {
    watch.inFlight -= 1;
    heldHistoryDownloads.delete(response);
    if (!response.writableFinished) watch.interrupted.push(index);
  });
  response.writeHead(200, {
    'Content-Type': 'video/mp4',
    'Content-Length': historyClip.length,
    'Cache-Control': 'no-store',
  });
  if (watch.holdIndex === index && !watch.released) {
    let sent = 512;
    const drip = setInterval(() => {
      response.write(historyClip.subarray(sent, sent + 1));
      sent += 1;
    }, 2_000);
    response.once('close', () => clearInterval(drip));
    heldHistoryDownloads.set(response, () => {
      clearInterval(drip);
      response.end(historyClip.subarray(sent));
    });
    return response.write(historyClip.subarray(0, sent));
  }
  return response.end(historyClip);
}

function historyRequest(body, response) {
  if (!history) return json(response, {}, 404);
  if (body.action === 'submitReel') return historySubmission(body, response);
  history.requests.push(body);
  const { state, watch } = history;
  if (['allow', 'decline', 'change', 'approvePool'].includes(body.action)
    && body.connectionVersion !== state.connectionVersion) return json(response, {}, 409);
  if (body.action === 'decline' && history.declineUnavailable) return json(response, {}, 503);
  if (body.action === 'allow' && state.decision !== 'allowed') {
    if (body.consentVersion !== 2) return json(response, { error: 'invalid_consent_version' }, 409);
    Object.assign(state, { decision: 'allowed', stage: 'insights', processed: 40, total: 212 });
    if (watch) Object.assign(state, { stage: 'watch', watchProcessed: 0, watchTotal: watch.total });
    history.runStarts += 1;
  } else if (body.action === 'nextReel') {
    if (!watch || state.stage !== 'watch') return json(response, { item: null });
    const index = state.watchProcessed;
    watch.next.push(index);
    return json(response, { item: {
      runID: watch.runID, index, mediaURL: `${origin}/history-media/${watch.runID}/${index}`, frameLimit: 6,
    } });
  } else if (body.action === 'decline' && state.decision === 'pending') {
    state.decision = 'declined';
  } else if (body.action === 'approvePool' && state.poolPending) {
    if (JSON.stringify(body.handles) !== JSON.stringify(state.candidates)) return json(response, {}, 409);
    state.poolPending = false;
  } else if (body.action === 'change') {
    const point = state.points[body.index];
    if (!point || state.revision !== body.revision || typeof body.text !== 'string' || !body.text.trim()) {
      return json(response, { error: 'invalid_change' }, 409);
    }
    point.text = body.text.trim();
    state.revision += 1;
  } else if (!['status', 'allow', 'decline'].includes(body.action)) {
    return json(response, { error: 'invalid_history_action' }, 400);
  }
  return json(response, state);
}

async function handle(request, response) {
  const path = new URL(request.url, 'http://fixture.invalid').pathname;
  const parts = path.split('/');
  if (request.method === 'GET' && parts.at(-1) === 'health') return json(response, { ready: true });
  if (request.method === 'GET' && parts.at(-3) === 'history-media') {
    return historyDownload(response, parts.at(-2), parts.at(-1));
  }
  if (request.method === 'GET' && parts.at(-3) === 'image') {
    const job = jobs.get(parts.at(-2));
    if (!job) return json(response, {}, 404);
    if (parts.at(-1) === 'expired') {
      job.expiredGets += 1;
      return json(response, {}, 403);
    }
    job.freshGets += 1;
    response.writeHead(200, { 'Content-Type': 'image/png', 'Cache-Control': 'no-store' });
    const shot = Number(new URL(request.url, origin).searchParams.get('shot'));
    return response.end(preparedPictures[shot - 1] ?? preview);
  }

  if (request.method !== 'POST') return json(response, {}, 405);
  let raw = '';
  for await (const part of request) raw += part;
  const body = JSON.parse(raw);
  if (path === '/control') {
    if (body.scenario === 'TF2') return json(response, pairedStarts.get(body.request) ?? []);
    if (body.scenario === 'E6') return historyControl(body, response);
    if (body.scenario === 'E5') {
      if (body.begin) e5 = { action: body.action, insights: body.insights, fail: body.fail, seedRevision: body.seedRevision,
        calls: 0, starts: [], statuses: [], picks: [] };
      return json(response, e5 ?? {}, e5 ? 200 : 404);
    }
    if (body.begin) {
      for (const [id, entry] of jobs) {
        if (entry.job.input.request === body.scenario) jobs.delete(id);
      }
    }
    const matching = [...jobs.values()].filter(entry => entry.job.input.request === body.scenario);
    for (const entry of matching) {
      if (body.card && entry.card !== body.card) continue;
      if (body.step) entry.step = body.step;
      if (body.finish) entry.finished = true;
      if (body.previews) entry.previews = body.previews;
      if (body.previews === 'prepared') entry.output.storyboard.shots[1].onScreenText = 'Add the fruit slowly.';
    }
    return json(response, matching.map(entry => {
      const { card, starts, prematureOptIns, optedIn, expiredGets, freshGets, refreshes } = entry;
      return { card, starts, prematureOptIns, optedIn, expiredGets, freshGets, refreshes,
        dealChecklist: entry.job.input.dealChecklist };
    }));
  }
  const pairedFixture = request.headers['x-mco-device-token'] === 'tf2-fixture';
  if (pairedFixture && path.endsWith('/functions/v1/instagram-insights')) {
    return json(response, { state: 'ready', source: 'api', username: 'tf2_fixture',
      metrics: [{ id: 'followers', label: 'Followers', value: '1,212' }] });
  }
  if (path.endsWith('/functions/v1/mira-history')) {
    return pairedFixture ? json(response, {}, 404) : historyRequest(body, response);
  }
  if (path.endsWith('/functions/v1/instagram-insights') && e5) {
    if (e5.insights === 'missing') return json(response, { state: 'no_data' });
    if (e5.insights === 'legacy') {
      return json(response, { state: 'ready', source: 'api', metrics: [
        { id: 'followers', label: 'Followers', value: '1,212', delta: '+12 this week' },
      ] });
    }
    if (e5.insights === 'post-types') {
      return json(response, { state: 'ready', source: 'api', snapshots: [
        e5Snapshots[0], { ...e5Snapshots[1], topPosts: tf1PostTypes },
      ] });
    }
    return json(response, { state: 'ready', source: 'api', snapshots: e5Snapshots });
  }
  if (!path.endsWith('/functions/v1/mira-generation')) return json(response, {}, 404);
  if (e5 && (body.input?.operation === 'dailyNote' || body.id === e5.job?.id)) return dailyNote(body, response);
  if (body.action === 'start') {
    if (pairedFixture) {
      const starts = pairedStarts.get(body.input.request) ?? [];
      starts.push(body.input);
      pairedStarts.set(body.input.request, starts);
    }
    const e5Pick = e5 && ['Make one like this', 'Give me a Reel idea for today.'].includes(body.input.request);
    const pairedPick = pairedFixture && body.input.operation === 'pickIdea';
    const pick = body.input.operation === 'pickIdea' && (body.input.request === 'Demo E2 pick' || e5Pick || pairedPick);
    if (body.pictures !== undefined || (!pick && body.input.operation !== 'todayIdea')) return json(response, {}, 400);
    const card = pick
      ? ['A quiet breakfast', 'A table by the window', 'A short walk'].findIndex(title => !body.input.avoid.includes(title)) + 1
      : body.input.angle.startsWith('A short') ? 1 : body.input.angle.startsWith('A food') ? 2 : 3;
    if (!card) return json(response, {}, 400);
    const id = body.id.toLowerCase();
    if (!jobs.has(id)) {
      jobs.set(id, {
        card, job: { id: body.id, inputRevision: body.inputRevision, input: body.input },
        output: output(body.input, card), finished: Boolean(e5Pick || pairedPick), starts: 0, optedIn: 0, prematureOptIns: 0,
        expiredGets: 0, freshGets: 0, refreshes: 0,
      });
    }
    if (pick && e5Pick) e5.picks.push(body.input);
    jobs.get(id).starts += 1;
    if (body.input.request === 'Demo D2 transport' && card === 1 && jobs.get(id).starts === 1) {
      response.writeHead(200, { 'Content-Type': 'application/json', 'Content-Length': '1000' });
      response.write('{"job":', () => response.destroy());
      return;
    }
  }
  const id = body.id.toLowerCase();
  const entry = jobs.get(id);
  if (!entry) return json(response, { error: 'not_found' }, 404);
  const state = body.action === 'cancel' ? 'cancelled' : entry.finished ? 'succeeded' : 'working';
  const job = { ...entry.job, phase: state === 'working' ? 'running' : state, state };
  if (entry.step && entry.job.input.request !== 'Demo D2 legacy') job.step = entry.step;
  if (state === 'succeeded') {
    job.output = entry.output;
    if (entry.previews === 'prepared') {
      job.pictures = entry.output.storyboard.shots.map((shot, index) => ({
        shotID: shot.id, status: 'ready', url: `${origin}/image/${id}/fresh?shot=${index + 1}`,
      }));
    }
  }
  if (body.action === 'status' && body.pictures === true) {
    entry.optedIn += 1;
    if (!entry.finished) entry.prematureOptIns += 1;
    if (entry.finished && entry.job.input.operation === 'pickIdea') {
      job.pictures = entry.output.storyboard.shots.map(shot => ({
        shotID: shot.id, status: 'ready', url: `${origin}/image/${id}/fresh`,
      }));
    } else if (entry.previews === 'pending' || entry.previews === 'ready') {
      const [first, second] = entry.output.storyboard.shots;
      const variant = entry.expiredGets ? 'fresh' : 'expired';
      if (entry.previews === 'ready' && variant === 'fresh') entry.refreshes += 1;
      job.pictures = [
        entry.previews === 'pending' ? { shotID: first.id, status: 'pending' }
          : { shotID: first.id, status: 'ready', url: `${origin}/image/${id}/${variant}` },
        { shotID: second.id, status: entry.previews === 'pending' ? 'pending' : 'failed' },
      ];
    }
  }
  return json(response, { job });
}

const receive = (request, response) => {
  handle(request, response).catch(() => json(response, { error: 'invalid_fixture_request' }, 400));
};
const server = tls ? createSecureServer({
  key: readFileSync(`${tls}/server.key`),
  cert: readFileSync(`${tls}/server.pem`),
}, receive) : createServer(receive);
server.listen(port, '127.0.0.1', () => {
  origin ??= `${tls ? 'https' : 'http'}://127.0.0.1:${server.address().port}`;
  console.log(server.address().port);
});
