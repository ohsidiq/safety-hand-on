import { createPool, type Db } from "@soh/db";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { createApp } from "../src/create-app.js";
import { toCounts } from "../src/readiness-analytics.js";
import { makeIssuer } from "./jwt-helper.js";

/** Dashboard WRR M4.4b (API-012 bagian 4, B-03). Data SINTETIS saja (B-24). Butuh DATABASE_URL. */

describe("perhitungan WRR (unit)", () => {
  it("WRR = siap / pekerja aktif; not_ready hanya NOT_READY; 0 pekerja -> null", () => {
    const c = toCounts({ active_workers: 8, evaluated: 7, ready: 5, conditional: 1, not_ready: 1, expiring_30: 3 });
    expect(c).toMatchObject({ worker_ready_rate: 62.5, conditional_rate: 12.5, not_ready_rate: 12.5, not_evaluated: 1 });
    expect(
      toCounts({ active_workers: 0, evaluated: 0, ready: 0, conditional: 0, not_ready: 0, expiring_30: 0 }).worker_ready_rate,
    ).toBeNull();
  });
});

const url = process.env.DATABASE_URL;

describe.skipIf(!url)("Dashboard WRR API (integrasi)", () => {
  let db: Db;
  let issuer: Awaited<ReturnType<typeof makeIssuer>>;
  let app: ReturnType<typeof createApp>;
  const u: Record<string, string> = {};
  let org = "";

  // biome-ignore lint/suspicious/noExplicitAny: bentuk respons diperiksa lewat expect
  const call = async (who: string, path: string): Promise<{ status: number; body: any }> => {
    const res = await app.request(`/api/v1${path}`, {
      headers: { Authorization: `Bearer ${await issuer.sign({ sub: u[who] as string })}` },
    });
    return { status: res.status, body: await res.json() };
  };
  const one = async (sql: string, params: unknown[] = []) => (await db.query<{ id: string }>(sql, params)).rows[0]?.id as string;

  beforeAll(async () => {
    db = createPool(url);
    issuer = await makeIssuer();
    app = createApp({ db, auth: issuer.verifier });
    org = await one("select id from organization order by name limit 1");
    for (const who of ["admin", "hsemgr", "spv1", "pekerja1"]) {
      u[who] = await one("select id from user_profile where organization_id = $1 and email like $2", [org, `${who}@%`]);
    }
    const tag = Math.random().toString(36).slice(2, 8);
    u.exec = await one(
      "insert into user_profile (organization_id, email, full_name, status) values ($1, $2, 'Eksekutif Uji', 'ACTIVE') returning id",
      [org, `exec-${tag}@uji.contoh`],
    );
    await db.query(
      "insert into user_role_assignment (user_id, organization_id, role_code, scope_type, granted_by) values ($1, $2, 'EXECUTIVE', 'ORGANIZATION', $3)",
      [u.exec, org, u.admin],
    );
    await db.query("select app.readiness_evaluate_due(100000)");
  });
  afterAll(async () => {
    await db?.end();
  });

  it("ringkasan organisasi konsisten; per Site menjumlah ke total; Executive mendapat agregat", async () => {
    const s = await call("hsemgr", "/readiness/summary?group_by=site");
    expect(s.status).toBe(200);
    const t = s.body.data.totals;
    expect(t.ready + t.conditional + t.not_ready).toBe(t.evaluated);
    expect(t.evaluated + t.not_evaluated).toBe(t.active_workers);
    const sum = s.body.data.groups.reduce((a: number, g: { active_workers: number }) => a + g.active_workers, 0);
    expect(sum).toBe(t.active_workers);

    const e = await call("exec", "/readiness/summary");
    expect(e.status).toBe(200);
    expect(e.body.data.totals.active_workers).toBe(t.active_workers);
    expect((await call("exec", "/readiness")).status).toBe(403);
  });

  it("daftar mengikuti scope, berurutan Tidak siap dahulu, tanpa detail medis; pekerja tidak mendapat agregat", async () => {
    const all = await call("hsemgr", "/readiness?limit=500");
    const site = await call("spv1", "/readiness?limit=500");
    expect(all.status).toBe(200);
    expect(site.status).toBe(200);
    expect(site.body.data.length).toBeLessThan(all.body.data.length);
    const spvSite = await one(
      "select scope_id as id from user_role_assignment where user_id = $1 and scope_type = 'SITE' and revoked_at is null limit 1",
      [u.spv1],
    );
    const siteName = await one("select name as id from site where id = $1", [spvSite]);
    for (const r of site.body.data) expect(r.site).toBe(siteName);
    const order = { NOT_READY: 0, CONDITIONAL: 1, READY: 2 } as const;
    const ranks = all.body.data.map((r: { status: keyof typeof order }) => order[r.status]);
    expect([...ranks].sort((a, b) => a - b)).toEqual(ranks);
    expect(JSON.stringify(all.body.data)).not.toMatch(/MEDICAL_UNFIT|fitness|diagnos/i);
    const nr = await call("hsemgr", "/readiness?status=NOT_READY&limit=500");
    for (const r of nr.body.data) expect(r.status).toBe("NOT_READY");

    expect((await call("pekerja1", "/readiness/summary")).status).toBe(403);
    expect((await call("pekerja1", "/readiness")).status).toBe(403);
  });
});
