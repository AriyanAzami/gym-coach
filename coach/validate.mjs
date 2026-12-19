#!/usr/bin/env node
/* Gates a block the coach wrote, against the owner's own rules.

   Every threshold here is read from the rules document. The only hardcoded rule
   is structural: a plan may not contain a weight, because loads are computed
   from what was logged and a prescribed load would silently override that.

   Run by the model inside the Action until it passes, and again by save.mjs
   before anything is written — the model's word that it passed is not evidence.

   Printing: failures only, numbered. Never the plan, never the context. */

import { readFileSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { dirname, join } from 'node:path';
import { checkAgainstSchema } from '../app/js/rules-check.js';
import { plannedWeeklyVolume, plannedGroupCoverage } from '../app/js/engine.js';
import { validateRules } from './lib/rules.mjs';

const here = dirname(fileURLToPath(import.meta.url));

export const blockSchema = JSON.parse(
  readFileSync(join(here, 'schema', 'block.schema.json'), 'utf8'),
);

const round = (n) => Math.round(n * 100) / 100;
const norm = (s) => String(s ?? '').trim().toLowerCase();

/* A weight can only reach the database through a key, so the structural check
   is for any key that looks like a load, at any depth. */
function findWeights(value, path = '') {
  const found = [];
  if (Array.isArray(value)) {
    value.forEach((item, i) => found.push(...findWeights(item, `${path}/${i}`)));
  } else if (value !== null && typeof value === 'object') {
    for (const [key, child] of Object.entries(value)) {
      if (/weight|load_kg|load_lb|\bkg\b|\blbs?\b/i.test(key)) {
        found.push(`${path}/${key}`);
      }
      found.push(...findWeights(child, `${path}/${key}`));
    }
  }
  return found;
}

const patternOf = (tags) => (tags ?? []).filter((t) => String(t).startsWith('pattern:'));

/* `warnings`, when given, collects notes that do not fail the plan but that the
   rationale has to answer. They never enter the returned failures. */
export function validateBlock(plan, context, warnings = []) {
  const failures = [];
  const add = (message) => failures.push(message);

  if (plan === null || typeof plan !== 'object' || Array.isArray(plan)) {
    return ['The plan must be a JSON object.'];
  }

  const rules = context?.rules;
  if (!rules) return ['No rules document in the context: nothing can be checked against.'];
  const ruleErrors = validateRules(rules);
  if (ruleErrors.length > 0) {
    return [`The rules document in the context is itself invalid: ${ruleErrors[0]}`];
  }

  // 1. Shape.
  for (const error of checkAgainstSchema(plan, blockSchema)) {
    add(`Schema: ${error}`);
  }

  // 2. No load anywhere, at any depth.
  for (const path of findWeights(plan)) {
    add(`A plan must never prescribe a load, but ${path} does. Loads come from the last logged set.`);
  }

  if (!Array.isArray(plan.days) || plan.days.length === 0) return failures;

  const seenDayIndex = new Set();
  for (const day of plan.days) {
    if (seenDayIndex.has(day?.day_index)) add(`Two days share day_index ${day.day_index}.`);
    seenDayIndex.add(day?.day_index);
  }
  // The rotation advances with (index + 1) % day count, so a gap in the
  // numbering is a day that is never reached.
  const dayIndexes = plan.days.map((d) => d?.day_index).sort((a, b) => a - b);
  if (dayIndexes.some((v, i) => v !== i)) {
    add(`Days must use day_index 0 to ${plan.days.length - 1} with no gaps, but they use ${dayIndexes.join(', ')}. `
      + 'The rotation would never reach a day outside that range.');
  }

  const library = new Map((context.exercises ?? []).map((e) => [norm(e.name), e]));
  const maxExercises = rules.session.max_exercises;
  const restBounds = rules.session.rest_s;
  const banned = new Set(rules.constraints.banned_movement_tags ?? []);
  const unavailable = new Set(rules.constraints.equipment_unavailable ?? []);
  const unavailableNames = new Set([...unavailable].map(norm));
  const redundancyRule = rules.redundancy ?? null;
  const placement = rules.warmup.core_mobility_placement;

  for (const day of plan.days) {
    const slots = Array.isArray(day?.slots) ? day.slots : [];
    const where = `Day ${day?.day_index} (${day?.name})`;

    // 3. Session size.
    if (slots.length > maxExercises) {
      add(`${where} has ${slots.length} exercises, above rules.session.max_exercises of ${maxExercises}.`);
    }

    const seenPosition = new Set();
    for (const s of slots) {
      if (seenPosition.has(s?.position)) add(`${where} has two slots at position ${s.position}.`);
      seenPosition.add(s?.position);

      if (Number.isInteger(s?.rep_min) && Number.isInteger(s?.rep_max) && s.rep_min > s.rep_max) {
        add(`${where} slot ${s.position} (${s.exercise}) has rep_min ${s.rep_min} above rep_max ${s.rep_max}.`);
      }

      const known = library.get(norm(s?.exercise));

      // 4. Unknown exercises must be declared, known ones must not be redeclared.
      if (!known && !s?.new) {
        add(`${where} slot ${s?.position} uses "${s?.exercise}", which is not in the library. `
          + 'Either use an existing exercise, or add a "new" block with its muscle, equipment and tags.');
      }
      if (known && s?.new) {
        add(`${where} slot ${s.position} marks "${s.exercise}" as new, but it is already in the library.`);
      }

      // 5. Banned movements.
      const tags = known?.movement_tags ?? s?.new?.movement_tags ?? [];
      for (const tag of tags) {
        if (banned.has(tag)) {
          add(`${where} slot ${s.position} uses "${s.exercise}", which is tagged ${tag}, `
            + 'and that tag is banned by rules.constraints.banned_movement_tags.');
        }
      }

      // The list holds equipment kinds and, in practice, exercise names too.
      const equipment = known?.equipment ?? s?.new?.equipment;
      if ((equipment && unavailable.has(equipment)) || unavailableNames.has(norm(s?.exercise))) {
        add(`${where} slot ${s.position} uses "${s.exercise}", `
          + 'which is listed in rules.constraints.equipment_unavailable.');
      }

      if (redundancyRule && patternOf(tags).length !== 1) {
        add(`${where} slot ${s.position} uses "${s.exercise}", which must carry exactly one `
          + 'movement tag starting with "pattern:" so redundancy can be checked. '
          + 'Tag the exercise in the library, or give the "new" block one pattern tag.');
      }

      // 6. Rest within the rules.
      if (Number.isInteger(s?.rest_s)) {
        const lo = Math.min(restBounds.isolation, restBounds.compound);
        const hi = Math.max(restBounds.isolation, restBounds.compound);
        if (s.rest_s < lo) {
          add(`${where} slot ${s.position} rests ${s.rest_s}s, below the shortest rest in the rules (${lo}s).`);
        }
        const ceilingFactor = rules.session.rest_ceiling_factor;
        if (ceilingFactor && s.rest_s > hi * ceilingFactor) {
          add(`${where} slot ${s.position} rests ${s.rest_s}s, above ${ceilingFactor} times the longest rest in the rules (${hi}s).`);
        }
      }
    }

    // 7. Core and mobility belong where the rules say.
    if (placement === 'warmup' && slots.length > 0) {
      const last = slots.reduce((a, b) => ((b?.position ?? 0) > (a?.position ?? 0) ? b : a), slots[0]);
      const exercise = library.get(norm(last?.exercise));
      const muscle = exercise?.primary_muscle ?? last?.new?.primary_muscle;
      const tags = exercise?.movement_tags ?? last?.new?.movement_tags ?? [];
      if (norm(muscle) === 'core' || tags.includes('mobility')) {
        add(`${where} ends with "${last.exercise}", which is core or mobility work. `
          + 'rules.warmup.core_mobility_placement says it belongs in the warm-up.');
      }
    }
  }

  // 8 and 9. Volume at the observed rate, and priority order.
  // planning_rate leaves planned breaks out and applies upcoming session caps;
  // older contexts only carry the trailing rate.
  const planned = context.planning_rate?.rate;
  const perWeekRate = typeof planned === 'number' && planned > 0
    ? planned
    : context.training_rate?.per_week_4w ?? null;
  const rateSource = typeof planned === 'number' && planned > 0
    ? 'the planning rate: trailing 4 weeks without planned breaks, capped by upcoming availability'
    : 'your trailing 4-week rate';
  const days = plan.days.map((d) => ({ id: `d${d.day_index}`, day_index: d.day_index }));
  const slots = plan.days.flatMap((d) => (d.slots ?? []).map((s) => {
    const known = library.get(norm(s.exercise));
    return {
      day_id: `d${d.day_index}`,
      exercise_id: known?.id ?? null,
      sets: s.sets,
      exercise: known ?? (s.new
        ? { primary_muscle: s.new.primary_muscle, secondary_muscles: s.new.secondary_muscles ?? [] }
        : null),
    };
  }));

  const volume = plannedWeeklyVolume({
    days, slots, exercises: context.exercises ?? [], rules, perWeekRate,
  });

  const rateText = perWeekRate > 0
    ? `${perWeekRate} sessions a week (${rateSource})`
    : `${days.length} sessions a week (no logged rate yet, so one full cycle is assumed)`;

  const deload = plan.deload === true;
  const factor = rules.deload.set_factor;
  for (const row of volume) {
    if (!rules.priority.includes(row.muscle)) continue;
    const target = deload ? round(row.target * factor) : row.target;
    const shortBy = deload ? Math.max(0, round(target - row.sets)) : row.shortBy;
    if (shortBy > 0) {
      const minimum = deload
        ? `${target} (the minimum of ${row.target} scaled by the deload set_factor of ${factor})`
        : `${target}`;
      add(`Volume: ${row.muscle} gets ${row.sets} sets a week at ${rateText}, `
        + `below the minimum of ${minimum}. Short by ${shortBy}.`);
    }
  }

  // Whole regions a block may not drop, whatever the instructions asked for.
  if (rules.coverage) {
    const coverage = plannedGroupCoverage({
      days, slots, exercises: context.exercises ?? [], rules, perWeekRate,
    });
    for (const row of coverage) {
      const minSets = deload ? round(row.min_weekly_sets * factor) : row.min_weekly_sets;
      if (row.sets < minSets) {
        add(`Coverage: ${row.group} gets ${row.sets} direct sets a week at ${rateText}, `
          + `below the floor of ${minSets} in rules.coverage. A block may not drop a whole region: `
          + 'add direct sets for it, if necessary by taking sets from another group.');
      }
      // A region cannot be trained more often than the owner trains at all, and
      // a deload copies the days it is given, so neither is held to more.
      const floor = perWeekRate > 0 ? Math.min(row.min_weekly_frequency, perWeekRate) : row.min_weekly_frequency;
      if (!deload && row.frequency < floor) {
        add(`Coverage: ${row.group} is trained directly in ${row.frequency} sessions a week at ${rateText}, `
          + `below the floor of ${round(floor)} in rules.coverage. Put it on more of the days.`);
      }
    }
  } else {
    warnings.push('The rules have no rules.coverage section, so nothing checked that every major region '
      + '(legs, hinge, push, pull) is trained. The rationale must show where each one is trained, or say why it is not.');
  }

  const tolerance = rules.volume.priority_tolerance;
  const advisory = rules.volume.priority_enforcement === 'warn';
  const setsFor = new Map(volume.map((r) => [r.muscle, r.sets]));
  for (let i = 0; i < rules.priority.length; i += 1) {
    const higher = rules.priority[i];
    const higherSets = setsFor.get(higher) ?? 0;
    for (let j = i + 1; j < rules.priority.length; j += 1) {
      const lower = rules.priority[j];
      const lowerSets = setsFor.get(lower) ?? 0;
      const allowed = higherSets * (1 + tolerance);
      if (lowerSets > allowed) {
        const text = `Priority: ${lower} gets ${lowerSets} sets a week but ${higher} is higher priority `
          + `and gets only ${higherSets}. The tolerance allows up to ${round(allowed)}.`;
        if (advisory) warnings.push(`${text} The rationale must say why this is right or change the plan.`);
        else add(text);
      }
    }
  }

  // 10. Redundancy: different exercises, same muscle, same movement pattern.
  if (redundancyRule) {
    const groups = new Map();
    for (const day of plan.days) {
      for (const s of day.slots ?? []) {
        const known = library.get(norm(s.exercise));
        const muscle = known?.primary_muscle ?? s.new?.primary_muscle;
        const pattern = patternOf(known?.movement_tags ?? s.new?.movement_tags)[0];
        if (!muscle || !pattern) continue;
        const key = `${muscle}|${pattern}`;
        const group = groups.get(key) ?? { muscle, pattern, exercises: new Map() };
        const entry = group.exercises.get(norm(s.exercise)) ?? { name: s.exercise, justified: false };
        if (String(s.justification ?? '').trim()) entry.justified = true;
        group.exercises.set(norm(s.exercise), entry);
        groups.set(key, group);
      }
    }
    for (const g of groups.values()) {
      const list = [...g.exercises.values()];
      if (list.length > redundancyRule.max_exercises_per_pattern && list.some((e) => !e.justified)) {
        add(`Redundancy: ${list.map((e) => e.name).join(' and ')} are all ${g.pattern} for ${g.muscle}, `
          + `above rules.redundancy.max_exercises_per_pattern of ${redundancyRule.max_exercises_per_pattern}. `
          + 'Keep one, or give every one of them a "justification" that says what each adds.');
      }
    }
  }

  return failures;
}

/* CLI. Prints a numbered list of failures and exits 1, or "ok" and exits 0.
   It never prints the plan or the context: this runs in a public repository's
   Action log. */
function main(argv) {
  const arg = (name, fallback) => {
    const i = argv.indexOf(name);
    return i >= 0 && argv[i + 1] ? argv[i + 1] : fallback;
  };

  if (argv.includes('--rules')) {
    const path = arg('--rules');
    if (!path) {
      console.error('--rules needs a file path');
      return 1;
    }
    const errors = validateRules(JSON.parse(readFileSync(path, 'utf8')));
    if (errors.length === 0) {
      console.log('ok');
      return 0;
    }
    errors.forEach((e, i) => console.error(`${i + 1}. ${e}`));
    return 1;
  }

  const planPath = arg('--plan', 'work/output.json');
  const contextPath = arg('--context', 'work/context.json');

  let failures;
  const warnings = [];
  try {
    failures = validateBlock(
      JSON.parse(readFileSync(planPath, 'utf8')),
      JSON.parse(readFileSync(contextPath, 'utf8')),
      warnings,
    );
  } catch (err) {
    console.error(`Could not read the plan or the context: ${err.message}`);
    return 1;
  }

  warnings.forEach((w, i) => console.log(`note ${i + 1}: ${w}`));
  if (failures.length === 0) {
    console.log('ok');
    return 0;
  }
  console.error(`${failures.length} problem${failures.length === 1 ? '' : 's'} to fix:`);
  failures.forEach((f, i) => console.error(`${i + 1}. ${f}`));
  return 1;
}

// pathToFileURL, not string building: on Windows a path becomes file:///D:/...
// with three slashes, and a hand-built file://D:/... never matches, which would
// leave this script exiting 0 without checking anything.
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  process.exit(main(process.argv.slice(2)));
}
