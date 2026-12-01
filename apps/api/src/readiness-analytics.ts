import { createRoute, z } from "@hono/zod-openapi";
import type { MiddlewareHandler } from "hono";
import { type AuthEnv, authenticate } from "./auth.js";
import { errorBody } from "./errors.js";
import {
  ApiFailure,
  baseErrors,
  type Deps,
  guard,
  json,
  list,
  ok,
  type Row,
  respondFailure,
  run,
  security,
  serialize,
  type V1,
} from "./route-kit.js";

/**
 * Dashboard WRR dan daftar tindak lanjut (API-012 bagian 4, API-014 bagian 4, PB-020, B-03, migrasi 0027). M4.4b.
 * - Ringkasan: agregat dalam scope pemanggil; Executive (readiness.read LIMITED) mendapat agregat tanpa nama.
 *   worker_ready_rate = ready / pekerja aktif (B-03); not_ready hanya NOT_READY; conditional terpisah (RDY-API-005).
 * - Daftar: satu baris per pekerja dalam scope (RLS), dengan jenis syarat wajib yang belum terpenuhi (tanpa nama syarat
 *   atau detail medis). Hanya FULL/TEAM; Executive tidak mendapat daftar bernama.
 */

/** FULL/TEAM atau LIMITED (agregat), tidak menerima SELF. */
const guardAggregate = (deps: Deps, permission: string): MiddlewareHandler<AuthEnv>[] => [
  authenticate(deps),
  async (c, next) => {
    const id = c.get("identity");
    if (!id?.permissions.has(permission) && !id?.limitedPermissions?.has(permission))
      return c.json(errorBody("FORBIDDEN", c.get("requestId")), 403);
    await next();
  },
];

const Counts = z.object({
  active_workers: z.number(),
  evaluated: z.number(),
  not_evaluated: z.number(),
  ready: z.number(),
  conditional: z.number(),
  not_ready: z.number(),
  worker_ready_rate: z.number().nullable().openapi({ description: "Persen, ready / pekerja aktif (B-03); null bila 0 pekerja" }),
  conditional_rate: z.number().nullable(),
  not_ready_rate: z.number().nullable(),
  expiring_30_days: z.number().openapi({ description: "Syarat wajib yang berakhir dalam 30 hari" }),
});

const Summary = z
  .object({
    as_of: z.string(),
    totals: Counts,
    group_by: z.enum(["none", "site", "job_position", "department"]),
    groups: z.array(Counts.extend({ id: z.uuid().nullable(), name: z.string().nullable() })),
  })
  .openapi("ReadinessSummary");

const ListRow = z
  .object({
    worker_id: z.uuid(),
    full_name: z.string(),
    sho_id: z.string().nullable(),
    job_position: z.string().nullable(),
    site: z.string().nullable(),
    status: z.enum(["READY", "CONDITIONAL", "NOT_READY"]),
    score: z.number(),
    reason_code: z.string().nullable(),
    evaluated_at: z.string(),
    failing_item_types: z.array(z.enum(["COMPETENCY", "MEDICAL", "AUTHORIZATION", "SIMPER"])),
  })
  .openapi("ReadinessListRow");

const pct = (n: number, d: number) => (d > 0 ? Math.round((1000 * n) / d) / 10 : null);

type Agg = {
  active_workers: number;
  evaluated: number;
  ready: number;
  conditional: number;
  not_ready: number;
  expiring_30: number;
};

export function toCounts(a: Agg) {
  return {
    active_workers: a.active_workers,
    evaluated: a.evaluated,
    not_evaluated: a.active_workers - a.evaluated,
    ready: a.ready,
    conditional: a.conditional,
    not_ready: a.not_ready,
    worker_ready_rate: pct(a.ready, a.active_workers),
    conditional_rate: pct(a.conditional, a.active_workers),
    not_ready_rate: pct(a.not_ready, a.active_workers),
    expiring_30_days: a.expiring_30,
  };
}

