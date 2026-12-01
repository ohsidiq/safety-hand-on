import type { Metadata } from "next";
import { ReadinessListView } from "./readiness-list-view";

export const metadata: Metadata = { title: "Kesiapan Pekerja" };

export default function ReadinessPage() {
  return (
    <>
      <h1>Kesiapan Pekerja</h1>
      <p className="muted">
        Status kesiapan pekerja dalam cakupan Anda, yang Tidak siap ditampilkan lebih dahulu. Status dihitung otomatis dari daftar
        syarat jabatan.
      </p>
      <ReadinessListView />
    </>
  );
}
