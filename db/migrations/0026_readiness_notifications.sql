-- 0026_readiness_notifications.sql: M4.4a notifikasi perubahan status kesiapan (PB-019 v2.8 baris READINESS_*,
-- SRS-RE, B-30). Saat engine membuat snapshot baru dengan status berbeda dari sebelumnya:
-- - READINESS_NOT_READY (High): pekerja, Supervisor, HSE Officer;
-- - READINESS_CONDITIONAL (Medium) dan READINESS_READY (Low): pekerja, Supervisor.
-- Supervisor = peran SUPERVISOR aktif pada tim pekerja (keanggotaan berlaku hari ini), Site pekerja, atau perusahaan.
-- HSE Officer = peran HSE_OFFICER pada Site pekerja atau perusahaan (app.notification_staff).
-- Isi tanpa detail medis dan tanpa nama syarat (PB-019: Supervisor hanya "Syarat belum terpenuhi").
-- Penetapan rincian (tambahan B-30): tidak dikirim pada evaluasi pertama pekerja (tanpa status sebelumnya) dan saat
-- pekerja menjadi tidak aktif (WORKER_INACTIVE), agar tidak membanjiri saat data awal atau pengakhiran kerja.

insert into notification_template (notification_type, variant, channel, language, subject_template, body_template, allowed_variables) values
  ('READINESS_NOT_READY', 'SELF', 'IN_APP', 'id', 'Status kesiapan Anda: Tidak siap',
   'Ada syarat wajib yang belum terpenuhi. Buka profil untuk melihat yang perlu dilengkapi.', '{link}'),
  ('READINESS_NOT_READY', 'STAFF', 'IN_APP', 'id', '{worker_name} tidak siap',
   'Status kesiapan {worker_name} berubah menjadi Tidak siap. Syarat belum terpenuhi.', '{worker_name,link}'),
  ('READINESS_CONDITIONAL', 'SELF', 'IN_APP', 'id', 'Status kesiapan Anda: Siap bersyarat',
   'Ada syarat yang segera berakhir atau berlaku dengan pembatasan. Buka profil untuk detailnya.', '{link}'),
  ('READINESS_CONDITIONAL', 'STAFF', 'IN_APP', 'id', '{worker_name} siap bersyarat',
   'Status kesiapan {worker_name} berubah menjadi Siap bersyarat.', '{worker_name,link}'),
  ('READINESS_READY', 'SELF', 'IN_APP', 'id', 'Status kesiapan Anda: Siap',
   'Semua syarat wajib Anda terpenuhi.', '{link}'),
  ('READINESS_READY', 'STAFF', 'IN_APP', 'id', '{worker_name} kembali siap',
   'Status kesiapan {worker_name} berubah menjadi Siap.', '{worker_name,link}');

update notification_type set is_active = true
 where code in ('READINESS_NOT_READY', 'READINESS_CONDITIONAL', 'READINESS_READY');

-- Supervisor pekerja: tim aktif hari ini, Site pekerja, atau perusahaan
create function app.readiness_supervisors(p_org uuid, p_site uuid, p_worker uuid) returns uuid[]
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(distinct x.user_id), '{}'::uuid[]) from (
    select unnest(app.notification_staff(p_org, p_site, array['SUPERVISOR'])) as user_id
    union
    select ura.user_id
      from user_role_assignment ura
      join user_profile up on up.id = ura.user_id and up.status = 'ACTIVE' and up.organization_id = p_org
      join team_member tm on tm.team_id = ura.scope_id and tm.worker_id = p_worker
     where ura.organization_id = p_org and ura.role_code = 'SUPERVISOR' and ura.scope_type = 'TEAM'
       and ura.revoked_at is null and ura.valid_from <= now() and (ura.valid_until is null or ura.valid_until > now())
       and tm.valid_from <= app.site_today(p_site) and (tm.valid_until is null or tm.valid_until >= app.site_today(p_site))
  ) x
$$;
revoke execute on function app.readiness_supervisors(uuid, uuid, uuid) from public;

create function app.notify_readiness_change() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_type text;
  v_worker record;
  v_staff uuid[];
  aud text;
  v_recipients uuid[];
begin
  if new.previous_status is null or new.previous_status = new.status or new.reason_code = 'WORKER_INACTIVE' then
    return null;
  end if;
  v_type := 'READINESS_' || new.status;
  select id, full_name, user_id into v_worker from worker where id = new.worker_id;
  v_staff := app.readiness_supervisors(new.organization_id, new.site_id, new.worker_id);
  if new.status = 'NOT_READY' then
    v_staff := array(select distinct u from unnest(v_staff || app.notification_staff(new.organization_id, new.site_id,
                                                                                      array['HSE_OFFICER'])) u);
  end if;
  foreach aud in array array['SELF', 'STAFF'] loop
    v_recipients := case when aud = 'SELF' then
                      case when v_worker.user_id is not null then array[v_worker.user_id] else '{}'::uuid[] end
                    else array(select u from unnest(v_staff) u where u is distinct from v_worker.user_id) end;
    continue when cardinality(v_recipients) = 0;
    insert into notification_event (organization_id, notification_type, variant, entity_type, entity_id, recipient_user_ids,
                                    payload, dedup_key)
    values (new.organization_id, v_type, aud, 'worker', new.worker_id, v_recipients,
            jsonb_build_object('worker_name', v_worker.full_name,
                               'link', case when aud = 'SELF' then '/profile' else '/workers/' || new.worker_id end),
            format('READINESS:%s:%s', new.id, aud));
  end loop;
  return null;
end $$;
revoke execute on function app.notify_readiness_change() from public;
create trigger notify_readiness_change after insert on readiness_snapshot
  for each row execute function app.notify_readiness_change();
