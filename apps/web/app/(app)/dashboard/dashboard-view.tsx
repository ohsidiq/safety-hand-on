"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { type AuditEvent, apiGet, type DashboardSummary, fetchAuditPage } from "@/lib/api";
import { ACTION_LABEL, ROLE_LABEL, SCOPE_LABEL } from "@/lib/nav";
import { formatRate, type ReadinessSummary } from "@/lib/readiness";
import { useMe, useSession } from "@/lib/session";
import { formatTime } from "../time";
import { ReadinessSection } from "../workers/[id]/readiness-section";

/**
 * Beranda sesuai peran (PB-020, UIUX-002 §5). Fase P0:
 * - Company Admin (user.manage): Dashboard Administrasi (pengguna, undangan, kelengkapan data pekerja).
 * - Pemegang audit.view: aktivitas terbaru dari Jejak Audit.
 * - Peran lain: panel peran; dashboard operasional dan pribadi tersedia di P1.
 * Dashboard hanya membaca dan tidak menghitung status kesiapan.
 */
export function DashboardView() {
  const { me } = useMe();
  const { getToken } = useSession();
  const has = (p: string) => me.permissions.includes(p);
  const [summary, setSummary] = useState<DashboardSummary | null | "error">(null);
  const [recent, setRecent] = useState<AuditEvent[] | null | "error">(null);
  const [wrr, setWrr] = useState<ReadinessSummary | null | "error">(null);
  const readsReadiness = has("readiness.read") || (me.limited_permissions ?? []).includes("readiness.read");

  useEffect(() => {
    let active = true;
    (async () => {
      const token = await getToken();
      if (!token) return;
      if (me.permissions.includes("dashboard.view")) {
        const r = await apiGet<DashboardSummary>("/dashboard/summary", token);
        if (active) setSummary(r.ok ? r.data : "error");
      }
      if (me.permissions.includes("readiness.read") || (me.limited_permissions ?? []).includes("readiness.read")) {
        const r = await apiGet<ReadinessSummary>("/readiness/summary?group_by=site", token);
        if (active) setWrr(r.ok ? r.data : "error");
      }
      if (me.permissions.includes("audit.view")) {
        const to = new Date();
        const from = new Date(to.getTime() - 7 * 24 * 60 * 60 * 1000);
        const r = await fetchAuditPage(token, { from: from.toISOString(), to: to.toISOString(), limit: 5 });
        if (active) setRecent(r.ok ? r.data : "error");
      }
    })();
    return () => {
      active = false;
    };
  }, [getToken, me.permissions, me.limited_permissions]);

  const firstName = me.full_name?.split(" ")[0] ?? "";
  const admin = summary && summary !== "error" ? summary.administration : undefined;

  return (
    <>
      <p className="eyebrow">{me.organization?.name ?? "Safety On Hand"}</p>
      <h1>Selamat datang{firstName ? `, ${firstName}` : ""}</h1>
      <p className="muted">
        {me.role_assignments
          .map((r) => `${ROLE_LABEL[r.role_code] ?? r.role_code} (${SCOPE_LABEL[r.scope_type] ?? r.scope_type})`)
          .join(" · ") || "Belum ada peran aktif"}
      </p>

      {readsReadiness ? <WrrSection data={wrr} canList={has("readiness.read")} /> : null}

      {!readsReadiness && me.worker_id && (me.self_permissions ?? []).includes("readiness.read") ? (
        <>
          <ReadinessSection workerId={me.worker_id} canEvaluate={false} />
          <p>
            <Link href="/profile">Tampilkan QR Safety Passport</Link>
          </p>
        </>
      ) : null}

      {has("user.manage") ? (
        <section className="card" aria-labelledby="adm">
          <h2 id="adm">Administrasi perusahaan</h2>
          {summary === "error" ? (
            <p role="alert">Ringkasan tidak dapat dimuat.</p>
          ) : !admin ? (
            <p role="status">Memuat…</p>
          ) : (
            <>
              <div className="kpis">
                <Kpi label="Pengguna aktif" value={admin.users.active} />
                <Kpi label="Undangan tertunda" value={admin.users.invited} />
                <Kpi label="Pengguna dikunci / nonaktif" value={admin.users.locked + admin.users.deactivated} />
                <Kpi label="Pekerja" value={admin.workers.total} />
                <Kpi label="Pekerja dengan akun" value={admin.workers.with_account} />
                <Kpi
                  label="Pekerja tanpa Job Position"
                  value={admin.workers.missing_job_position}
                  tone={admin.workers.missing_job_position > 0 ? "warning" : undefined}
                />
              </div>
              {summary ? <p className="muted small-text">Data per {formatTime(summary.as_of)}</p> : null}
            </>
          )}
        </section>
      ) : null}

      {has("audit.view") ? (
        <section className="card" aria-labelledby="akt">
          <h2 id="akt">Aktivitas terbaru (7 hari)</h2>
          {recent === "error" ? (
            <p role="alert">Aktivitas tidak dapat dimuat.</p>
          ) : recent === null ? (
            <p role="status">Memuat…</p>
          ) : recent.length === 0 ? (
            <p className="muted">Belum ada aktivitas tercatat.</p>
          ) : (
            <ul className="activity">
              {recent.map((e) => (
                <li key={e.id}>
                  <span>{ACTION_LABEL[e.action] ?? e.action}</span>
                  <span className="muted">
                    {e.actor?.full_name ?? (e.actor_kind === "SYSTEM" ? "Sistem" : "-")} · {formatTime(e.occurred_at)}
                  </span>
                </li>
              ))}
            </ul>
          )}
          <p>
            <Link href="/audit">Buka Jejak Audit</Link>
          </p>
        </section>
      ) : null}

      {!has("user.manage") && !has("audit.view") && !readsReadiness && !(me.self_permissions ?? []).includes("readiness.read") ? (
        <section className="card">
          <h2>Ringkasan</h2>
          <p className="muted">Belum ada ringkasan untuk peran Anda.</p>
        </section>
      ) : null}
    </>
  );
}

