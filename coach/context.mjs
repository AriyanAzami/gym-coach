#!/usr/bin/env node
/* Builds work/context.json: everything the coach is allowed to see, and nothing
   else. Marks the job running on the way in.

   This runs in a public repository's Action, so it prints the job id and a
   status word and nothing else. The context goes to a file the workflow never
   reads back out. */

import { writeFileSync, mkdirSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import {
  plannedWeeklyVolume, plannedGroupCoverage, bodyStatus, planningRate, isoWeekStart, addDays,
} from '../app/js/engine.js';
import { serviceClient, rows, getJob, setJobStatus, shortError } from './lib/db.mjs';
import { staleJobs, STALE_AFTER_MINUTES } from './lib/stale.mjs';

const WEEKS_OF_HISTORY = 8;
const PLAN_KINDS = ['block', 'revise_block'];

/* Parses optional [model=opus|sonnet effort=low|medium|high|max target=rules|manual]
   directive prefix from job.instructions while keeping plain instructions intact. */
export function parseJobInstructions(raw) {
  const s = String(raw ?? '').trim();
  const m = s.match(/^\[([^\]]+)\]\s*([\s\S]*)$/);
  let model = 'opus';
  let effort = 'high';
  let target = null;
  let mode = null;
  let write = false;
  let instructions = raw ?? null;
  if (m) {
    let matched = false;
    for (const kv of m[1].split(/\s+/)) {
      const [k, v] = kv.split('=');
      if (k === 'model' && (v === 'opus' || v === 'sonnet')) { model = v; matched = true; }
      if (k === 'effort' && ['low', 'medium', 'high', 'max'].includes(v)) { effort = v; matched = true; }
      if (k === 'target' && (v === 'rules' || v === 'manual')) { target = v; matched = true; }
      if (k === 'mode' && v === 'journal') { mode = v; matched = true; }
      if (k === 'write' && v === '1') { write = true; matched = true; }
    }
    if (matched) instructions = m[2].trim() || null;
  }
  return { model, effort, target, mode, write, instructions };
}

const META_RE = /^<!--\s*coach-meta:[^\n]*-->\s*\n?/;
const HISTORY_TURNS = 30;
const HISTORY_ANSWER_CHARS = 3000;

/* Pure: the earlier turns of the Journal, oldest first, as the model should see
   them. The turn being answered and any turn that never finished are left out. */
export function buildJournalHistory(jobs, currentId) {
  return jobs
    .filter((j) => j.id !== currentId && j.status === 'done' && j.output_md)
    .sort((a, b) => String(a.created_at).localeCompare(String(b.created_at)))
    .slice(-HISTORY_TURNS)
    .map((j) => ({
      asked_at: j.created_at,
      question: parseJobInstructions(j.instructions).instructions ?? '',
      answer: String(j.output_md).replace(META_RE, '').trim().slice(0, HISTORY_ANSWER_CHARS),
    }));
}

const ADHERENCE_WEEKS = 4;

/* Pure: what the active block promises per muscle at the observed training rate,
   against what was actually logged in the last complete weeks. A plan is judged
   by what gets done, so the coach sees both side by side. */
export function buildAdherence(data, rules, nowIso) {
  const block = data.blocks.find((b) => b.status === 'active');
  if (!block || !rules?.volume || !Array.isArray(rules.priority)) return null;

  const days = data.days.filter((d) => d.block_id === block.id);
  const dayIds = new Set(days.map((d) => d.id));
  const slots = data.slots.filter((s) => dayIds.has(s.day_id));
  const planned = plannedWeeklyVolume({
    days, slots, exercises: data.exercises, rules,
    perWeekRate: data.trainingRate?.per_week_4w ?? null,
  });

  // The week that contains `now` is still being trained, so it is left out. A
  // complete week with nothing logged counts as zero: the view has no row for
  // it, and dropping it would make a missed week look like a normal one.
  const logged = [...new Set(data.weeklyVolume.map((r) => r.week_start))].sort();
  let weeks;
  if (nowIso) {
    const lastComplete = addDays(isoWeekStart(String(nowIso).slice(0, 10)), -7);
    weeks = Array.from({ length: ADHERENCE_WEEKS }, (_, i) => addDays(lastComplete, -7 * (ADHERENCE_WEEKS - 1 - i)))
      .filter((w) => logged.length > 0 && w >= logged[0]);
  } else {
    weeks = logged.slice(-ADHERENCE_WEEKS);
  }
  // A week spent entirely inside a no-training window was a planned break.
  const resting = (day) => (data.availability ?? []).some((a) => a.sessions_per_week === null
    && a.starts_on <= day && day <= a.ends_on);
  const onBreak = weeks.filter((w) => Array.from({ length: 7 }, (_, i) => addDays(w, i)).every(resting));
  weeks = weeks.filter((w) => !onBreak.includes(w));
  if (weeks.length === 0) return { weeks_counted: 0, weeks_on_break: onBreak.length, muscles: [] };

  const executed = (muscle) => data.weeklyVolume
    .filter((r) => r.muscle === muscle && weeks.includes(r.week_start))
    .reduce((sum, r) => sum + Number(r.total_sets ?? 0), 0) / weeks.length;
  const round = (n) => Math.round(n * 100) / 100;

  return {
    weeks_counted: weeks.length,
    weeks_on_break: onBreak.length,
    muscles: planned
      .filter((p) => rules.priority.includes(p.muscle))
      .map((p) => {
        const done = round(executed(p.muscle));
        return {
          muscle: p.muscle,
          planned_weekly_sets: p.sets,
          executed_weekly_sets: done,
          executed_over_planned: p.sets > 0 ? round(done / p.sets) : null,
        };
      }),
  };
}

