import { handleHistory } from '../../supabase/functions/mira-history/index.ts';

const db = 'http://127.0.0.1:' + Deno.env.get('MIRA_HISTORY_E2E_REST_PORT');
const serviceRole = Deno.env.get('MIRA_HISTORY_E2E_ROLE')!;
const tickToken = 'local-history-scheduled-tick-fixture';
const env = {
  get: (name: string) => ({
    SUPABASE_URL: db, SUPABASE_SERVICE_ROLE_KEY: serviceRole,
    OPENAI_API_KEY: 'local-provider-fixture', MIRA_HISTORY_OPENAI_MODEL: 'fixture-model',
    MIRA_HISTORY_TICK_TOKEN: tickToken,
  } as Record<string, string>)[name],
};
const clip = await Deno.readFile(new URL('./mira-history-reel.mp4', import.meta.url));
const movieHeader = new TextDecoder('latin1').decode(clip).indexOf('mvhd');
const mediaStart = new TextDecoder('latin1').decode(clip).indexOf('mdat') + 4;
if (movieHeader < 0 || mediaStart < 4) throw Error('Invalid fixture movie');
const graphReads: string[] = [];
const ranges: { id: string; start: number; end: number }[] = [];
const providerInputs: unknown[] = [];
const providerFrameCounts: number[] = [];
const captions: Record<string, string> = {
  '101': 'Short exercise demo', '102': 'Long exercise demo', '103': 'Posted today', '104': 'No duration available',
};
const discoveryDay = (days: number) => new Date(Date.now() - days * 86400_000).toISOString().slice(0, 10) + 'T12:00:00Z';
const nativeFetch = globalThis.fetch;
globalThis.fetch = async (input, init) => {
  const request = new Request(input, init);
  const url = new URL(request.url);
  if (url.origin === db && url.pathname.startsWith('/rest/v1/')) {
    url.pathname = url.pathname.slice('/rest/v1'.length);
    return await nativeFetch(new Request(url, request));
  }
  if (url.hostname === 'graph.facebook.com') {
    const [, , id, edge] = url.pathname.split('/');
    graphReads.push(edge ?? url.searchParams.get('fields') ?? '');
    const fields = url.searchParams.get('fields') ?? '';
    const handle = /^business_discovery\.username\((fixture_stride|fixture_run)\)/.exec(fields)?.[1];
    if (handle) {
      return Response.json({ business_discovery: { followers_count: 100, media: { data: [
        { media_product_type: 'REELS', timestamp: discoveryDay(2), like_count: 30, comments_count: 4,
          view_count: handle === 'fixture_stride' ? 4000 : 500,
          ...(fields.includes('media_url') ? { media_url: 'https://fixture.cdninstagram.com/' + handle } : {}) },
        { media_product_type: 'REELS', timestamp: discoveryDay(25), view_count: 150, like_count: 10, comments_count: 0 },
      ] } } });
    }
    if (edge === 'media' && request.headers.get('authorization') === 'Bearer fixture-graph-niche') {
      return Response.json({ data: [{ id: '105', media_type: 'IMAGE', media_product_type: 'FEED',
        timestamp: discoveryDay(10), caption: 'My training photo', permalink: 'https://www.instagram.com/p/105/' }] });
    }
    if (edge === 'media') return Response.json({ data: Object.entries(captions).map(([id, caption]) => ({
      id, caption, media_type: 'VIDEO', media_product_type: 'REELS', like_count: 20, comments_count: 4,
      timestamp: new Date(Date.now() - (id === '103' ? 1 : 20) * 86400_000).toISOString(),
      permalink: 'https://www.instagram.com/reel/' + id + '/',
    })) });
    if (edge === 'insights') return Response.json({ data: [
      ['views', 2000], ['reach', 1000], ['shares', id === '101' ? 1 : 500],
      ['likes', 20], ['ig_reels_avg_watch_time', 8000],
    ].map(([name, value]) => ({ name, values: [{ value }] })) });
    if (edge === 'comments') {
      if (url.searchParams.get('fields') !== 'text') throw Error('Unexpected comment fields');
      if (request.headers.get('authorization') !== 'Bearer fixture-graph-comments') {
        return Response.json({ error: { code: 10 } }, { status: 403 });
      }
      return Response.json({ data: [{
        id: 'comment-fixture-id', username: 'fixture-author', from: { id: 'author-fixture-id', name: 'Fixture Author' },
        text: 'Clear instructions.',
      }] });
    }
    if (!edge && captions[id]) return Response.json({ media_url: 'https://fixture.cdninstagram.com/' + id });
  }
  if (url.hostname === 'fixture.cdninstagram.com') {
    const id = url.pathname.slice(1);
    const match = /^bytes=(\d+)-(\d+)$/.exec(request.headers.get('range') ?? '');
    if (!match) throw Error('Full movie read attempted');
    const start = Number(match[1]);
    const end = Number(match[2]);
    ranges.push({ id, start, end });
    if (end >= mediaStart || end - start >= 128) throw Error('Movie payload read attempted');
    if (id === '104') return new Response(null, { status: 200 });
    const movie = clip.slice();
    const data = new DataView(movie.buffer);
    const scale = data.getUint32(movieHeader + 16);
    data.setUint32(movieHeader + 20, (id === '101' ? 10 : 40) * scale);
    return new Response(movie.subarray(start, end + 1), {
      status: 206, headers: { 'content-range': 'bytes ' + start + '-' + end + '/' + movie.length },
    });
  }
  if (url.href === 'https://api.openai.com/v1/chat/completions') {
    const body = await request.json();
    const content = body.messages[1].content;
    const evidence = JSON.parse(typeof content === 'string' ? content : content[0].text);
    providerInputs.push(evidence);
    const images = Array.isArray(content) ? content.slice(1) : [];
    if (images.some(part => part.type !== 'image_url' || !part.image_url?.url.startsWith('data:image/jpeg;base64,'))) {
      throw Error('Unexpected media in provider request');
    }
    providerFrameCounts.push(images.length);
    const result = Array.isArray(evidence.own) ? { points: [
      { text: 'Show the movement first.', example: 0 }, { text: 'Keep a steady pace.', example: 0 },
      { text: 'Use one clear instruction.', example: 0 },
    ] } : { hook: 'One movement', pace: 'Steady', topic: 'Exercise', onScreenText: '', takeaway: 'Start with a demonstration.' };
    const event = JSON.stringify({ choices: [{ delta: { content: JSON.stringify(result) }, finish_reason: 'stop' }] });
    return new Response('data: ' + event + '\n\ndata: [DONE]\n\n', { headers: { 'content-type': 'text/event-stream' } });
  }
  throw Error('Unexpected fixture request');
};

Deno.serve({ hostname: '127.0.0.1', port: 0, onListen: ({ port }) => console.log('HISTORY_PORT=' + port) }, request => {
  const url = new URL(request.url);
  if (url.pathname === '/observations') return Response.json({ graphReads, ranges, providerInputs, providerFrameCounts });
  if (url.pathname === '/functions/v1/mira-history') return handleHistory(request, env as typeof Deno.env);
  return new Response(null, { status: 404 });
});