/** Dashboard WRR (PB-020, API-012 bagian 4): WRR = Siap / pekerja aktif (B-03); Tidak siap hanya status NOT_READY. */
function WrrSection({ data, canList }: { data: ReadinessSummary | null | "error"; canList: boolean }) {
  return (
    <section className="card" aria-labelledby="wrr">
      <h2 id="wrr">Kesiapan pekerja</h2>
      {data === "error" ? (
        <p role="alert">Ringkasan kesiapan tidak dapat dimuat.</p>
      ) : data === null ? (
        <p role="status">Memuat…</p>
      ) : (
        <>
          <div className="kpis">
            <Kpi label="Worker Ready Rate" value={formatRate(data.totals.worker_ready_rate)} />
            <Kpi label="Pekerja aktif" value={data.totals.active_workers} />
            <Kpi label="Siap" value={data.totals.ready} />
            <Kpi
              label="Siap bersyarat"
              value={data.totals.conditional}
              tone={data.totals.conditional > 0 ? "warning" : undefined}
            />
            <Kpi label="Tidak siap" value={data.totals.not_ready} tone={data.totals.not_ready > 0 ? "warning" : undefined} />
            <Kpi label="Syarat berakhir ≤ 30 hari" value={data.totals.expiring_30_days} />
          </div>
          {data.totals.not_evaluated > 0 ? (
            <p className="muted small-text">{data.totals.not_evaluated} pekerja belum dinilai (diproses otomatis).</p>
          ) : null}
          {data.groups.length > 1 ? (
            <div className="table-wrap">
              <table className="table">
                <thead>
                  <tr>
                    <th scope="col">Site</th>
                    <th scope="col">Pekerja</th>
                    <th scope="col">WRR</th>
                    <th scope="col">Siap bersyarat</th>
                    <th scope="col">Tidak siap</th>
                  </tr>
                </thead>
                <tbody>
                  {data.groups.map((g) => (
                    <tr key={g.id ?? "tanpa"}>
                      <td>{g.name ?? "Tanpa Site"}</td>
                      <td>{g.active_workers}</td>
                      <td>{formatRate(g.worker_ready_rate)}</td>
                      <td>{g.conditional}</td>
                      <td>{g.not_ready}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ) : null}
          <p className="muted small-text">Data per {formatTime(data.as_of)}</p>
          {canList ? (
            <p>
              <Link href="/readiness?status=NOT_READY">Lihat pekerja Tidak siap</Link> ·{" "}
              <Link href="/readiness">Semua pekerja</Link>
            </p>
          ) : null}
        </>
      )}
    </section>
  );
}

function Kpi({ label, value, tone }: { label: string; value: number | string; tone?: "warning" }) {
  return (
    <div className={`kpi${tone ? ` kpi-${tone}` : ""}`}>
      <span className="kpi-value">{typeof value === "number" ? value.toLocaleString("id-ID") : value}</span>
      <span className="kpi-label">{label}</span>
    </div>
  );
}