/* Pure: turns the fetched rows into the document the model reads. Separated from
   the fetching so it can be tested without a database. */
export function buildContext(data, job) {
  const parsedJob = parseJobInstructions(job.instructions);
  const latest = (key) => data.documents
    .filter((d) => d.key === key)
    .sort((a, b) => b.version - a.version)[0] ?? null;

  const rulesDoc = latest('rules');
  const manualDoc = latest('manual');

  const setsByExercise = new Map();
  for (const set of data.sets) {
    const list = setsByExercise.get(set.session_exercise_id) ?? [];
    list.push({
      set_no: set.set_no, weight: set.weight, unit: set.unit,
      reps: set.reps, partial: set.partial,
    });
    setsByExercise.set(set.session_exercise_id, list);
  }

  const exercisesBySession = new Map();
  for (const sx of data.sessionExercises) {
    const list = exercisesBySession.get(sx.session_id) ?? [];
    list.push({
      exercise_id: sx.exercise_id,
      position: sx.position,
      target_weight: sx.target_weight,
      target_unit: sx.target_unit,
      target_reps: sx.target_reps,
      target_sets: sx.target_sets,
      deviation_note: sx.deviation_note,
      skipped: sx.deviation_note === 'skipped',
      sets: (setsByExercise.get(sx.id) ?? []).sort((a, b) => a.set_no - b.set_no),
    });
    exercisesBySession.set(sx.session_id, list);
  }

  const withDays = (block) => {
    if (!block) return null;
    const days = data.days
      .filter((d) => d.block_id === block.id)
      .sort((a, b) => a.day_index - b.day_index)
      .map((d) => ({
        day_index: d.day_index,
        name: d.name,
        warmup_note: d.warmup_note,
        slots: data.slots
          .filter((s) => s.day_id === d.id)
          .sort((a, b) => a.position - b.position)
          .map((s) => ({
            position: s.position,
            exercise_id: s.exercise_id,
            sets: s.sets,
            rep_min: s.rep_min,
            rep_max: s.rep_max,
            rest_s: s.rest_s,
            non_negotiable: s.non_negotiable,
            cut_order: s.cut_order,
            notes: s.notes,
          })),
      }));
    return {
      id: block.id, name: block.name, status: block.status,
      starts_on: block.starts_on, ends_on: block.ends_on,
      rationale: block.rationale, days,
    };
  };

  const archived = data.blocks
    .filter((b) => b.status === 'archived')
    .sort((a, b) => String(b.created_at ?? '').localeCompare(String(a.created_at ?? '')));

  const unconsumed = data.notes.filter((n) => !n.consumed_by_job);
  const rules = rulesDoc?.body_json ?? null;
  const activeBlock = data.blocks.find((b) => b.status === 'active') ?? null;
  const activeDays = activeBlock ? data.days.filter((d) => d.block_id === activeBlock.id) : [];
  const activeDayIds = new Set(activeDays.map((d) => d.id));
  const journal = parsedJob.mode === 'journal';

  return {
    generated_for_job: job.id,
    today: job.created_at ? String(job.created_at).slice(0, 10) : null,
    job: {
      kind: job.kind,
      instructions: parsedJob.instructions,
      model: parsedJob.model,
      effort: parsedJob.effort,
      target: parsedJob.target,
      mode: parsedJob.mode,
      write: parsedJob.write,
    },

    rules: rulesDoc?.body_json ?? null,
    rules_version: rulesDoc?.version ?? null,
    manual: manualDoc?.body_md ?? null,
    manual_version: manualDoc?.version ?? null,

    exercises: data.exercises.map((e) => ({
      id: e.id, name: e.name, primary_muscle: e.primary_muscle,
      secondary_muscles: e.secondary_muscles, equipment: e.equipment,
      movement_tags: e.movement_tags, increment: e.increment, unit: e.unit,
      load_mode: e.load_mode, cues: e.cues, flag: e.flag, active: e.active,
    })),

    sessions: data.sessions.map((s) => ({
      id: s.id, date: s.date, kind: s.kind, status: s.status,
      day_index: s.day_index, duration_min: s.duration_min,
      calories: s.calories, total_calories: s.total_calories, avg_hr: s.avg_hr, peak_hr: s.peak_hr,
      hr_zones: s.hr_zones, effort_1_10: s.effort_1_10, pain: s.pain, notes: s.notes,
      exercises: (exercisesBySession.get(s.id) ?? []).sort((a, b) => a.position - b.position),
    })),

    lift_state: data.liftState,
    weekly_muscle_volume: data.weeklyVolume,
    training_rate: data.trainingRate,
    body_trend: data.bodyTrend,
    body_status: bodyStatus({ bodyTrend: data.bodyTrend, rules }),
    body_metrics: (data.bodyMetrics ?? []).map((m) => ({
      date: m.date, weight: m.weight, unit: m.unit, waist_note: m.waist_note, arm_cm: m.arm_cm, notes: m.notes,
    })),
    availability: (data.availability ?? []).map((a) => ({
      starts_on: a.starts_on, ends_on: a.ends_on, sessions_per_week: a.sessions_per_week,
      max_session_min: a.max_session_min, reason: a.reason,
    })),
    planning_rate: planningRate({
      sessions: data.sessions, availability: data.availability, today: job.created_at ? String(job.created_at).slice(0, 10) : null,
    }),
    current_block_coverage: plannedGroupCoverage({
      days: activeDays,
      slots: data.slots.filter((sl) => activeDayIds.has(sl.day_id)),
      exercises: data.exercises,
      rules,
      perWeekRate: data.trainingRate?.per_week_4w ?? null,
    }),

    current_block: withDays(data.blocks.find((b) => b.status === 'active') ?? null),
    previous_block: withDays(archived[0] ?? null),
    draft_block: job.kind === 'revise_block' && job.target_block_id
      ? withDays(data.blocks.find((b) => b.id === job.target_block_id) ?? null)
      : null,

    decisions: data.decisions.map((d) => ({ date: d.date, title: d.title, body: d.body })),
    coach_notes: unconsumed.map((n) => ({ body: n.body, created_at: n.created_at })),
    adherence: buildAdherence(data, rulesDoc?.body_json ?? null, job.created_at ?? null),
    // Field notes are meant for the next plan. Only a job that writes a plan uses
    // them up; a question, a check-in or a Journal turn only reads them.
    consumed_note_ids: PLAN_KINDS.includes(job.kind) ? unconsumed.map((n) => n.id) : [],
    ...(journal ? { journal_history: buildJournalHistory(data.journal ?? [], job.id) } : {}),
  };
}