export function registerReadinessAnalytics(v1: V1, deps: Deps) {
  const tag = ["Readiness"];

  const summary = createRoute({
    method: "get",
    path: "/readiness/summary",
    tags: tag,
    summary: "Ringkasan WRR dalam scope pemanggil (Executive: agregat tanpa nama)",
    security,
    middleware: guardAggregate(deps, "readiness.read"),
    request: {
      query: z.object({
        site_id: z.uuid().optional(),
        group_by: z.enum(["none", "site", "job_position", "department"]).default("none"),
      }),
    },
    responses: { 200: json(ok(Summary), "Ringkasan"), ...baseErrors },
  });
  v1.openapi(summary, async (c) => {
    const q = c.req.valid("query");
    const r = await run(c, deps, async (tx) => {
      const totals = await tx.query<Agg>(
        "select active_workers, evaluated, ready, conditional, not_ready, expiring_30 from app.readiness_summary($1, 'NONE')",
        [q.site_id ?? null],
      );
      const groups =
        q.group_by === "none"
          ? []
          : (
              await tx.query<Agg & { group_id: string | null; group_name: string | null }>(
                "select group_id, group_name, active_workers, evaluated, ready, conditional, not_ready, expiring_30 from app.readiness_summary($1, $2)",
                [q.site_id ?? null, q.group_by.toUpperCase()],
              )
            ).rows;
      const now = await tx.query<{ now: Date }>("select now() as now");
      const zero: Agg = { active_workers: 0, evaluated: 0, ready: 0, conditional: 0, not_ready: 0, expiring_30: 0 };
      return {
        as_of: (now.rows[0]?.now ?? new Date()).toISOString(),
        totals: toCounts(totals.rows[0] ?? zero),
        group_by: q.group_by,
        groups: groups.map((g) => ({ id: g.group_id, name: g.group_name, ...toCounts(g) })),
      };
    });
    if (r instanceof ApiFailure) return respondFailure(c, r);
    c.header("Cache-Control", "no-store");
    return c.json({ success: true, data: r, request_id: c.get("requestId") }, 200);
  });

  const listRoute = createRoute({
    method: "get",
    path: "/readiness",
    tags: tag,
    summary: "Daftar kesiapan pekerja dalam scope (untuk tindak lanjut), tanpa detail medis",
    security,
    middleware: guard(deps, "readiness.read"),
    request: {
      query: z.object({
        status: z.enum(["READY", "CONDITIONAL", "NOT_READY"]).optional(),
        site_id: z.uuid().optional(),
        job_position_id: z.uuid().optional(),
        q: z.string().trim().max(100).optional(),
        limit: z.coerce.number().int().min(1).max(500).default(200),
      }),
    },
    responses: { 200: json(list(ListRow), "Daftar"), ...baseErrors },
  });
  v1.openapi(listRoute, async (c) => {
    const q = c.req.valid("query");
    const r = await run(
      c,
      deps,
      async (tx) =>
        (
          await tx.query(
            `select rc.worker_id, wk.full_name, wk.sho_id, jp.name as job_position, s.name as site, rc.status, rc.score,
                    rs.reason_code, rc.evaluated_at, app.readiness_failing_types(rc.snapshot_id) as failing_item_types
               from readiness_current rc
               join worker wk on wk.id = rc.worker_id
               join readiness_snapshot rs on rs.id = rc.snapshot_id
               left join job_position jp on jp.id = wk.job_position_id
               left join site s on s.id = wk.site_id
              where wk.deleted_at is null and wk.worker_status = 'ACTIVE'
                and ($1::text is null or rc.status = $1)
                and ($2::uuid is null or wk.site_id = $2)
                and ($3::uuid is null or wk.job_position_id = $3)
                and ($4::text is null or wk.full_name ilike '%' || $4 || '%' or wk.sho_id ilike '%' || $4 || '%'
                     or wk.employee_number ilike '%' || $4 || '%')
              order by case rc.status when 'NOT_READY' then 0 when 'CONDITIONAL' then 1 else 2 end, wk.full_name
              limit $5`,
            [q.status ?? null, q.site_id ?? null, q.job_position_id ?? null, q.q || null, q.limit + 1],
          )
        ).rows as Row[],
    );
    if (r instanceof ApiFailure) return respondFailure(c, r);
    const more = r.length > q.limit;
    c.header("Cache-Control", "no-store");
    return c.json(
      {
        success: true,
        data: r.slice(0, q.limit).map(serialize),
        pagination: { limit: q.limit, next_cursor: null, has_more: more },
        request_id: c.get("requestId"),
      },
      200,
    );
  });
}
