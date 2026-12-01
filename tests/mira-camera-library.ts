import { execFileSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { createReadStream, existsSync, globSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { expect } from 'e2e';

function movies(directory: string, pattern: string) {
  return globSync(pattern, { cwd: directory })
    .filter(name => /\.(mov|mp4|m4v)$/i.test(name))
    .map(name => join(directory, name));
}

async function fileHash(file: string) {
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(file)) hash.update(chunk);
  return hash.digest('hex');
}

function cameraFixture(session: string, bundle: string) {
  const udid = process.env.MIRA_E2E_DEVICE;
  const pool = ['55806CE9-F67E-4C13-9A5E-CC33F6661EFE', '9B8EA2C0-C0EC-413F-BA28-81E584D6E09C'];
  const driver = process.env.MIRA_E2E_DRIVER_SESSION;
  const output = process.env.MIRA_E2E_OUTPUT;
  if (!output || !udid || !pool.includes(udid) || !driver || driver !== process.env.MIRA_E2E_FIXTURE_SESSION
      || !session.startsWith(`${driver}-`) || !/^[\w.-]{1,80}$/.test(session)
      || bundle !== 'com.prateekranka.creatorcontenthelper.codexverify') {
    throw new Error('Run the camera library checks through scripts/mira-sim-pair.sh on the verification app.');
  }
  expect(existsSync(join(homedir(), '.config', 'sim-guard', 'leases', udid))).toBe(true);
  const reservation = join(dirname(output), `pool-${pool.indexOf(udid) + 1}`);
  expect(readFileSync(reservation, 'utf8').trim()).toBe(udid);
  const run = (...args: string[]) => execFileSync('xcrun', ['simctl', ...args], { encoding: 'utf8', timeout: 15_000 }).trim();
  const container = run('get_app_container', udid, bundle, 'data');
  const directory = join(container, 'Library', 'Application Support', `Mira-Fixtures-${session}`);
  return { udid, run, container, directory };
}

export function prepareCameraLibrary(session: string, bundle: string, decision: 'grant' | 'revoke') {
  if (!process.env.MIRA_E2E_CLIPS_DATE) throw new Error('The simulator Photos fixture is required.');
  const { udid, run, container, directory } = cameraFixture(session, bundle);
  run('privacy', udid, 'reset', 'photos', bundle);
  run('privacy', udid, decision, 'photos-add', bundle);
  const library = resolve(container, '../../../..', 'Media', 'DCIM');
  const local = join(directory, 'Media');
  const initial = new Set(movies(library, '*/*'));
  expect(initial.size).toBeGreaterThan(0);
  expect(movies(local, '*')).toHaveLength(0);

  const expectedCopies = new Map<string, boolean>();
  return async (count: number, copyNewMovies = decision === 'grant') => {
    const copies = () => movies(library, '*/*').filter(file => !initial.has(file));
    await expect.poll(() => movies(local, '*').length).toBe(count);
    const kept = movies(local, '*');
    for (const file of kept) {
      if (!expectedCopies.has(file)) expectedCopies.set(file, copyNewMovies);
    }
    expect(kept.sort()).toEqual([...expectedCopies.keys()].sort());
    const copiedMovies = kept.filter(file => expectedCopies.get(file));
    await expect.poll(() => copies().length).toBe(copiedMovies.length);
    const ownHashes = await Promise.all(copiedMovies.map(fileHash));
    const photoHashes = await Promise.all(copies().map(fileHash));
    expect(photoHashes.sort()).toEqual(ownHashes.sort());
  };
}

type CameraBoard = {
  id: string;
  sourceScriptID: string;
  shots: { id: string; words: string; editedSeconds: number }[];
  mappings: unknown[];
};

export function revisePendingCameraBoard(session: string, bundle: string) {
  const { directory } = cameraFixture(session, bundle);
  const file = join(directory, 'mira-v2.json');
  const saved = JSON.parse(readFileSync(file, 'utf8'));
  const pendingProjects = saved.projects.filter((project: { delivery?: { pendingCameraPhoto?: object } }) =>
    project.delivery?.pendingCameraPhoto);
  expect(pendingProjects).toHaveLength(1);
  const [project] = pendingProjects;
  const pending = project.delivery.pendingCameraPhoto;
  const board: CameraBoard = project.storyboards.find((board: CameraBoard) => board.id === pending.boardID);
  expect(board.id).toBe(project.activeStoryboardID);
  expect(board.sourceScriptID).toBe(project.approvedScriptID);
  expect(board.sourceScriptID).toBe(project.activeScriptID);
  expect(board.shots).toHaveLength(3);
  expect(board.shots[0].id).toBe(pending.shotID);
  expect(board.shots[2].words.trim()).toBe('');
  expect(board.mappings).toHaveLength(0);
  const shots = board.shots.slice(0, 2).map(shot => ({ ...shot, id: randomUUID() }));
  shots[1].editedSeconds += board.shots[2].editedSeconds;
  const revision = { ...board, id: randomUUID(), shots };
  project.storyboards.push(revision);
  project.activeStoryboardID = revision.id;
  project.shotIndex = 0;
  project.filmed = [];
  project.needsReview = [];
  saved.sequence += 1;
  const temporary = join(directory, `camera-revision-${randomUUID()}.json`);
  writeFileSync(temporary, JSON.stringify(saved), { flag: 'wx' });
  renameSync(temporary, file);
}