async function fetchAll(client, job) {
  // The service key bypasses row-level security, so every query names the owner.
  const uid = job.user_id;
  const journal = parseJobInstructions(job.instructions).mode === 'journal';
  const since = new Date();
  since.setDate(since.getDate() - WEEKS_OF_HISTORY * 7);
  // The Journal may look at everything ever logged, not just the recent weeks.
  const sinceYmd = journal ? '1970-01-01' : since.toISOString().slice(0, 10);

  const [documents, exercises, sessions, liftState, weeklyVolume, trainingRate,
    bodyTrend, blocks, decisions, notes, bodyMetrics, availability] = await Promise.all([
    client.from('documents').select('*').eq('user_id', uid).then(rows),
    client.from('exercises').select('*').eq('user_id', uid).order('name').then(rows),
    client.from('sessions').select('*').eq('user_id', uid).gte('date', sinceYmd).order('date').then(rows),
    client.from('lift_state').select('*').eq('user_id', uid).then(rows),
    client.from('weekly_muscle_volume').select('*').eq('user_id', uid).gte('week_start', sinceYmd).then(rows),
    client.from('training_rate').select('*').eq('user_id', uid).maybeSingle().then((r) => (r.error ? null : r.data)),
    client.from('body_trend').select('*').eq('user_id', uid).gte('week_start', sinceYmd).then(rows),
    client.from('blocks').select('*').eq('user_id', uid).neq('status', 'archived').then(rows),
    client.from('decisions').select('*').eq('user_id', uid).order('date', { ascending: false }).limit(25).then(rows),
    client.from('coach_notes').select('*').eq('user_id', uid).is('consumed_by_job', null).then(rows),
    client.from('body_metrics').select('*').eq('user_id', uid).gte('date', sinceYmd).order('date').then(rows),
    // Optional until its migration is applied: a missing table reads as no windows.
    client.from('availability').select('*').eq('user_id', uid).gte('ends_on', sinceYmd).order('starts_on')
      .then((r) => (r.error ? [] : r.data ?? [])),
  ]);

  // The most recent archived block, for comparison, on top of the live ones.
  const archived = await client.from('blocks').select('*').eq('user_id', uid).eq('status', 'archived')
    .order('created_at', { ascending: false }).limit(1).then(rows);
  const allBlocks = [...blocks, ...archived];

  const blockIds = allBlocks.map((b) => b.id);
  const days = blockIds.length
    ? await client.from('block_days').select('*').in('block_id', blockIds).then(rows)
    : [];
  const slots = days.length
    ? await client.from('block_slots').select('*').in('day_id', days.map((d) => d.id)).then(rows)
    : [];

  const sessionIds = sessions.map((s) => s.id);
  const sessionExercises = sessionIds.length
    ? await client.from('session_exercises').select('*').in('session_id', sessionIds).then(rows)
    : [];
  const sets = sessionExercises.length
    ? await client.from('sets').select('*')
      .in('session_exercise_id', sessionExercises.map((x) => x.id)).then(rows)
    : [];

  const journalJobs = journal
    ? await client.from('ai_jobs').select('id,status,instructions,output_md,created_at').eq('user_id', uid)
      .eq('kind', 'ask').ilike('instructions', '%mode=journal%').eq('status', 'done')
      .order('created_at', { ascending: false }).limit(HISTORY_TURNS + 1).then(rows)
    : [];

  return {
    documents, exercises, sessions, sets, sessionExercises, liftState,
    weeklyVolume, trainingRate, bodyTrend, blocks: allBlocks, days, slots,
    decisions, notes, journal: journalJobs, bodyMetrics, availability,
  };
}

