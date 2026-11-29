#!/usr/bin/env node
// Sidecar for the DMS ÖBB timetable plugin.
//
// Usage: node helper/oebb.mjs <command> [args...]
//
// Prints exactly one line of JSON to stdout and sets the exit code (0 on
// success, 1 on failure). All diagnostics belong on stderr.

import createOebbHafas from 'oebb-hafas'

const USER_AGENT = 'dms-oebb-timetable/1.0.0 (+https://github.com/nic/dms-oebb-timetable)'

const hafas = createOebbHafas(USER_AGENT)

const RATE_LIMIT_CODES = new Set([
  'E_TOO_MANY_REQUESTS',
  'E_REQUEST_TIMEOUT',
  'E_RATE_LIMIT'
])
const RATE_LIMIT_PATTERN = /rate.?limit|too many requests|429/i

function writeResult (result) {
  process.stdout.write(JSON.stringify(result) + '\n')
}

function errorMessage (err) {
  return err?.message ?? String(err)
}

function describeError (err) {
  const code = err?.code ?? err?.statusCode ?? err?.httpStatus ?? 'UNKNOWN'
  const rateLimited = RATE_LIMIT_CODES.has(err?.code) ||
    err?.httpStatus === 429 ||
    err?.statusCode === 429 ||
    RATE_LIMIT_PATTERN.test(errorMessage(err))

  return { code, rateLimited }
}

function fail (err) {
  const { code, rateLimited } = describeError(err)
  return { ok: false, error: errorMessage(err), code, rateLimited }
}

function mapDeparture (d) {
  return {
    line: d.line?.name ?? '?',
    product: d.line?.product ?? null,
    mode: d.line?.mode ?? null,
    direction: d.direction ?? d.destination?.name ?? '',
    when: d.when ?? null,
    plannedWhen: d.plannedWhen ?? null,
    delayMin: d.delay == null ? null : Math.round(d.delay / 60),
    cancelled: d.cancelled === true,
    platform: d.platform ?? null
  }
}

function departureList (response) {
  if (Array.isArray(response)) return response
  return response?.departures ?? []
}

// Most stops accept a 30-entry board. A few station nodes (e.g. the U-Bahn
// platform group "Wien Hbf (U)") make the HCI backend reject that size with a
// generic "request failed", so retry once with a smaller board. Rate limiting
// is never retried, since that only makes things worse.
const DEPARTURES_OPTIONS = { duration: 60, results: 30 }
const DEPARTURES_FALLBACK_OPTIONS = { duration: 60, results: 10 }

async function fetchDepartures (id) {
  try {
    return await hafas.departures(id, DEPARTURES_OPTIONS)
  } catch (err) {
    if (describeError(err).rateLimited) throw err
    return hafas.departures(id, DEPARTURES_FALLBACK_OPTIONS)
  }
}

async function commandDepartures (ids) {
  if (ids.length === 0) {
    const err = new Error('departures requires at least one station id')
    err.code = 'E_USAGE'
    throw err
  }

  const settled = await Promise.allSettled(ids.map(fetchDepartures))

  const stations = settled.map((outcome, i) => {
    const id = ids[i]

    if (outcome.status === 'fulfilled') {
      return {
        id,
        departures: departureList(outcome.value).map(mapDeparture)
      }
    }

    return { id, departures: [], error: errorMessage(outcome.reason) }
  })

  const succeeded = settled.some(outcome => outcome.status === 'fulfilled')
  if (!succeeded) {
    return fail(settled[0].reason)
  }

  return { ok: true, stations }
}

async function commandLocations (query) {
  if (!query) {
    const err = new Error('locations requires a query')
    err.code = 'E_USAGE'
    throw err
  }

  const response = await hafas.locations(query, {
    results: 12,
    poi: false,
    addresses: false
  })

  const results = (response ?? [])
    .filter(loc => loc.type === 'stop' || loc.type === 'station')
    .map(loc => ({ id: loc.id, name: loc.name, type: loc.type }))

  return { ok: true, results }
}

async function commandLines (id) {
  if (!id) {
    const err = new Error('lines requires a station id')
    err.code = 'E_USAGE'
    throw err
  }

  const stop = await hafas.stop(id, { linesOfStops: true })

  const lines = (stop?.lines || []).map(line => ({
    name: line.name ?? null,
    product: line.product ?? null
  }))

  return { ok: true, id, lines }
}

function mapJourneyLeg (leg) {
  return {
    line: leg.line?.name ?? null,
    product: leg.line?.product ?? null,
    mode: leg.line?.mode ?? (leg.walking ? 'walking' : null),
    direction: leg.direction ?? '',
    from: leg.origin?.name ?? '',
    to: leg.destination?.name ?? '',
    departure: leg.departure ?? leg.plannedDeparture ?? null,
    arrival: leg.arrival ?? leg.plannedArrival ?? null,
    walking: leg.walking === true
  }
}

function mapJourney (journey) {
  const legs = journey?.legs ?? []
  const publicLegCount = legs.filter(leg => leg.line).length
  const firstLeg = legs[0]
  const lastLeg = legs[legs.length - 1]

  const departure = firstLeg?.departure ?? firstLeg?.plannedDeparture ?? null
  const arrival = lastLeg?.arrival ?? lastLeg?.plannedArrival ?? null

  const departureMs = departure == null ? NaN : Date.parse(departure)
  const arrivalMs = arrival == null ? NaN : Date.parse(arrival)
  const durationMin = Number.isNaN(departureMs) || Number.isNaN(arrivalMs)
    ? 0
    : Math.max(0, Math.round((arrivalMs - departureMs) / 60000))

  return {
    departure,
    plannedDeparture: firstLeg?.plannedDeparture ?? null,
    arrival,
    plannedArrival: lastLeg?.plannedArrival ?? null,
    durationMin,
    transfers: Math.max(0, publicLegCount - 1),
    legs: legs.map(mapJourneyLeg)
  }
}

async function commandJourneys (fromId, toId) {
  if (!fromId || !toId) {
    return {
      ok: false,
      error: 'journeys requires <fromId> <toId>',
      code: 'INVALID_REQUEST',
      rateLimited: false
    }
  }

  const { journeys } = await hafas.journeys(fromId, toId, {
    results: 5,
    stopovers: false,
    polylines: false,
    tickets: false,
    departure: new Date()
  })

  return { ok: true, journeys: (journeys ?? []).map(mapJourney) }
}

async function run (command, args) {
  switch (command) {
    case 'health':
      return { ok: true }
    case 'departures':
      return commandDepartures(args)
    case 'locations':
      return commandLocations(args.join(' '))
    case 'lines':
      return commandLines(args[0])
    case 'journeys':
      return commandJourneys(args[0], args[1])
    default: {
      const err = new Error(`unknown command: ${command ?? '(none)'}`)
      err.code = 'E_USAGE'
      throw err
    }
  }
}

const [command, ...args] = process.argv.slice(2)

try {
  const result = await run(command, args)
  writeResult(result)
  if (!result.ok) process.exitCode = 1
} catch (err) {
  writeResult(fail(err))
  process.exitCode = 1
}
