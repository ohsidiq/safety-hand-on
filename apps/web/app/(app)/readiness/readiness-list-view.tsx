"use client";

import Link from "next/link";
import { type FormEvent, useCallback, useEffect, useId, useState } from "react";
import { apiGet } from "@/lib/api";
import { canSee } from "@/lib/nav";
import { failingText, type ReadinessListRow, type ReadinessStatus, STATUS_BADGE, STATUS_LABEL } from "@/lib/readiness";
import { useMe, useSession } from "@/lib/session";
import { formatTime } from "../time";

/** Daftar tindak lanjut kesiapan (API-014 bagian 4): saring status dan cari nama/SHO ID/nomor induk. */
export function ReadinessListView() {
  const { me } = useMe();
  const { getToken } = useSession();
  const id = useId();
  const allowed = canSee(me.permissions, "/readiness");
  const [status, setStatus] = useState<ReadinessStatus | "">(() => {
    if (typeof window === "undefined") return "";
    const s = new URLSearchParams(window.location.search).get("status");
    return s === "READY" || s === "CONDITIONAL" || s === "NOT_READY" ? s : "";
  });
  const [q, setQ] = useState("");
  const [query, setQuery] = useState("");
  const [rows, setRows] = useState<ReadinessListRow[] | null>(null);
  const [more, setMore] = useState(false);
  const [error, setError] = useState(false);

  const load = useCallback(async () => {
    const token = await getToken();
    if (!token) return;
    const p = new URLSearchParams({ limit: "200" });
    if (status) p.set("status", status);
    if (query) p.set("q", query);
    const r = await apiGet<ReadinessListRow[]>(`/readiness?${p}`, token);
    if (r.ok) {
      setRows(r.data);
      setMore(r.data.length >= 200);
      setError(false);
    } else setError(true);
  }, [getToken, status, query]);

  useEffect(() => {
    if (allowed) void load();
  }, [allowed, load]);

  if (!allowed) return <p role="alert">Anda tidak berwenang membuka halaman ini.</p>;

  function search(e: FormEvent) {
    e.preventDefault();
    setQuery(q.trim());
  }

  return (
    <section className="card panel">
      <form className="filters" onSubmit={search}>
        <label htmlFor={`${id}-s`}>
          Status
          <select id={`${id}-s`} value={status} onChange={(e) => setStatus(e.target.value as ReadinessStatus | "")}>
            <option value="">Semua</option>
            <option value="NOT_READY">Tidak siap</option>
            <option value="CONDITIONAL">Siap bersyarat</option>
            <option value="READY">Siap</option>
          </select>
        </label>
        <label htmlFor={`${id}-q`}>
          Cari
          <input id={`${id}-q`} value={q} onChange={(e) => setQ(e.target.value)} placeholder="Nama, SHO ID, nomor induk" />
        </label>
        <button type="submit" className="secondary">
          Cari
        </button>
      </form>
      {error ? <p role="alert">Daftar tidak dapat dimuat.</p> : null}
      {rows === null && !error ? <p role="status">Memuat…</p> : null}
      {rows && rows.length === 0 ? <p className="muted">Tidak ada pekerja yang cocok.</p> : null}
      {rows && rows.length > 0 ? (
        <div className="table-wrap">
          <table className="table">
            <thead>
              <tr>
                <th scope="col">Pekerja</th>
                <th scope="col">Jabatan · Site</th>
                <th scope="col">Status</th>
                <th scope="col">Keterangan</th>
                <th scope="col">Dinilai</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.worker_id}>
                  <td>
                    <Link href={`/workers/${r.worker_id}`}>{r.full_name}</Link>
                    {r.sho_id ? <span className="muted small-text"> {r.sho_id}</span> : null}
                  </td>
                  <td>
                    {r.job_position ?? "-"} · {r.site ?? "-"}
                  </td>
                  <td>
                    <span className={`badge ${STATUS_BADGE[r.status]}`}>{STATUS_LABEL[r.status]}</span>
                  </td>
                  <td>{failingText(r)}</td>
                  <td className="nowrap">{formatTime(r.evaluated_at)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : null}
      {more ? <p className="muted small-text">Menampilkan 200 pekerja pertama. Persempit dengan status atau pencarian.</p> : null}
    </section>
  );
}