/* Closes out this user's other jobs that were lost to a cancelled or dropped
   run. Best effort: a failed sweep must not stop this job. */
async function sweepStale(client, job, nowIso) {
  try {
    const open = await client.from('ai_jobs').select('id,status,created_at')
      .eq('user_id', job.user_id).in('status', ['queued', 'running']).then(rows);
    const ids = staleJobs(open, nowIso, STALE_AFTER_MINUTES, job.id);
    if (ids.length === 0) return;
    const { error } = await client.from('ai_jobs')
      .update({ status: 'failed', error: 'timed out', finished_at: nowIso }).in('id', ids);
    if (!error) console.log(`swept ${ids.length} stale`);
  } catch {
    // ignored on purpose
  }
}

async function main(jobId) {
  if (!jobId) {
    console.error('usage: node coach/context.mjs <job_id>');
    return 1;
  }

  const client = serviceClient();
  try {
    const job = await getJob(client, jobId);
    await sweepStale(client, job, new Date().toISOString());
    await setJobStatus(client, jobId, { status: 'running', started_at: new Date().toISOString() });

    const data = await fetchAll(client, job);
    mkdirSync('work', { recursive: true });
    const ctx = buildContext(data, job);

    // Download any attached Apple Watch screenshots for the latest sessions so
    // Claude can read them directly if the numeric fields were left blank.
    const recentWithShots = (data.sessions ?? [])
      .filter((s) => Array.isArray(s.hr_zones?.shots) && s.hr_zones.shots.length > 0)
      .slice(-3);
    if (recentWithShots.length > 0) {
      mkdirSync('work/shots', { recursive: true });
      const bucket = client.storage.from('shots');
      const downloaded = [];
      for (const s of recentWithShots) {
        for (let i = 0; i < s.hr_zones.shots.length; i += 1) {
          const storagePath = s.hr_zones.shots[i];
          const { data: blob, error } = await bucket.download(storagePath);
          if (!error && blob) {
            const ext = storagePath.split('.').pop() || 'jpg';
            const localPath = `work/shots/${s.date}-${s.id.slice(0, 8)}-${i + 1}.${ext}`;
            const buf = Buffer.from(await blob.arrayBuffer());
            writeFileSync(localPath, buf);
            downloaded.push({ session_id: s.id, date: s.date, file: localPath });
          }
        }
      }
      if (downloaded.length > 0) ctx.session_screenshots = downloaded;
    }

    writeFileSync('work/context.json', JSON.stringify(ctx, null, 2));

    console.log(`job ${jobId} running`);
    return 0;
  } catch (err) {
    await setJobStatus(client, jobId, {
      status: 'failed', error: shortError(err), finished_at: new Date().toISOString(),
    }).catch(() => {});
    console.error(`job ${jobId} failed`);
    return 1;
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  process.exit(await main(process.argv[2]));
}
